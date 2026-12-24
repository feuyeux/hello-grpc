# hello-grpc Feature Parity Matrix

**12 x 23 matrix** - 12 languages x 23 capability columns (A1-A10, B1-B7, C1-C6).

Symbols: ✅ = implemented and registered on the current source path · ⚪ = absent, stub-only, or not registered

Build/runtime verification blockers are tracked separately in the verification notes. They do not change a feature cell when the source implementation is present and wired.

## Audit Scope

This document reflects a source audit plus the verification commands recorded below. A source-level ✅ does not imply that every deployment combination or cross-language pair was exercised on every platform.

## Audit Rules

- Build verification blockers (for example missing upstream `grpc-swift` Windows support) do not downgrade feature cells. A ✅ means the source implementation is present and wired, not that the language builds and passes CI on every platform.
- Generated protobuf bindings, `vendor/`, `node_modules/`, virtualenvs, and build outputs are not counted as feature implementations.
- A helper alone is not counted. The feature must be wired into the server/client path used by the language implementation.
- Metrics are counted for B2 only when an `rpc_calls_total`-style instrument or externally readable counter is created and incremented from the running RPC path behind the `GRPC_HELLO_OTEL=Y` gate. A process-local integer that only logs its value is not counted.
- Reflection is counted for C4 only when the service can answer reflection requests, not when a placeholder service returns `UNIMPLEMENTED`.
- Deployment columns C1-C3 count repository assets. C6 requires a GitHub Actions job that runs the language build/test command and propagates failures; a placeholder workflow does not count.

## Column Legend

### Group A - Core gRPC Features

| ID | Feature |
|----|---------|
| A1 | Unary RPC |
| A2 | Server-streaming RPC |
| A3 | Client-streaming RPC |
| A4 | Bidirectional-streaming RPC |
| A5 | TLS / secure channel |
| A6 | Metadata (headers) propagation |
| A7 | Error status mapping |
| A8 | Client retry policy (A6 client retries, `UNAVAILABLE`, channel-level service config or equivalent application-level retry) |
| A9 | Client-side HTTP/2 keepalive |
| A10 | gzip message compression (channel/call level) |

### Group B - Observability

| ID | Feature |
|----|---------|
| B1 | Structured logging |
| B2 | Metrics (`rpc_calls_total` counter, OTel-gated) |
| B3 | Distributed tracing - span creation |
| B4 | Distributed tracing - context propagation |
| B5 | Distributed tracing - per-RPC attributes (`rpc.system`, `rpc.method`) |
| B6 | OTel SDK wired (`GRPC_HELLO_OTEL=Y`) |
| B7 | Health-check endpoint |

### Group C - Deployment & Operations

| ID | Feature |
|----|---------|
| C1 | Docker image / Dockerfile |
| C2 | Kubernetes manifest |
| C3 | Helm chart |
| C4 | gRPC server reflection |
| C5 | Interceptor / middleware chain |
| C6 | CI pipeline (GitHub Actions) |

---

## Parity Matrix

| Lang       | A1 | A2 | A3 | A4 | A5 | A6 | A7 | A8 | A9 | A10 | B1 | B2 | B3 | B4 | B5 | B6 | B7 | C1 | C2 | C3 | C4 | C5 | C6 |
|------------|----|----|----|----|----|----|----|----|----|-----|----|----|----|----|----|----|----|----|----|----|----|----|----|
| Go         | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅  | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Python     | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅  | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Java       | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅  | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| C++        | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅  | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Rust       | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅  | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Node.js    | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅  | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| TypeScript | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅  | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| C#         | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅  | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Kotlin     | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅  | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Swift      | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅  | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Dart       | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅  | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| PHP        | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅  | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |

**A8 implementation note**: Go, Python, Java, C++, Node.js, TypeScript, C#, Kotlin, and PHP implement A8 as a channel-level `grpc.service_config` `retryPolicy` (maxAttempts=4, initialBackoff=0.1s, maxBackoff=1s, multiplier=2.0, retryable=`UNAVAILABLE`) applied at connection setup. Rust (`hello-grpc-rust/src/common/conn.rs`), Swift (`hello-grpc-swift/Sources/Common/Retry.swift`), and Dart (`hello-grpc-dart/lib/conn/retry.dart`) implement the same policy as an application-level retry wrapper around the unary `Talk` call, because tonic, grpc-swift, and the Dart `grpc` package have no built-in service-config/retryPolicy support.

**A10 implementation note**: gzip compression is enabled at the client channel/call level across all 12 languages: Go (`grpc.UseCompressor(gzip.Name)`), Python (`compression=grpc.Compression.Gzip` channel kwarg), Java (`.withCompression("gzip")` on both stubs), Kotlin (`.withCompression("gzip")` on the coroutine stub), C++ (`grpc.default_compression_algorithm` / `SetCompressionAlgorithm(GRPC_COMPRESS_GZIP)` channel arg), C# (`GrpcChannelOptions.CompressionProviders` with `GzipCompressionProvider`), Node.js/TypeScript (`grpc.default_compression_algorithm: 2` channel arg on `@grpc/grpc-js`), PHP (`grpc.default_compression_algorithm => 2` channel arg), Rust (`tonic`'s `send_compressed`/`accept_compressed(CompressionEncoding::Gzip)` with the `gzip` cargo feature enabled), Swift (`grpc-swift` 2.x `.gzip` compression on client/server transport config), and Dart (`CallOptions(compression: const GzipCodec())` on the client/proxy stubs with `CodecRegistry(codecs: [const IdentityCodec(), const GzipCodec()])` registered on both client channels and `grpc.Server.create`).

---

## Summary by Language

| Lang       | ✅ | ⚪ | Remaining gaps |
|------------|---|---|----------------|
| Go         | 23 | 0 | None |
| Python     | 23 | 0 | None |
| Java       | 23 | 0 | None |
| C++        | 23 | 0 | None |
| Rust       | 23 | 0 | None |
| Node.js    | 23 | 0 | None |
| TypeScript | 23 | 0 | None |
| C#         | 23 | 0 | None |
| Kotlin     | 23 | 0 | None |
| Swift      | 23 | 0 | None |
| Dart       | 23 | 0 | None |
| PHP        | 23 | 0 | None |

## Notes on Implementation Parity

- **Core RPC parity**: `proto/landing.proto` defines the four RPC shapes, and each language server implements all four methods on its registered `LandingService` path. The matching clients exercise all four call shapes.
- **TLS and metadata**: TLS is wired through each language's connection/server startup path using `GRPC_HELLO_SECURE` or equivalent command-line handling. Metadata/header propagation is counted where headers are read from incoming calls and forwarded to backend/proxy calls or injected by client/server interceptors.
- **Error mapping**: Error status mapping is present through language-local `ErrorMapper` helpers or explicit `Status`/exception translation on RPC failures.
- **Observability**: B2 is counted where an `rpc_calls_total`-style instrument or externally readable metrics endpoint is incremented from the RPC path behind `GRPC_HELLO_OTEL=Y`. C++ (`opentelemetry-cpp` `MeterProvider`), Swift (`opentelemetry-swift-core` `MeterProviderSdk`), and PHP (`open-telemetry/sdk` `MeterProvider`) register native OTel `rpc_calls_total` counters; Dart exposes an OTel-gated Prometheus `/metrics` HTTP endpoint (`port + 1` or `GRPC_METRICS_PORT`) serving `rpc_calls_total` because the pinned Dart `opentelemetry` package exposes metrics only through private APIs.
- **C++ observability**: `hello-grpc-cpp/MODULE.bazel` links `opentelemetry-cpp` (`1.19.0.bcr.2`) and `common/otel.cc` wires `TracerProvider` (`OStreamSpanExporter`), `MeterProvider` (`OStreamMetricExporter` + `rpc_calls_total` `UInt64Counter`), W3C `HttpTraceContext` extract/inject, and per-RPC `rpc.system`/`rpc.service`/`rpc.method` attributes behind `GRPC_HELLO_OTEL=Y`.
- **Swift source parity**: Swift registers `HealthService` and `ReflectionService` in `HelloServer.swift`, and enables `HelloServerInterceptor`/`HelloClientInterceptor` (emitting spans and incrementing the `MeterProviderSdk` `rpc_calls_total` `LongCounter`) when `GRPC_HELLO_OTEL=Y`. The source implementation is counted even though Windows build verification is still blocked by upstream `grpc-swift` Windows support.
- **Dart reflection**: Dart has a handwritten reflection service that answers service listing, file-by-filename, and file-containing-symbol requests for `landing.proto`.
- **PHP middleware and reflection**: PHP registers handwritten health (`HealthServiceImpl`) and server reflection (`ReflectionServiceImpl`, supporting both `v1alpha` and `v1` service listing and `landing.proto` descriptor lookups) services alongside `LandingService`, and uses a service-level middleware chain because the PHP gRPC extension does not expose a standard server interceptor hook.
- **etcd service discovery**: When `GRPC_HELLO_DISCOVERY=etcd` is set, the server registers its `host:port` with etcd (lease-based keepalive) and the client resolves the target address from etcd before connecting. Implemented in Go, Java, Python, Rust, C#, Node.js, TypeScript, PHP, and Kotlin (9 languages). Go and Java use their ecosystem's native etcd client (`go.etcd.io/etcd/client/v3` and `io.etcd.jetcd`); the other 7 use the etcd v3 HTTP gRPC-gateway API — no native etcd client library required. Swift and Dart are blocked: neither ecosystem has an etcd client library or an HTTP client suitable for the v3 API.

## Source Audit Evidence

| Lang | Current source evidence |
|------|-------------------------|
| Go | `server/proto_server.go` registers LandingService, health, reflection, unary interceptors, stats handler, and metrics endpoint; `server/service/proto_service.go` implements all four RPCs and records RPC calls. |
| Python | `server/protoServer.py` registers LandingService, health, reflection, logging/OTel interceptors, TLS, metrics counter, and all four RPCs. |
| Java | `server/ProtoServer.java` registers intercepted LandingService, health, and reflection; `server/LandingServiceImpl.java` implements all four RPCs and increments `rpc_calls_total`. |
| C++ | `server/proto_server.cpp` and `client/proto_client.cpp` implement all four RPCs, TLS, metadata propagation, health, reflection, interception, and native `opentelemetry-cpp` (`common/otel.cc`) tracing, W3C `traceparent` propagation, and `rpc_calls_total` counter behind `GRPC_HELLO_OTEL=Y`. |
| Rust | `src/landing/server.rs` registers LandingService with interceptor, health, reflection, TLS, lightweight metrics, and all four tonic RPC methods. |
| Node.js | `src/server/index.js` wraps the service with logging middleware, registers health and reflection, handles TLS, propagates metadata, records `rpc_calls_total`, and implements all four RPCs. |
| TypeScript | `src/hello_server.ts` mirrors the Node.js server with typed service handlers, health/reflection registration, middleware, OTel-gated counter, TLS, and metadata propagation. |
| C# | `HelloServer/ProtoServer.cs` registers gRPC services, health checks, reflection, interceptor, TLS, and OTel providers; `LandingServiceImpl.cs` implements and counts all four RPCs. |
| Kotlin | `server/ProtoServer.kt` registers intercepted LandingService, health, reflection, TLS, and OTel; `server/LandingService.kt` implements and counts all four RPCs. |
| Swift | `Sources/Server/HelloServer.swift` registers LandingService, health, reflection, TLS, and OTel interceptors; `Sources/Common/Otel.swift` wires `TracerProvider` and `MeterProviderSdk` (`rpc_calls_total` counter); `HelloService.swift` implements all four RPCs. |
| Dart | `lib/server.dart` registers LandingService, health, reflection, TLS, server interceptor, OTel tracing, OTel-gated `/metrics` HTTP endpoint (`rpc_calls_total`), gzip codec registry, metadata forwarding, and all four RPCs; `lib/client.dart` enables call-level `GzipCodec`. |
| PHP | `hello_server.php` registers LandingService, health, reflection (`ReflectionServiceImpl`), and TLS; `LandingService.php` implements all four RPCs and wraps handlers in middleware/OTel (`TracerProvider` + `MeterProvider` `rpc_calls_total` counter). |

## Verification Notes

| Language | Command | Result |
|----------|---------|--------|
| Go | `go test -race ./...` | PASS (2026-12-23), including auth, validation, panic recovery, and deadline propagation tests. |
| Python | `python -m unittest discover -s tests -v` | PASS (2026-12-23). 18 tests passed. |
| Java | `mvn test` | PASS (2026-12-23). 12 tests passed. |
| C++ | `bazel test //tests:hello_test --test_output=errors`; `bazel build //:hello_server //:hello_client` | PASS (2026-12-24). 6 test cases passed (including native OpenTelemetry SDK spans, `rpc_calls_total` counter, and W3C `traceparent` propagation); server and client built cleanly. |
| Rust | `cargo test` | PASS (2026-12-23). 11 tests passed (including 4-RPC service and retry tests). |
| Node.js | `npm test` | PASS (2026-12-23). 26 tests passed (including 4-RPC handlers, ErrorMapper, and TLS fail-fast). |
| TypeScript | `npm run compile`; `npm test` | PASS (2026-12-23). 33 tests passed (including 4-RPC handlers and TLS fail-fast). |
| C# | `dotnet test --no-restore` | PASS (2026-12-23). 18 tests passed (including 4-RPC handlers, ErrorMapper, and TLS fail-fast). |
| Kotlin | `./gradlew test` | PASS (2026-12-23), including 4-RPC coroutine and `INVALID_ARGUMENT` tests. |
| Swift | `swift test` | Source-audited (2026-12-24) against pinned `opentelemetry-swift-core` 2.6.0; Windows local build remains blocked by upstream `grpc-swift` Windows support. |
| Dart | `dart analyze`; `dart test` | PASS (2026-12-24). 0 analyzer errors; 15 tests passed (including 4-RPC, Retry, Reflection, gzip compression, and `/metrics` `rpc_calls_total` endpoint tests). |
| PHP | `php -l`; `php vendor/bin/phpunit` | PASS (2026-12-24). 11 tests and 64 assertions passed (including `LandingService` contract, `ErrorMapper`, OTel `MeterProvider`/`rpc_calls_total`, and `ReflectionServiceImpl`). |

---

## C3 Helm Chart

Helm chart at `scripts/k8s/helm/` enables/disables each language server through `values.yaml`.

---

*Last updated: 2026-12-24. Source: source audit, local language build/test verification, and GitHub Actions semantic validation. Docker image and Kubernetes deployment matrices were not executed locally in this pass.*
