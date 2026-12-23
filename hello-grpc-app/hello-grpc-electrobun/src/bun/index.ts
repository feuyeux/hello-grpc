import { BrowserView, BrowserWindow } from "electrobun/bun";
import type { HelloGrpcRPCSchema } from "../shared/rpc";
import { executeRpcs, getDefaultSettings } from "./grpc_client";

const rpc = BrowserView.defineRPC<HelloGrpcRPCSchema>({
  maxRequestTime: 60_000,
  handlers: {
    requests: {
      getAppInfo: async () => ({
        os: process.platform,
        arch: process.arch,
        runtime: `Bun ${Bun.version}`,
        defaults: getDefaultSettings(),
      }),
      runRpcs: async ({ settings, kinds }) => executeRpcs(settings, kinds),
    },
    messages: {},
  },
});

const mainWindow = new BrowserWindow({
  title: "Hello gRPC — Electrobun Desktop",
  url: "views://mainview/index.html",
  frame: {
    width: 920,
    height: 680,
    x: 160,
    y: 120,
  },
  rpc,
});

console.log(`Hello gRPC Electrobun started (window id=${mainWindow.id})`);
