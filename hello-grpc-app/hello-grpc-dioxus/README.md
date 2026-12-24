# Hello gRPC — Dioxus Desktop App

Cross-platform desktop gRPC client built with [Dioxus](https://github.com/dioxuslabs/dioxus) (v0.7) and [Tonic](https://github.com/hyperium/tonic) (v0.14), targeting Windows, macOS, and Linux from a single pure-Rust codebase.

## Features

- Compiles directly from the canonical [`proto/landing.proto`](../../proto/landing.proto) contract via `tonic-prost-build`.
- Exercises all four gRPC communication patterns against any `hello-grpc-*` server:
  1. **Unary** (`Talk`)
  2. **Server Streaming** (`TalkOneAnswerMore`)
  3. **Client Streaming** (`TalkMoreAnswerOne`)
  4. **Bidirectional Streaming** (`TalkBidirectional`)
- Supports plaintext and TLS/mTLS (`GRPC_HELLO_SECURE=Y`, `CERT_BASE_PATH`, `TLS_SERVER_NAME`) with fail-fast certificate loading, HTTP/2 keepalive, and gzip compression.
- Includes in-process Tonic mock-server unit tests covering all 4 RPC shapes and TLS fail-fast behavior.
- Sets request `meta` to `DIOXUS`.

## Prerequisites

- Rust toolchain (Edition 2024 / Rust 1.85+)
- `protoc` (Protocol Buffers compiler) on `PATH`
- Platform WebView runtime:
  - **Windows**: WebView2 (pre-installed on Windows 10/11)
  - **macOS**: WebKit (built-in)
  - **Linux**: `webkit2gtk` (`libwebkit2gtk-4.1-dev`, `libgtk-3-dev`)
- Optional: [Dioxus CLI (`dx`)](https://dioxuslabs.com/learn/0.7/getting_started) for hot-reloading and native bundling

## Run & Test

```bash
cd hello-grpc-app/hello-grpc-dioxus

# Run unit & in-process 4-RPC integration tests
cargo test

# Run the desktop application directly via Cargo
cargo run

# Or run with Dioxus CLI (hot reload)
dx serve --platform desktop
```

After launching, keep Host as `localhost` and Port as `9996` (enable **TLS** and set the certificate directory if the server uses TLS), then click **Run All 4 RPCs** or an individual RPC button to inspect the live call log.

## Project Layout

- [`src/main.rs`](src/main.rs) — Dioxus Desktop entry point and window configuration.
- [`src/ui.rs`](src/ui.rs) and [`src/styles.css`](src/styles.css) — dark-theme UI, connection settings, TLS options, and live log panel.
- [`src/grpc_client.rs`](src/grpc_client.rs) — Tonic gRPC client (all four RPCs, TLS/mTLS) and in-process mock-server unit tests.
- [`build.rs`](build.rs) — compile-time Rust gRPC code generation directly from `../../proto/landing.proto`.

## Environment Variables

The desktop UI pre-populates connection fields from the standard `hello-grpc` environment variables:

| Variable | Default | Description |
|---|---|---|
| `GRPC_SERVER` | `localhost` | gRPC server host |
| `GRPC_SERVER_PORT` | `9996` | gRPC server port |
| `GRPC_HELLO_SECURE` | *(unset)* | Set to `Y` to enable TLS by default |
| `TLS_SERVER_NAME` | `hello.grpc.io` | Expected TLS server authority |
| `CERT_BASE_PATH` | `/var/hello_grpc/client_certs` (`C:\var\hello_grpc\client_certs` on Windows) | Directory containing `myssl_root.cer` (and optional `full_chain.pem` / `private.key` for mTLS) |
