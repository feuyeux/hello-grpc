import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import * as grpc from "@grpc/grpc-js";
import * as protoLoader from "@grpc/proto-loader";
import {
  DEFAULT_TLS_DOMAIN,
  HelloGrpcClient,
  executeRpcs,
  formatEndpoint,
  formatTalkResponse,
  resolveProtoPath,
  validateSettings,
} from "../src/bun/grpc_client";
import type { ConnectionSettings } from "../src/shared/rpc";

let server: grpc.Server;
let serverPort = 0;

function makeMockResponse(data: string) {
  const idx = Number.parseInt(data, 10);
  if (!Number.isInteger(idx) || idx < 0 || idx > 5 || String(idx) !== data.trim()) {
    return null;
  }
  return {
    status: 200,
    results: [
      {
        id: String(Date.now()),
        type: "OK",
        kv: {
          idx: String(idx),
          data: `Hello-${idx},Thanks-${idx}`,
          meta: "MOCK",
        },
      },
    ],
  };
}

beforeAll(async () => {
  const protoPath = resolveProtoPath();
  const packageDef = protoLoader.loadSync(protoPath, {
    keepCase: true,
    longs: String,
    enums: String,
    defaults: true,
    oneofs: true,
  });
  const loaded = grpc.loadPackageDefinition(packageDef) as Record<string, any>;
  const serviceDef = loaded.hello.LandingService.service;

  server = new grpc.Server();
  server.addService(serviceDef, {
    Talk(call: any, callback: any) {
      const resp = makeMockResponse(call.request.data);
      if (!resp) {
        callback({
          code: grpc.status.INVALID_ARGUMENT,
          message: `Invalid index: ${call.request.data}`,
        });
        return;
      }
      callback(null, resp);
    },
    TalkOneAnswerMore(call: any) {
      const parts = String(call.request.data || "").split(",");
      for (const part of parts) {
        const resp = makeMockResponse(part.trim());
        if (!resp) {
          call.emit("error", {
            code: grpc.status.INVALID_ARGUMENT,
            message: `Invalid index: ${part}`,
          });
          return;
        }
        call.write(resp);
      }
      call.end();
    },
    TalkMoreAnswerOne(call: any, callback: any) {
      const results: any[] = [];
      let failed = false;
      call.on("data", (req: any) => {
        if (failed) return;
        const resp = makeMockResponse(req.data);
        if (!resp) {
          failed = true;
          callback({
            code: grpc.status.INVALID_ARGUMENT,
            message: `Invalid index: ${req.data}`,
          });
          return;
        }
        results.push(...resp.results);
      });
      call.on("end", () => {
        if (!failed) {
          callback(null, { status: 200, results });
        }
      });
    },
    TalkBidirectional(call: any) {
      call.on("data", (req: any) => {
        const resp = makeMockResponse(req.data);
        if (!resp) {
          call.emit("error", {
            code: grpc.status.INVALID_ARGUMENT,
            message: `Invalid index: ${req.data}`,
          });
          return;
        }
        call.write(resp);
      });
      call.on("end", () => call.end());
    },
  });

  serverPort = await new Promise<number>((resolve, reject) => {
    server.bindAsync(
      "127.0.0.1:0",
      grpc.ServerCredentials.createInsecure(),
      (err, port) => {
        if (err) return reject(err);
        resolve(port);
      },
    );
  });
});

afterAll(() => {
  server.forceShutdown();
});

describe("hello-grpc-electrobun gRPC client", () => {
  test("validates settings and formats endpoint URLs", () => {
    const valid: ConnectionSettings = {
      host: "127.0.0.1",
      port: 9996,
      useTls: false,
      tlsDomain: DEFAULT_TLS_DOMAIN,
      certBasePath: "",
      timeoutSeconds: 10,
    };
    expect(() => validateSettings(valid)).not.toThrow();
    expect(formatEndpoint(valid)).toBe("http://127.0.0.1:9996");
    expect(formatEndpoint({ ...valid, useTls: true })).toBe(
      "https://127.0.0.1:9996",
    );

    expect(() => validateSettings({ ...valid, host: "  " })).toThrow();
    expect(() => validateSettings({ ...valid, port: 0 })).toThrow();
    expect(() => validateSettings({ ...valid, timeoutSeconds: 0 })).toThrow();
  });

  test("fails fast when TLS CA certificate is missing", () => {
    const tlsSettings: ConnectionSettings = {
      host: "127.0.0.1",
      port: serverPort,
      useTls: true,
      tlsDomain: DEFAULT_TLS_DOMAIN,
      certBasePath: "/nonexistent/electrobun_certs_dir",
      timeoutSeconds: 5,
    };
    expect(() => new HelloGrpcClient(tlsSettings)).toThrow(/TLS CA certificate not found/);
  });

  test("exercises all 4 RPCs and INVALID_ARGUMENT against mock server", async () => {
    const settings: ConnectionSettings = {
      host: "127.0.0.1",
      port: serverPort,
      useTls: false,
      tlsDomain: DEFAULT_TLS_DOMAIN,
      certBasePath: "",
      timeoutSeconds: 5,
    };

    const client = new HelloGrpcClient(settings);
    try {
      const unary = await client.unaryCall("0");
      expect(unary.status).toBe(200);
      expect(unary.results).toHaveLength(1);
      expect(formatTalkResponse(unary)).toContain("Hello-0,Thanks-0");

      const serverStream = await client.serverStreamingCall("0,1,2");
      expect(serverStream).toHaveLength(3);

      const clientStream = await client.clientStreamingCall(["1", "2", "3"]);
      expect(clientStream.status).toBe(200);
      expect(clientStream.results).toHaveLength(3);

      const bidi = await client.bidirectionalStreamingCall(["3", "4", "5"]);
      expect(bidi).toHaveLength(3);

      await expect(client.unaryCall("invalid")).rejects.toThrow(/Invalid index/);
    } finally {
      client.close();
    }

    const batchResult = await executeRpcs(settings, [
      "unary",
      "server_streaming",
      "client_streaming",
      "bidirectional",
    ]);
    expect(batchResult.ok).toBe(true);
    expect(batchResult.entries).toHaveLength(4);
  });
});
