# Hello gRPC Apps

## 拓扑图

```mermaid
flowchart LR
    subgraph clients [客户端]
        FL["hello-grpc-flutter<br/>原生：Android / iOS / 桌面"]
        FW["hello-grpc-flutter<br/>Web：浏览器"]
        TN["hello-grpc-tauri<br/>原生桌面"]
        TW["hello-grpc-tauri<br/>Web：浏览器"]
        DX["hello-grpc-dioxus<br/>原生桌面（纯 Rust）"]
        EB["hello-grpc-electrobun<br/>原生桌面（Bun + TypeScript）"]
    end

    subgraph app [hello-grpc-app]
        GW["hello-grpc-gateway<br/>HTTP + JSON :9997<br/>/api/talk<br/>/api/talkOneAnswerMore<br/>/api/talkMoreAnswerOne<br/>/api/talkBidirectional"]
    end

    subgraph backend [gRPC 服务端（任意语言）]
        SVC["LandingService :9996<br/>Talk<br/>TalkOneAnswerMore<br/>TalkMoreAnswerOne<br/>TalkBidirectional"]
    end

    FL -->|"gRPC / HTTP/2"| SVC
    TN -->|"Tauri IPC → Rust / tonic<br/>gRPC / HTTP/2"| SVC
    DX -->|"Rust / tonic<br/>gRPC / HTTP/2 (TLS/mTLS)"| SVC
    EB -->|"Electrobun RPC → Bun / grpc-js<br/>gRPC / HTTP/2 (TLS/mTLS)"| SVC
    FW -->|"HTTP POST + JSON"| GW
    TW -->|"HTTP POST + JSON"| GW
    GW -->|"gRPC / HTTP/2"| SVC
```

原生模式由客户端直接连接 `9996` 端口的 gRPC 服务端；Web 模式先通过普通 HTTP 调用 `9997` 端口的网关，由网关转发为 gRPC 调用。

本目录包含基于共享 [`proto/landing.proto`](../proto/landing.proto) 的四个 gRPC 客户端示例，以及供 Web 模式使用的 HTTP 网关：

- [`hello-grpc-flutter`](hello-grpc-flutter)：Flutter 跨平台客户端（Android、iOS、macOS、Windows、Linux、Web）。
- [`hello-grpc-tauri`](hello-grpc-tauri)：Tauri 2 桌面客户端（Windows、macOS、Linux），同一套前端也可以作为网页运行。
- [`hello-grpc-dioxus`](hello-grpc-dioxus)：Dioxus 0.7 跨平台纯 Rust 桌面客户端（Windows、macOS、Linux），内置 Tonic 0.14 直连服务端并支持 TLS/mTLS。
- [`hello-grpc-electrobun`](hello-grpc-electrobun)：Electrobun 跨平台 TypeScript + Bun 桌面客户端（Windows、macOS、Linux），通过类型安全 RPC 桥接 `@grpc/grpc-js` 直连服务端并支持 TLS/mTLS。
- [`hello-grpc-gateway`](hello-grpc-gateway)：Go 编写的 HTTP → gRPC 网关，把四种 RPC 映射为接收和返回 JSON 的 HTTP 接口。

四个客户端展示的是同一个 `LandingService` 的四种 RPC 调用：

| RPC | 调用方式 | 应用中的结果 |
|:----|:---------|:-------------|
| `Talk` | 一元调用 | `Request/Response` |
| `TalkOneAnswerMore` | 服务端流 | `Server Streaming` |
| `TalkMoreAnswerOne` | 客户端流 | `Client Streaming` |
| `TalkBidirectional` | 双向流 | `Bidirectional Streaming` |

在界面上填写 Host 和 Port，点击 **ASK gRPC Server ...** 按钮后，应用会依次执行上述四种调用，并把响应逐条显示在结果卡片中。

## 运行模式与端口

Flutter 和 Tauri 应用均支持“原生”和“Web”两种模式，Dioxus 和 Electrobun 应用为原生桌面客户端；不同模式的连接目标如下：

| 模式 | 通信路径 | Host/Port 应填写 |
|:-----|:---------|:-----------------|
| 原生模式 | 应用直接通过 gRPC 连接服务端（Flutter / Tauri / Dioxus / Electrobun） | gRPC 服务端，默认 `localhost:9996` |
| Web 模式 | 浏览器通过 JSON HTTP 调用网关，再由网关转发给 gRPC 服务端（Flutter / Tauri） | HTTP 网关，默认 `localhost:9997` |

Web 模式**不是**浏览器直连 gRPC，也不是 gRPC-Web。浏览器无法直接建立 gRPC 的 HTTP/2 连接，因此 Flutter 和 Tauri 在 Web 环境下改为调用 [`hello-grpc-gateway`](hello-grpc-gateway) 的 HTTP 接口：

```text
/api/talk
/api/talkOneAnswerMore
/api/talkMoreAnswerOne
/api/talkBidirectional
```

这些接口接收 JSON 请求，所以在 Web 模式下需要同时启动 gRPC 服务端（9996）和网关（9997）。界面默认端口是 9996，使用 Web 模式时请改为网关端口，通常是 **9997**。

> Flutter 与 Tauri 的原生模式当前默认使用明文 gRPC 连接；`hello-grpc-dioxus`、`hello-grpc-electrobun` 与 `hello-grpc-gateway` 均支持通过 `GRPC_HELLO_SECURE=Y` / 界面 TLS 开关连接启用了 TLS/mTLS 的服务端。

## 先启动后端

以下命令从仓库根目录执行。任意一种语言的 gRPC 服务端都可以，只要监听 9996 即可，例如 Go 实现：

```bash
cd hello-grpc-go
./scripts/server_start.sh
```

Windows 可使用 `scripts/server_start.ps1`。Go 服务端默认只监听 `127.0.0.1:9996`。

Web 模式还需要启动网关：

```bash
cd hello-grpc-app/hello-grpc-gateway
go run .
```

网关默认连接 `localhost:9996`，并在 `9997` 端口提供 HTTP 接口。可通过环境变量调整：

```bash
GRPC_SERVER=localhost GRPC_SERVER_PORT=9996 GATEWAY_PORT=9997 go run .
```

## hello-grpc-flutter

### 功能

- 使用 Flutter + Provider 实现界面，展示主机、端口和调用结果。
- 原生平台使用 [grpc-dart](https://pub.dev/packages/grpc) 直接连接 gRPC 服务端，完整调用四种 RPC。
- Web 平台使用 `lib/conn/web_grpc_client.dart` 中的 `WebGrpcClient`，通过 HTTP 网关模拟四种 RPC。
- 自动识别当前平台（Android、iOS、macOS、Windows、Linux、Web），并在标题中显示。
- 请求中的 `meta` 字段：原生模式为 `FLUTTER`，Web 模式为 `FLUTTER_WEB`。

主要代码：

- [`lib/main.dart`](hello-grpc-flutter/lib/main.dart)：界面、连接配置和四种 RPC 调用。
- [`lib/conn/web_grpc_client.dart`](hello-grpc-flutter/lib/conn/web_grpc_client.dart)：Web 模式的 HTTP 网关客户端。
- [`lib/common`](hello-grpc-flutter/lib/common)：由 `protos/landing.proto` 生成的 Dart/gRPC 代码。

### 如何使用

前置条件：安装 Flutter SDK（`pubspec.yaml` 要求 Dart `>=3.0.6 <4.0.0`）以及目标平台的工具链。

```bash
cd hello-grpc-app/hello-grpc-flutter
flutter pub get
```

**原生模式**（先启动 9996 上的 gRPC 服务端）：

```bash
flutter run -d windows   # 也可换成 macos、linux、android、ios 或具体设备 ID
```

打开应用后保持 Host 为 `localhost`、Port 为 `9996`，点击 **ASK gRPC Server From Flutter**。

**Web 模式**（先启动 gRPC 服务端和 9997 上的网关）：

```bash
flutter run -d chrome
```

在页面中把 Port 从 `9996` 改为 `9997`，点击按钮。Web 模式会调用网关的 `/api/talk*` 接口，结果中会出现 `Web Request/Response`、`Web Server Streaming` 等标记。

> 仓库根 `.gitignore` 忽略了 `android/`、`ios/`、`web/`、`windows/`、`macos/`、`linux/` 等平台目录。如果本地缺少某个平台的脚手架，请先在项目目录执行 `flutter create --platforms=web .`（或替换为需要的平台）生成后再运行。

## hello-grpc-tauri

### 功能

- Tauri 2 桌面应用：前端为原生 JavaScript/CSS，后端为 Rust，使用 Tauri IPC 连接前后端。
- 原生模式由 Rust 侧的 [tonic](https://github.com/hyperium/tonic) 客户端直接连接 gRPC 服务端，支持一元调用、服务端流、客户端流和双向流；流式响应通过 Tauri 事件回传前端。
- Web 模式在浏览器中运行时自动启用（通过是否存在 `window.__TAURI__` 判断），使用 `src/modules/web_grpc_client.js` 调用 HTTP 网关。
- 连接设置通过 Tauri Store 插件持久化，下次启动时自动加载。
- 请求中的 `meta` 字段：原生模式为 `TAURI`，Web 模式为 `TAURI_WEB`。

主要代码：

- [`src/main.js`](hello-grpc-tauri/src/main.js)：界面逻辑、模式检测和调用流程。
- [`src/modules/web_grpc_client.js`](hello-grpc-tauri/src/modules/web_grpc_client.js)：Web 模式的 HTTP 网关客户端。
- [`src-tauri/src/grpc_client.rs`](hello-grpc-tauri/src-tauri/src/grpc_client.rs)：Rust/tonic gRPC 客户端。
- [`src-tauri/src/commands.rs`](hello-grpc-tauri/src-tauri/src/commands.rs)：暴露给前端的 Tauri 命令和流式事件。
- [`src-tauri/build.rs`](hello-grpc-tauri/src-tauri/build.rs)：构建时根据 `proto/landing.proto` 生成 Rust gRPC 代码。

### 如何使用

前置条件：

- Node.js 与 npm。
- Rust 工具链（Cargo）和对应平台的 Tauri 依赖（Windows 的 WebView2、Linux 的 WebKitGTK、macOS 的 Xcode Command Line Tools 等）。
- `protoc` 已安装并在 `PATH` 中：`build.rs` 使用 `tonic-build` 在编译时生成 gRPC 代码，缺少 `protoc` 会导致构建失败。

```bash
cd hello-grpc-app/hello-grpc-tauri
npm install
npm run dev     # 启动桌面开发版（tauri dev）
npm run build   # 构建桌面安装包（tauri build）
```

构建产物位于 `src-tauri/target/release/bundle/` 下对应平台的目录中。

**原生模式**（先启动 9996 上的 gRPC 服务端）：

直接运行 `npm run dev`，或安装 `npm run build` 生成的桌面程序。应用启动时 Host 会尝试取本机 IP；如果服务端只监听 `127.0.0.1`（例如本仓库的 Go 服务端），请把 Host 改为 `localhost`，Port 保持 `9996`，然后点击 **ASK gRPC Server From Tauri**。也可以让服务端监听 `0.0.0.0:9996` 后再使用本机 IP。

**Web 模式**（先启动 gRPC 服务端和 9997 上的网关）：

`src/` 本身是静态前端，直接托管即可。例如在另一个终端执行：

```bash
cd hello-grpc-app/hello-grpc-tauri
python -m http.server 8080 --directory src
```

然后访问 <http://localhost:8080>。由于页面中没有 Tauri API，应用会自动进入 Web 模式；把 Port 改为 `9997` 后点击按钮即可通过网关调用 gRPC 服务端。

### 测试

```bash
cd hello-grpc-app/hello-grpc-tauri/src-tauri
cargo test
```

## hello-grpc-dioxus

### 功能

- 基于 [Dioxus 0.7](https://github.com/dioxuslabs/dioxus) 的纯 Rust 跨平台桌面应用（Windows、macOS、Linux），无需 Node.js 前端构建链。
- 使用 [tonic 0.14](https://github.com/hyperium/tonic) 直接连接 gRPC 服务端，支持 HTTP/2 keepalive 与 gzip 压缩，支持一键执行全部四种 RPC 或单独触发任意一种 RPC。
- 支持明文与 TLS/mTLS 连接（遵循 `GRPC_HELLO_SECURE=Y`、`TLS_SERVER_NAME`、`CERT_BASE_PATH` 约定，证书缺失时 fail fast），并可从环境变量自动预填界面默认值。
- 请求中的 `meta` 字段为 `DIOXUS`。

主要代码：

- [`src/main.rs`](hello-grpc-dioxus/src/main.rs)：Dioxus Desktop 启动入口与窗口配置。
- [`src/ui.rs`](hello-grpc-dioxus/src/ui.rs) & [`src/styles.css`](hello-grpc-dioxus/src/styles.css)：深色主题界面、连接配置、TLS 展开项与实时分级日志面板。
- [`src/grpc_client.rs`](hello-grpc-dioxus/src/grpc_client.rs)：Tonic gRPC 客户端（四种 RPC、TLS/mTLS）及进程内 Mock 服务端单元测试。
- [`build.rs`](hello-grpc-dioxus/build.rs)：构建时直接从 `../../proto/landing.proto` 生成 Rust gRPC 代码。

### 如何使用

前置条件：

- Rust 工具链（Edition 2024 / Rust 1.85+）与 `protoc`（在 `PATH` 中）。
- 平台 WebView 运行时（Windows WebView2、macOS WebKit、Linux `webkit2gtk` / `gtk3`）。
- 可选：安装 [Dioxus CLI (`dx`)](https://dioxuslabs.com/learn/0.7/getting_started) 以支持热重载和打包。

先启动 9996 端口的任意语言 gRPC 服务端，然后运行：

```bash
cd hello-grpc-app/hello-grpc-dioxus
cargo run

# 或使用 Dioxus CLI 热重载运行
dx serve --platform desktop
```

打开应用后确认 Host 为 `localhost`、Port 为 `9996`（若服务端开启 TLS，勾选 **TLS** 并填写证书目录），点击 **Run All 4 RPCs** 或单独点击任一 RPC 按钮即可查看实时调用日志。

### 测试

```bash
cd hello-grpc-app/hello-grpc-dioxus
cargo test
```

## hello-grpc-electrobun

### 功能

- 基于 [Electrobun](https://github.com/blackboardsh/electrobun) 与 [Bun](https://bun.sh) 的跨平台 TypeScript 桌面应用（Windows、macOS、Linux），使用系统原生 WebView 渲染界面、Bun 主进程执行网络调用。
- 主进程通过 `@grpc/grpc-js` 与 `@grpc/proto-loader` 直接加载共享 [`proto/landing.proto`](../proto/landing.proto)，并通过 `BrowserView.defineRPC` / `Electroview.defineRPC` 向界面暴露类型安全的 RPC 通道。
- 支持一键执行全部四种 RPC 或单独触发任意一种 RPC，支持 HTTP/2 keepalive、gzip 压缩与 TLS/mTLS（遵循 `GRPC_HELLO_SECURE=Y`、`TLS_SERVER_NAME`、`CERT_BASE_PATH`，证书缺失时 fail fast）。
- 请求中的 `meta` 字段为 `ELECTROBUN`。

主要代码：

- [`electrobun.config.ts`](hello-grpc-electrobun/electrobun.config.ts)：Electrobun 应用元数据、主进程/视图入口与资源复制配置。
- [`src/shared/rpc.ts`](hello-grpc-electrobun/src/shared/rpc.ts)：Bun 主进程与 WebView 之间共享的强类型 RPC Schema。
- [`src/bun/index.ts`](hello-grpc-electrobun/src/bun/index.ts) & [`src/bun/grpc_client.ts`](hello-grpc-electrobun/src/bun/grpc_client.ts)：主进程窗口创建、RPC 注册与 `@grpc/grpc-js` 客户端实现。
- [`src/mainview/`](hello-grpc-electrobun/src/mainview)：深色主题桌面界面（`index.html`、`style.css`、`index.ts`）。

### 如何使用

前置条件：安装 [Bun](https://bun.sh) 1.2+ 及对应平台的系统 WebView 运行时（Windows WebView2、macOS WebKit、Linux WebKitGTK）。

先启动 9996 端口的任意语言 gRPC 服务端，然后运行：

```bash
cd hello-grpc-app/hello-grpc-electrobun
bun install
bun run dev     # 启动 Electrobun 桌面开发版
bun run build   # 构建原生桌面应用包
```

### 测试

```bash
cd hello-grpc-app/hello-grpc-electrobun
bun run typecheck
bun test
```

## 统一构建脚本

[`build-app.sh`](build-app.sh) 可以批量构建两个应用的安装包，构建产物输出到 `hello-grpc-app/build_output/`。脚本为 Bash 脚本，Windows 建议在 Git Bash 或 WSL 中运行：

```bash
cd hello-grpc-app
./build-app.sh flutter                 # 构建 Flutter 应用
./build-app.sh tauri windows           # 构建 Tauri 的 Windows 安装包
./build-app.sh tauri macos linux       # 构建 Tauri 的 macOS 和 Linux 安装包
```

查看所有选项：

```bash
./build-app.sh --help
```

Flutter 各平台目录被根 `.gitignore` 忽略，使用构建脚本前请确保本地已经生成所需平台的脚手架。
