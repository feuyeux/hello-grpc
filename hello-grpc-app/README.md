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

各客户端的详细功能、前置条件、运行步骤和测试方式请参阅对应目录的 README。

四个客户端展示的是同一个 `LandingService` 的四种 RPC 调用：

| RPC | 调用方式 | 应用中的结果 |
|:----|:---------|:-------------|
| `Talk` | 一元调用 | `Request/Response` |
| `TalkOneAnswerMore` | 服务端流 | `Server Streaming` |
| `TalkMoreAnswerOne` | 客户端流 | `Client Streaming` |
| `TalkBidirectional` | 双向流 | `Bidirectional Streaming` |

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

Web 模式还需要启动 [`hello-grpc-gateway`](hello-grpc-gateway)；其启动方式、接口说明、环境变量与 TLS 配置见 [`hello-grpc-gateway/README.md`](hello-grpc-gateway/README.md)。

## 统一构建脚本

[`build-app.sh`](build-app.sh) 可以批量构建 Flutter、Tauri 和 Gateway 应用的安装包，构建产物输出到 `hello-grpc-app/build_output/`。脚本为 Bash 脚本，Windows 建议在 Git Bash 或 WSL 中运行：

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
