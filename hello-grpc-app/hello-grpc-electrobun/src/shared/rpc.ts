import type { RPCSchema } from "electrobun/bun";

export type RpcKind =
  | "unary"
  | "server_streaming"
  | "client_streaming"
  | "bidirectional";

export interface ConnectionSettings {
  host: string;
  port: number;
  useTls: boolean;
  tlsDomain: string;
  certBasePath: string;
  timeoutSeconds: number;
}

export interface TalkResultItem {
  id: string;
  type: number | string;
  kv: Record<string, string>;
}

export interface TalkResponseItem {
  status: number;
  results: TalkResultItem[];
}

export interface RpcRunEntry {
  kind: RpcKind;
  requestSummary: string;
  responses: TalkResponseItem[];
  formatted: string[];
  error?: string;
}

export interface RunRpcsRequest {
  settings: ConnectionSettings;
  kinds: RpcKind[];
}

export interface RunRpcsResponse {
  ok: boolean;
  endpoint: string;
  entries: RpcRunEntry[];
  error?: string;
}

export interface AppInfoResponse {
  os: string;
  arch: string;
  runtime: string;
  defaults: ConnectionSettings;
}

export type HelloGrpcRPCSchema = {
  bun: RPCSchema<{
    requests: {
      getAppInfo: {
        params: undefined;
        response: AppInfoResponse;
      };
      runRpcs: {
        params: RunRpcsRequest;
        response: RunRpcsResponse;
      };
    };
    messages: {};
  }>;
  webview: RPCSchema<{
    requests: {};
    messages: {};
  }>;
};
