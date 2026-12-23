# Hello gRPC Gateway

这是一个用 Go 编写的轻量 HTTP → gRPC 网关，把 [`LandingService`](../../proto/landing.proto) 的四种 RPC 映射为接收和返回 JSON 的 HTTP POST 接口，供浏览器应用（如 [`hello-grpc-flutter`](../hello-grpc-flutter) 和 [`hello-grpc-tauri`](../hello-grpc-tauri) 的 Web 模式）以及 `curl` 等 HTTP 客户端使用。

浏览器不能直接建立 gRPC 的 HTTP/2 连接，因此请求先通过普通 HTTP 到达网关，再由网关用 gRPC 调用后端的 `LandingService`：

```text
浏览器 / curl
      │  HTTP POST + JSON
      ▼
hello-grpc-gateway :9997
      │  gRPC（明文或 TLS）
      ▼
LandingService 服务端 :9996
```

> 本目录的网关是针对 `LandingService` 手写的 JSON 转接层，不是由 `protoc-gen-grpc-gateway` 根据 HTTP 注解生成的代码，也不提供 gRPC-Web 协议。后端可以是任意语言的实现，只要它实现了共享的 `LandingService`。

## 功能

- 支持 `LandingService` 的全部四种调用：一元、服务端流、客户端流和双向流。
- HTTP 请求和响应使用 JSON，不要求浏览器端引入 protobuf 或 gRPC 运行时。
- 支持 CORS 预检，并可通过环境变量配置允许的来源，可直接供 Web 前端调用。
- 支持到后端 gRPC 服务端的 TLS，以及由环境变量控制的连接参数。
- 为每次 gRPC 调用设置 30 秒超时，限制请求体最大为 1 MiB，并把 gRPC 错误映射为合适的 HTTP 状态码。
- 在日志中记录请求接口、HTTP 方法、状态码和耗时。

### 流式调用的 HTTP 表示

网关的 HTTP 接口是普通的请求/响应，**不会把 gRPC 流实时推送给浏览器**：

- 服务端流和双向流的多个 `TalkResponse` 会被收集到数组，等流结束后一次性返回。
- 客户端流的多个请求在同一个 JSON 数组中一次提交。
- 双向流当前按“先发送全部请求，再读取全部响应”的方式实现，而不是边发边收。

这足以让 Web 应用按与 gRPC 相同的调用顺序展示结果，但不适合需要逐条增量推送的长连接场景。

## 接口

所有 RPC 调用都使用 `POST` 和 JSON 请求体；CORS 预检请求使用 `OPTIONS`。调用前需要先启动一个实现了 `LandingService` 的 gRPC 服务端。

| 接口 | 对应的 RPC | 请求体 | 成功响应 |
|:-----|:-----------|:-------|:---------|
| `/api/talk` | `Talk`（一元） | `{"data":"1","meta":"WEB"}` | 一个 `TalkResponse` 对象 |
| `/api/talkOneAnswerMore` | `TalkOneAnswerMore`（服务端流） | `{"data":"0,1","meta":"WEB"}` | `{"results":[TalkResponse, ...]}` |
| `/api/talkMoreAnswerOne` | `TalkMoreAnswerOne`（客户端流） | `{"requests":[TalkRequest, ...]}` | 一个 `TalkResponse` 对象 |
| `/api/talkBidirectional` | `TalkBidirectional`（双向流） | `{"requests":[TalkRequest, ...]}` | `{"results":[TalkResponse, ...]}` |

其中：

- `TalkRequest` 为 `{"data":"...","meta":"..."}`。`data` 通常是要问候的语言索引，`meta` 是客户端标识；具体取值由后端服务端解释。
- `TalkResponse` 为 `{"status":200,"results":[TalkResult, ...]}`。
- `TalkResult` 为 `{"id":1730000000000000000,"type":"OK","kv":{...}}`。`id` 是后端生成的 int64 时间戳（JSON 数字），`type` 为 `OK` 或 `FAIL`，`kv` 的内容由后端决定，通常包含 `idx`、`data`、`meta` 等字段。

成功的响应带有 `Content-Type: application/json`。方法不匹配、JSON 无效、请求体过大、后端不可用等情况会返回相应的非 2xx HTTP 状态码，响应体为纯文本错误信息。

## 如何使用

### 前置条件

- Go 1.23 或更高版本（与 [`go.mod`](go.mod) 保持一致）。
- 一个正在运行的 `LandingService` gRPC 服务端。任意语言的实现都可以，默认使用仓库中 Go 实现作为示例：

```bash
cd hello-grpc-go
go run server/proto_server.go
```

服务端默认监听 `localhost:9996`。

### 启动网关

打开另一个终端：

```bash
cd hello-grpc-app/hello-grpc-gateway
go run .
```

网关默认连接 `localhost:9996` 的 gRPC 服务端，并在 `:9997` 提供 HTTP 接口。出现以下日志即表示启动成功：

```text
🔗 Gateway: localhost:9997 → gRPC Server: localhost:9996
📡 Ready to handle requests...
```

也可以调整连接目标或监听端口：

```bash
GRPC_SERVER=localhost GRPC_SERVER_PORT=9996 GATEWAY_PORT=9997 go run .
```

PowerShell 中对应写法为：

```powershell
$env:GRPC_SERVER = "localhost"
$env:GRPC_SERVER_PORT = "9996"
$env:GATEWAY_PORT = "9997"
go run .
```

构建并运行二进制：

```bash
make build
./build/grpc-gateway
```

### 调用示例

一元调用：

```bash
curl -sS -X POST http://localhost:9997/api/talk \
  -H 'Content-Type: application/json' \
  -d '{"data":"1","meta":"WEB"}'
```

服务端流（响应中的 `results` 包含后端的每一条流式响应）：

```bash
curl -sS -X POST http://localhost:9997/api/talkOneAnswerMore \
  -H 'Content-Type: application/json' \
  -d '{"data":"0,1","meta":"WEB"}'
```

客户端流（网关把数组中的每一项分别发给后端，最后返回一个响应）：

```bash
curl -sS -X POST http://localhost:9997/api/talkMoreAnswerOne \
  -H 'Content-Type: application/json' \
  -d '{"requests":[{"data":"0","meta":"WEB"},{"data":"1","meta":"WEB"}]}'
```

双向流（网关上最终表现为请求数组和响应数组）：

```bash
curl -sS -X POST http://localhost:9997/api/talkBidirectional \
  -H 'Content-Type: application/json' \
  -d '{"requests":[{"data":"0","meta":"WEB"},{"data":"2","meta":"WEB"}]}'
```

## 配置

所有配置都通过环境变量设置：

| 环境变量 | 默认值 | 说明 |
|:---------|:-------|:-----|
| `GATEWAY_PORT` | `9997` | 网关监听端口，监听所有网卡。 |
| `GRPC_SERVER` | `localhost` | 后端 gRPC 服务端主机名或 IP。 |
| `GRPC_SERVER_PORT` | `9996` | 后端 gRPC 服务端端口。 |
| `GRPC_HELLO_SECURE` | 未设置 | 设为 `Y` 时使用 TLS 连接后端；否则使用明文 gRPC。该设置只控制网关到后端的连接，网关自身仍然提供 HTTP。 |
| `CERT_BASE_PATH` | `/var/hello_grpc/client_certs` | 启用 TLS 时，包含 CA 证书 `myssl_root.cer` 的目录。 |
| `GRPC_HELLO_TLS_SERVER_NAME` | `hello.grpc.io` | TLS 握手时校验的服务端名称。 |
| `GRPC_HELLO_INSECURE_FALLBACK` | 未设置 | 设为 `Y` 时，如果 CA 证书加载失败，网关会退回到明文连接。仅供显式选择的本地调试使用，不要在生产环境开启。 |
| `CORS_ALLOWED_ORIGIN` | 未设置 | 允许的浏览器来源。可设为 `*`，或逗号分隔的来源列表（如 `http://localhost:3000,https://example.com`）。未设置时，对 `localhost` / `127.0.0.1` 来源回显该来源；其他来源统一返回 `http://localhost:3000`。 |

启用后端 TLS 的示例：

```bash
GRPC_HELLO_SECURE=Y \
CERT_BASE_PATH=/var/hello_grpc/client_certs \
GRPC_HELLO_TLS_SERVER_NAME=hello.grpc.io \
go run .
```

## 开发与测试

```bash
go test ./...
```

`common/pb` 下是依据共享 [`proto/landing.proto`](../../proto/landing.proto) 生成的 Go 代码。修改协议后需要使用 `protoc-gen-go` 和 `protoc-gen-go-grpc` 重新生成，不要手工修改生成文件。
