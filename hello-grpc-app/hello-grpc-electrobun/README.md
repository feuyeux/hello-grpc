# Hello gRPC — Electrobun Desktop App

Cross-platform desktop gRPC client built with [Electrobun](https://github.com/blackboardsh/electrobun) and [Bun](https://bun.sh), targeting Windows, macOS, and Linux using native OS WebViews and a TypeScript/Bun main process.

## Features

- Loads the canonical [`proto/landing.proto`](../../proto/landing.proto) contract dynamically via `@grpc/proto-loader` and `@grpc/grpc-js` (no hand-edited generated files; `electrobun.config.ts` bundles `proto/landing.proto` into packaged builds).
- Uses Electrobun's type-safe `BrowserView.defineRPC` / `Electroview.defineRPC` IPC bridge between the Bun main process and the native WebView UI.
- Exercises all four gRPC communication patterns against any `hello-grpc-*` server:
  1. **Unary** (`Talk`)
  2. **Server Streaming** (`TalkOneAnswerMore`)
  3. **Client Streaming** (`TalkMoreAnswerOne`)
  4. **Bidirectional Streaming** (`TalkBidirectional`)
- Supports plaintext and TLS/mTLS (`GRPC_HELLO_SECURE=Y`, `CERT_BASE_PATH`, `TLS_SERVER_NAME`) with fail-fast certificate loading, HTTP/2 keepalive, and gzip compression.
- Includes in-process `@grpc/grpc-js` mock-server tests via `bun test`.
- Sets request `meta` to `ELECTROBUN`.

## Prerequisites

- [Bun](https://bun.sh) 1.2+
- Native OS WebView runtime:
  - **Windows**: WebView2 (pre-installed on Windows 10/11)
  - **macOS**: WebKit (built-in)
  - **Linux**: GTK3 / WebKitGTK

## Run & Test

```bash
cd hello-grpc-app/hello-grpc-electrobun

# Install dependencies
bun install

# Run TypeScript typecheck & unit/integration tests
bun run typecheck
bun test

# Run the desktop app in development mode
bun run dev

# Build a native desktop bundle
bun run build
```

Start a gRPC server on port 9996 first. After launching, keep Host as `localhost` and Port as `9996` (enable **TLS** and set the certificate directory if the server uses TLS), then click **Run All 4 RPCs** or an individual RPC button.

## Project Layout

- [`electrobun.config.ts`](electrobun.config.ts) — Electrobun app metadata, main/view entry points, and asset copy configuration.
- [`src/shared/rpc.ts`](src/shared/rpc.ts) — strongly typed RPC schema shared between the Bun main process and the WebView.
- [`src/bun/index.ts`](src/bun/index.ts) and [`src/bun/grpc_client.ts`](src/bun/grpc_client.ts) — main-process window creation, RPC registration, and `@grpc/grpc-js` client implementation.
- [`src/mainview/`](src/mainview) — dark-theme desktop UI (`index.html`, `style.css`, `index.ts`).

## Environment Variables

The desktop UI pre-populates connection fields from the standard `hello-grpc` environment variables:

| Variable | Default | Description |
|---|---|---|
| `GRPC_SERVER` | `localhost` | gRPC server host |
| `GRPC_SERVER_PORT` | `9996` | gRPC server port |
| `GRPC_HELLO_SECURE` | *(unset)* | Set to `Y` to enable TLS by default |
| `TLS_SERVER_NAME` | `hello.grpc.io` | Expected TLS server authority |
| `CERT_BASE_PATH` | `/var/hello_grpc/client_certs` (`C:\var\hello_grpc\client_certs` on Windows) | Directory containing `myssl_root.cer` (and optional `full_chain.pem` / `private.key` for mTLS) |
