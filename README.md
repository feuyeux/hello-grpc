<!-- markdownlint-disable MD033 MD045 -->

# Hello gRPC 

**Comprehensive gRPC examples and tutorials across 12 programming languages**

*Learn gRPC with comprehensive tutorials, examples, and best practices for Java, Go, Python, Node.js, Rust, C++, C#, Kotlin, Swift, Dart, PHP, and TypeScript*

---

*A comprehensive collection of gRPC examples and tutorials covering microservices, distributed systems, and modern API development across multiple programming languages.*

[![GitHub stars](https://img.shields.io/github/stars/feuyeux/hello-grpc?style=social)](https://github.com/feuyeux/hello-grpc/stargazers)
[![GitHub forks](https://img.shields.io/github/forks/feuyeux/hello-grpc?style=social)](https://github.com/feuyeux/hello-grpc/network/members)
[![GitHub issues](https://img.shields.io/github/issues/feuyeux/hello-grpc)](https://github.com/feuyeux/hello-grpc/issues)
[![GitHub license](https://img.shields.io/github/license/feuyeux/hello-grpc)](https://github.com/feuyeux/hello-grpc/blob/main/LICENSE)
[![Docker Pulls](https://img.shields.io/docker/pulls/feuyeux/grpc_server_java)](https://hub.docker.com/u/feuyeux)

This repository demonstrates comparable gRPC implementations across 12 programming languages, plus desktop/web applications and an HTTP → gRPC gateway, with Docker, Kubernetes, service mesh, TLS, and observability examples. It is a learning and interoperability repository rather than a drop-in production platform.

On macOS 26+ with Apple silicon, the Dockerfile-based build and run scripts can use Apple's `container` OCI runtime; see [docker/CONTAINER_RUNTIME.md](docker/CONTAINER_RUNTIME.md).



## Supported Programming Languages & Frameworks

Each implementation covers the same four RPC shapes and shared protobuf contract. Ecosystem-specific capabilities and verification status can differ; see the [feature parity matrix](doc/parity-matrix.md) for the audited details.

| No. | Language                     | gRPC Library                                                    | Recommended IDE  |
|:----|:-----------------------------|:----------------------------------------------------------------|:-----------------|
| 1   | [C++](hello-grpc-cpp)        | **[gRPC](https://github.com/grpc/grpc/releases)**               | [CLion][15]      |
| 2   | [Rust](hello-grpc-rust)      | **[Tonic](https://lib.rs/crates/tonic/versions)**               | [RustRover][31]  |
| 3   | [Java](hello-grpc-java)      | **[gRPC-Java](https://github.com/grpc/grpc-java/releases)**     | [IntelliJ IDEA][4]        |
| 4   | [Go](hello-grpc-go)          | **[gRPC-Go](https://github.com/grpc/grpc-go/releases)**         | [GoLand][6]      |
| 5   | [C#](hello-grpc-csharp)      | **[gRPC-dotnet](https://github.com/grpc/grpc-dotnet/releases)** | [Rider][20]      |
| 6   | [Python](hello-grpc-python)  | **[grpcio](https://pypi.org/project/grpcio-tools)**             | [PyCharm][12]    |
| 7   | [Node.js](hello-grpc-nodejs) | **[@grpc/grpc-js](https://www.npmjs.com/package/@grpc/grpc-js)**      | [WebStorm][10]   |
| 8   | [TypeScript](hello-grpc-ts)  | **[gRPC-js](https://www.npmjs.com/package/@grpc/grpc-js)**      | [WebStorm][10]   |
| 9   | [Dart](hello-grpc-dart)      | **[grpc-dart](https://pub.dev/packages/grpc)**                  | [Android Studio][46] / [VS Code][47] |
| 10  | [Kotlin](hello-grpc-kotlin)  | **[gRPC-Kotlin](https://github.com/grpc/grpc-kotlin/releases)** | [IntelliJ IDEA][4]        |
| 11  | [Swift](hello-grpc-swift)    | **[gRPC-Swift](https://github.com/grpc/grpc-swift/releases)**   | [Xcode][32]    |
| 12  | [PHP](hello-grpc-php)        | **[gRPC-PHP](https://packagist.org/packages/grpc/grpc)**        | [PhpStorm][33]   |

## Desktop, Web & Gateway Applications

[`hello-grpc-app/`](hello-grpc-app) contains end-to-end clients and an HTTP gateway built on the same [`proto/landing.proto`](proto/landing.proto) contract:

- [`hello-grpc-flutter`](hello-grpc-app/hello-grpc-flutter/README.md) — Flutter client for Android, iOS, desktop, and Web.
- [`hello-grpc-tauri`](hello-grpc-app/hello-grpc-tauri/README.md) — Tauri 2 desktop client with a Rust/Tonic backend and static web mode.
- [`hello-grpc-dioxus`](hello-grpc-app/hello-grpc-dioxus/README.md) — pure-Rust Dioxus 0.7 desktop client using Tonic.
- [`hello-grpc-electrobun`](hello-grpc-app/hello-grpc-electrobun/README.md) — Electrobun + Bun/TypeScript desktop client using `@grpc/grpc-js`.
- [`hello-grpc-gateway`](hello-grpc-app/hello-grpc-gateway/README.md) — Go HTTP/JSON → gRPC gateway used by the web clients.

See [`hello-grpc-app/README.md`](hello-grpc-app/README.md) for the topology, native/web connection modes, and per-app documentation.

## gRPC Architecture & Communication Patterns

![gRPC Architecture Diagram](doc/diagram/hello-grpc.svg)

### Communication Models

1. **Unary RPC** - Simple request-response (like HTTP REST)
2. **Server Streaming** - One request, multiple responses
3. **Client Streaming** - Multiple requests, one response  
4. **Bidirectional Streaming** - Both sides send multiple messages independently

### Architecture Patterns

- **Microservices** - Service-to-service communication
- **API Gateway** - HTTP/REST to gRPC transcoding
- **Load Balancing** - Client-side and server-side strategies
- **Service Discovery** - Consul, etcd, Kubernetes DNS integration
- **Resilience** - Circuit breakers, retries, fault tolerance

## Feature Implementation Status

### Implementation Matrix

| Language   | Headers | TLS      | Proxy | [Docker][39] | Build System             | Unit Testing            | Logging         |
|:-----------|:--------|:---------|:------|:------------|:-------------------------|:------------------------|:----------------|
| Java       | ✅      | ✅ mTLS  | ✅    | ✅          | [Maven][1]               | [JUnit 5][2]            | [Log4j2][3]     |
| Go         | ✅      | ✅ mTLS  | ✅    | ✅          | [Go Modules][40]         | [Go Testing][41]        | [Logrus][5]     |
| Node.js    | ✅      | ✅ TLS   | ✅    | ✅          | [npm][7]                 | [Mocha][8]              | [Winston][9]    |
| TypeScript | ✅      | ✅ TLS   | ✅    | ✅          | [npm][7] & [TSC][29]     | [Mocha / ts-mocha][42]  | [Winston][9]    |
| Python     | ✅      | ✅ mTLS  | ✅    | ✅          | [pip][11]                | [unittest][43]          | [logging][44]   |
| Rust       | ✅      | ✅ mTLS  | ✅    | ✅          | [Cargo][13]              | [Rust Test][45]         | [log4rs][14]    |
| C++        | ✅      | ✅ mTLS  | ✅    | ✅          | [Bazel][37]/[CMake][16]  | [Catch2][24]            | [glog][17]      |
| C#         | ✅      | ✅ mTLS  | ✅    | ✅          | [NuGet][18]              | [NUnit][30]             | [log4net][19]   |
| Kotlin     | ✅      | ✅ mTLS  | ✅    | ✅          | [Gradle][21]             | [JUnit 5][2]            | [Log4j2][3]     |
| Swift      | ✅      | ✅ TLS   | ✅    | ✅          | [SPM][22]                | [Swift Testing][38]     | [swift-log][23] |
| Dart       | ✅      | ✅ TLS   | ✅    | ✅          | [Pub][25]                | [Test][27]              | [Logger][26]    |
| PHP        | ✅      | ✅ mTLS  | ✅    | ✅          | [Composer][34]            | [PHPUnit][35]           | [Monolog][36]   |

The matrix above describes repository implementation paths. Runtime support still depends on the host toolchain and upstream libraries; the parity matrix records the latest commands and known platform blockers.

## More Examples & Documentation

- [`hello-grpc-app/`](hello-grpc-app) — Flutter, Tauri, Dioxus, and Electrobun clients plus the HTTP → gRPC gateway.
- [`integration-tests/`](integration-tests) — cross-language interoperability tests (`test-interop.sh`).
- [`docker/`](docker) — multi-language Dockerfiles, build/run scripts, and smoke tests ([README](docker/README.md)).
- [`scripts/tls/`](scripts/tls) — TLS/mTLS certificates and start/test scripts ([README](scripts/tls/README.md)).
- [`scripts/proxy/`](scripts/proxy) — proxy examples ([README](scripts/proxy/README.md)).
- [`scripts/k8s/`](scripts/k8s) — Kubernetes, Helm, and service mesh manifests.
- [`scripts/benchmark/`](scripts/benchmark) — ghz benchmark scripts.
- [`doc/parity-matrix.md`](doc/parity-matrix.md) — 12 × 23 feature parity audit with verification notes.
- [`proto/landing.proto`](proto/landing.proto) — canonical `LandingService` contract for all language implementations; [`proto-gateway/landing2.proto`](proto-gateway/landing2.proto) is a separate gateway experiment contract.

## Project Statistics

[![Repo size](https://img.shields.io/github/repo-size/feuyeux/hello-grpc)](https://github.com/feuyeux/hello-grpc)
[![Last commit](https://img.shields.io/github/last-commit/feuyeux/hello-grpc)](https://github.com/feuyeux/hello-grpc/commits)
[![Commit activity](https://img.shields.io/github/commit-activity/m/feuyeux/hello-grpc)](https://github.com/feuyeux/hello-grpc/graphs/commit-activity)
[![Contributors](https://img.shields.io/github/contributors/feuyeux/hello-grpc)](https://github.com/feuyeux/hello-grpc/graphs/contributors)

### Star History

[![Star History Chart](https://api.star-history.com/svg?repos=feuyeux/hello-grpc&type=Date)](https://star-history.com/#feuyeux/hello-grpc&Date)

[1]: <https://maven.apache.org/>
[2]: <https://junit.org/junit5/>
[3]: <https://logging.apache.org/log4j>
[4]: <https://www.jetbrains.com/idea/>
[5]: <https://github.com/sirupsen/logrus>
[6]: <https://www.jetbrains.com/go/>
[7]: <https://www.npmjs.com/>
[8]: <https://www.npmjs.com/package/mocha>
[9]: <https://www.npmjs.com/package/winston>
[10]: <https://www.jetbrains.com/webstorm/>
[11]: <https://pypi.org/project/pip/>
[12]: <https://www.jetbrains.com/pycharm/>
[13]: <https://doc.rust-lang.org/cargo/>
[14]: <https://docs.rs/log4rs>
[15]: <https://www.jetbrains.com/clion/>
[16]: <https://cmake.org/>
[17]: <https://github.com/google/glog>
[18]: <https://www.nuget.org/>
[19]: <https://logging.apache.org/log4net/>
[20]: <https://www.jetbrains.com/rider/>
[21]: <https://gradle.org/>
[22]: <https://www.swift.org/package-manager/>
[23]: <https://github.com/apple/swift-log>
[24]: <https://github.com/catchorg/Catch2>
[25]: <https://dart.dev/guides/packages>
[26]: <https://pub.dev/packages/logger>
[27]: <https://pub.dev/packages/test>
[28]: <https://yarnpkg.com/>
[29]: <https://www.typescriptlang.org/docs/handbook/compiler-options.html>
[30]: <https://nunit.org/>
[31]: <https://www.jetbrains.com/rust/>
[32]: <https://developer.apple.com/xcode/>
[33]: <https://www.jetbrains.com/phpstorm/>
[34]: <https://getcomposer.org/>
[35]: <https://phpunit.de/>
[36]: <https://github.com/Seldaek/monolog>
[37]: <https://bazel.build/>
[38]: <https://github.com/apple/swift-testing>
[39]: <https://www.docker.com/>
[40]: <https://github.com/golang/go/wiki/Modules>
[41]: <https://golang.org/pkg/testing/>
[42]: <https://www.npmjs.com/package/ts-mocha>
[43]: <https://docs.python.org/3/library/unittest.html>
[44]: <https://docs.python.org/3/library/logging.html>
[45]: <https://doc.rust-lang.org/book/ch11-00-testing.html>
[46]: <https://developer.android.com/studio>
[47]: <https://code.visualstudio.com/>
