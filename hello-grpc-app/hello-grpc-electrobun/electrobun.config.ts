import type { ElectrobunConfig } from "electrobun/bun";

const config: ElectrobunConfig = {
  app: {
    name: "Hello gRPC Electrobun",
    identifier: "org.feuyeux.hello-grpc-electrobun",
    version: "0.1.0",
    description: "Cross-platform Electrobun Desktop client for Hello gRPC",
  },
  build: {
    bun: {
      entrypoint: "src/bun/index.ts",
    },
    views: {
      mainview: {
        entrypoint: "src/mainview/index.ts",
      },
    },
    copy: {
      "src/mainview/index.html": "views/mainview/index.html",
      "src/mainview/style.css": "views/mainview/style.css",
      "../../proto/landing.proto": "proto/landing.proto",
    },
  },
};

export default config;
