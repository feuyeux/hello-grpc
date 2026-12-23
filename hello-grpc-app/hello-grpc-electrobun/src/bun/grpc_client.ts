import * as fs from "node:fs";
import * as path from "node:path";
import * as grpc from "@grpc/grpc-js";
import * as protoLoader from "@grpc/proto-loader";
import type {
  ConnectionSettings,
  RpcKind,
  RpcRunEntry,
  RunRpcsResponse,
  TalkResponseItem,
  TalkResultItem,
} from "../shared/rpc";

export const DEFAULT_HOST = "localhost";
export const DEFAULT_PORT = 9996;
export const DEFAULT_TIMEOUT_SECS = 15;
export const DEFAULT_TLS_DOMAIN = "hello.grpc.io";
export const CLIENT_META = "ELECTROBUN";

export function getDefaultSettings(): ConnectionSettings {
  const host = process.env.GRPC_SERVER?.trim() || DEFAULT_HOST;
  const parsedPort = Number.parseInt(process.env.GRPC_SERVER_PORT || "", 10);
  const port =
    Number.isInteger(parsedPort) && parsedPort >= 1 && parsedPort <= 65535
      ? parsedPort
      : DEFAULT_PORT;
  const useTls = process.env.GRPC_HELLO_SECURE === "Y";
  const tlsDomain = process.env.TLS_SERVER_NAME?.trim() || DEFAULT_TLS_DOMAIN;
  const certBasePath = process.env.CERT_BASE_PATH?.trim() || "";

  return {
    host,
    port,
    useTls,
    tlsDomain,
    certBasePath,
    timeoutSeconds: DEFAULT_TIMEOUT_SECS,
  };
}

export function validateSettings(settings: ConnectionSettings): void {
  if (!settings.host || !settings.host.trim()) {
    throw new Error("Server host cannot be empty");
  }
  if (
    !Number.isInteger(settings.port) ||
    settings.port < 1 ||
    settings.port > 65535
  ) {
    throw new Error("Port must be an integer between 1 and 65535");
  }
  if (
    !Number.isFinite(settings.timeoutSeconds) ||
    settings.timeoutSeconds <= 0
  ) {
    throw new Error("Timeout must be greater than 0 seconds");
  }
}

export function formatEndpoint(settings: ConnectionSettings): string {
  const scheme = settings.useTls ? "https" : "http";
  return `${scheme}://${settings.host.trim()}:${settings.port}`;
}

export function resolveProtoPath(): string {
  const candidates = [
    path.resolve(import.meta.dir, "../../../../proto/landing.proto"),
    path.resolve(import.meta.dir, "../../../proto/landing.proto"),
    path.resolve(process.cwd(), "../../proto/landing.proto"),
    path.resolve(process.cwd(), "proto/landing.proto"),
  ];
  for (const candidate of candidates) {
    if (fs.existsSync(candidate)) {
      return candidate;
    }
  }
  throw new Error(
    `Could not locate proto/landing.proto (checked: ${candidates.join(", ")})`,
  );
}

let cachedServiceCtor: grpc.ServiceClientConstructor | null = null;

export function getLandingServiceClientConstructor(): grpc.ServiceClientConstructor {
  if (cachedServiceCtor) {
    return cachedServiceCtor;
  }
  const protoPath = resolveProtoPath();
  const packageDefinition = protoLoader.loadSync(protoPath, {
    keepCase: true,
    longs: String,
    enums: String,
    defaults: true,
    oneofs: true,
  });
  const loaded = grpc.loadPackageDefinition(packageDefinition) as Record<
    string,
    any
  >;
  const ctor = loaded?.hello?.LandingService;
  if (!ctor) {
    throw new Error("Failed to load hello.LandingService from landing.proto");
  }
  cachedServiceCtor = ctor;
  return ctor;
}

function getEffectiveCertDir(settings: ConnectionSettings): string {
  if (settings.certBasePath && settings.certBasePath.trim()) {
    return settings.certBasePath.trim();
  }
  return process.platform === "win32"
    ? "C:\\var\\hello_grpc\\client_certs"
    : "/var/hello_grpc/client_certs";
}

export function buildCredentials(
  settings: ConnectionSettings,
): grpc.ChannelCredentials {
  if (!settings.useTls) {
    return grpc.credentials.createInsecure();
  }

  const certDir = getEffectiveCertDir(settings);
  const rootPath = path.join(certDir, "myssl_root.cer");
  if (!fs.existsSync(rootPath)) {
    throw new Error(
      `TLS CA certificate not found: ${rootPath} (fail-fast per security policy)`,
    );
  }
  const rootCert = fs.readFileSync(rootPath);

  const clientCertPath = path.join(certDir, "full_chain.pem");
  const clientKeyPath = path.join(certDir, "private.key");
  if (fs.existsSync(clientCertPath) && fs.existsSync(clientKeyPath)) {
    const clientCert = fs.readFileSync(clientCertPath);
    const clientKey = fs.readFileSync(clientKeyPath);
    return grpc.credentials.createSsl(rootCert, clientKey, clientCert);
  }

  return grpc.credentials.createSsl(rootCert);
}

export function randomLanguageIndex(): string {
  return String(Math.floor(Math.random() * 6));
}

export function randomLanguageBatch(): string {
  return `${randomLanguageIndex()},${randomLanguageIndex()},${randomLanguageIndex()}`;
}

function normalizeResponse(raw: any): TalkResponseItem {
  const results: TalkResultItem[] = Array.isArray(raw?.results)
    ? raw.results.map((r: any) => ({
        id: String(r?.id ?? ""),
        type: r?.type ?? 0,
        kv: r?.kv && typeof r.kv === "object" ? { ...r.kv } : {},
      }))
    : [];
  return {
    status: Number(raw?.status ?? 0),
    results,
  };
}

export function formatTalkResponse(response: TalkResponseItem): string {
  if (!response.results.length) {
    return `status=${response.status} (empty results)`;
  }
  const items = response.results.map((r) => {
    const idx = r.kv.idx ?? "-";
    const data = r.kv.data ?? "-";
    const meta = r.kv.meta ?? "-";
    return `[${idx}] ${data} (meta=${meta}, id=${r.id})`;
  });
  return `status=${response.status} | ${items.join(" ; ")}`;
}

export class HelloGrpcClient {
  private readonly client: any;
  private readonly timeoutMs: number;

  constructor(private readonly settings: ConnectionSettings) {
    validateSettings(settings);
    const ServiceCtor = getLandingServiceClientConstructor();
    const creds = buildCredentials(settings);
    const target = `${settings.host.trim()}:${settings.port}`;

    const channelOptions: grpc.ChannelOptions = {
      "grpc.keepalive_time_ms": 30_000,
      "grpc.keepalive_timeout_ms": 10_000,
      "grpc.keepalive_permit_without_calls": 1,
      "grpc.default_compression_algorithm": 2, // gzip
    };

    if (settings.useTls) {
      const serverName = settings.tlsDomain.trim() || settings.host.trim();
      channelOptions["grpc.ssl_target_name_override"] = serverName;
      channelOptions["grpc.default_authority"] = serverName;
    }

    this.client = new ServiceCtor(target, creds, channelOptions);
    this.timeoutMs = Math.round(settings.timeoutSeconds * 1000);
  }

  private deadline(): Date {
    return new Date(Date.now() + this.timeoutMs);
  }

  close(): void {
    if (typeof this.client?.close === "function") {
      this.client.close();
    }
  }

  unaryCall(data: string): Promise<TalkResponseItem> {
    return new Promise((resolve, reject) => {
      this.client.Talk(
        { data, meta: CLIENT_META },
        { deadline: this.deadline() },
        (err: grpc.ServiceError | null, resp: any) => {
          if (err) return reject(err);
          resolve(normalizeResponse(resp));
        },
      );
    });
  }

  serverStreamingCall(data: string): Promise<TalkResponseItem[]> {
    return new Promise((resolve, reject) => {
      const responses: TalkResponseItem[] = [];
      const stream = this.client.TalkOneAnswerMore(
        { data, meta: CLIENT_META },
        { deadline: this.deadline() },
      );
      stream.on("data", (resp: any) => {
        responses.push(normalizeResponse(resp));
      });
      stream.on("error", (err: grpc.ServiceError) => reject(err));
      stream.on("end", () => resolve(responses));
    });
  }

  clientStreamingCall(items: string[]): Promise<TalkResponseItem> {
    return new Promise((resolve, reject) => {
      const stream = this.client.TalkMoreAnswerOne(
        { deadline: this.deadline() },
        (err: grpc.ServiceError | null, resp: any) => {
          if (err) return reject(err);
          resolve(normalizeResponse(resp));
        },
      );
      stream.on("error", () => {
        // Handled by unary callback
      });
      for (const data of items) {
        stream.write({ data, meta: CLIENT_META });
      }
      stream.end();
    });
  }

  bidirectionalStreamingCall(items: string[]): Promise<TalkResponseItem[]> {
    return new Promise((resolve, reject) => {
      const responses: TalkResponseItem[] = [];
      const stream = this.client.TalkBidirectional({
        deadline: this.deadline(),
      });
      stream.on("data", (resp: any) => {
        responses.push(normalizeResponse(resp));
      });
      stream.on("error", (err: grpc.ServiceError) => reject(err));
      stream.on("end", () => resolve(responses));

      for (const data of items) {
        stream.write({ data, meta: CLIENT_META });
      }
      stream.end();
    });
  }
}

export async function executeRpcs(
  settings: ConnectionSettings,
  kinds: RpcKind[],
): Promise<RunRpcsResponse> {
  const endpoint = formatEndpoint(settings);
  let client: HelloGrpcClient;
  try {
    client = new HelloGrpcClient(settings);
  } catch (err) {
    return {
      ok: false,
      endpoint,
      entries: [],
      error: err instanceof Error ? err.message : String(err),
    };
  }

  const entries: RpcRunEntry[] = [];
  let allOk = true;

  try {
    for (const kind of kinds) {
      try {
        if (kind === "unary") {
          const data = randomLanguageIndex();
          const resp = await client.unaryCall(data);
          entries.push({
            kind,
            requestSummary: `data="${data}"`,
            responses: [resp],
            formatted: [formatTalkResponse(resp)],
          });
        } else if (kind === "server_streaming") {
          const batch = randomLanguageBatch();
          const resps = await client.serverStreamingCall(batch);
          entries.push({
            kind,
            requestSummary: `data="${batch}"`,
            responses: resps,
            formatted: resps.map(formatTalkResponse),
          });
        } else if (kind === "client_streaming") {
          const items = [
            randomLanguageIndex(),
            randomLanguageIndex(),
            randomLanguageIndex(),
          ];
          const resp = await client.clientStreamingCall(items);
          entries.push({
            kind,
            requestSummary: `items=${JSON.stringify(items)}`,
            responses: [resp],
            formatted: [formatTalkResponse(resp)],
          });
        } else if (kind === "bidirectional") {
          const items = [
            randomLanguageIndex(),
            randomLanguageIndex(),
            randomLanguageIndex(),
          ];
          const resps = await client.bidirectionalStreamingCall(items);
          entries.push({
            kind,
            requestSummary: `items=${JSON.stringify(items)}`,
            responses: resps,
            formatted: resps.map(formatTalkResponse),
          });
        }
      } catch (err) {
        allOk = false;
        const msg = err instanceof Error ? err.message : String(err);
        entries.push({
          kind,
          requestSummary: "",
          responses: [],
          formatted: [],
          error: msg,
        });
      }
    }
  } finally {
    client.close();
  }

  return {
    ok: allOk,
    endpoint,
    entries,
  };
}
