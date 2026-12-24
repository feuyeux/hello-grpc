# Hello gRPC — Tauri Desktop App

Cross-platform desktop gRPC client built with Tauri 2, a vanilla JavaScript/CSS front end, and a Rust/Tonic backend. The same front end can also run as a static web page against the HTTP gateway.

## Features

- Tauri 2 desktop application: native JavaScript/CSS front end and Rust backend communicating over Tauri IPC.
- Native mode uses [Tonic](https://github.com/hyperium/tonic) on the Rust side to call `LandingService` directly, supporting all four gRPC communication patterns:
  1. **Unary** (`Talk`)
  2. **Server Streaming** (`TalkOneAnswerMore`)
  3. **Client Streaming** (`TalkMoreAnswerOne`)
  4. **Bidirectional Streaming** (`TalkBidirectional`)
- Streaming responses are relayed to the front end through Tauri events.
- Web mode is enabled automatically in a browser (when `window.__TAURI__` is absent) and uses `src/modules/web_grpc_client.js` to call the HTTP gateway.
- Connection settings are persisted through the Tauri Store plugin and reloaded on the next launch.
- Sets request `meta` to `TAURI` in native mode and `TAURI_WEB` in Web mode.
- Native mode currently uses plaintext gRPC (`ConnectionSettings::default()` has `use_tls: false`).

## Prerequisites

- Node.js and npm
- Rust toolchain (Cargo) and platform Tauri dependencies (WebView2 on Windows, `webkit2gtk`/`gtk3` on Linux, Xcode Command Line Tools on macOS)
- `protoc` on `PATH`: `build.rs` uses `tonic-build` at compile time to generate gRPC code, and the build fails without `protoc`

## Run & Test

```bash
cd hello-grpc-app/hello-grpc-tauri
npm install
npm run dev     # desktop development build (tauri dev)
npm run build   # desktop installer (tauri build)
```

Build artifacts are written under `src-tauri/target/release/bundle/` for the target platform.

### Native mode

Start a gRPC server on port 9996, then run `npm run dev` or install the output of `npm run build`. On startup the app tries to populate Host with the local IP; if the server listens only on `127.0.0.1` (for example the Go server in this repository), change Host to `localhost`, keep Port at `9996`, and click **ASK gRPC Server From Tauri**. Alternatively, make the server listen on `0.0.0.0:9996` and use the local IP.

### Web mode

Start both the gRPC server on 9996 and the gateway on 9997, then serve `src/` as a static site, for example:

```bash
cd hello-grpc-app/hello-grpc-tauri
python -m http.server 8080 --directory src
```

Open <http://localhost:8080>. The absence of Tauri APIs puts the app in Web mode automatically; change Port to `9997` and click the button to call the gRPC server through the gateway.

### Tests

```bash
cd hello-grpc-app/hello-grpc-tauri/src-tauri
cargo test
```

## Project Layout

- [`src/main.js`](src/main.js) — UI logic, mode detection, and RPC invocation flow.
- [`src/modules/web_grpc_client.js`](src/modules/web_grpc_client.js) — HTTP gateway client for Web mode.
- [`src-tauri/src/grpc_client.rs`](src-tauri/src/grpc_client.rs) — Rust/Tonic gRPC client.
- [`src-tauri/src/commands.rs`](src-tauri/src/commands.rs) — Tauri commands and streaming events exposed to the front end.
- [`src-tauri/src/config.rs`](src-tauri/src/config.rs) — persistent connection settings via the Tauri Store plugin.
- [`src-tauri/build.rs`](src-tauri/build.rs) — compile-time Rust gRPC code generation from `proto/landing.proto`.
