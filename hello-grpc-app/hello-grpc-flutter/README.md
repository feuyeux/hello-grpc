# Hello gRPC — Flutter App

Cross-platform gRPC client built with Flutter and Provider, targeting Android, iOS, macOS, Windows, Linux, and Web.

## Features

- Flutter + Provider UI showing host, port, platform info, and per-RPC results.
- Native platforms use [grpc-dart](https://pub.dev/packages/grpc) to call `LandingService` directly and exercise all four gRPC communication patterns:
  1. **Unary** (`Talk`)
  2. **Server Streaming** (`TalkOneAnswerMore`)
  3. **Client Streaming** (`TalkMoreAnswerOne`)
  4. **Bidirectional Streaming** (`TalkBidirectional`)
- Web builds use `WebGrpcClient` (`lib/conn/web_grpc_client.dart`) to call the HTTP JSON gateway (`hello-grpc-gateway`) because browsers cannot open gRPC HTTP/2 connections directly.
- Detects and displays the current platform (Android, iOS, macOS, Windows, Linux, Web) in the title.
- Sets request `meta` to `FLUTTER` on native platforms and `FLUTTER_WEB` in Web mode.
- Native mode currently uses plaintext gRPC (`ChannelCredentials.insecure()`).

## Prerequisites

- Flutter SDK (`pubspec.yaml` requires Dart `>=3.0.6 <4.0.0`)
- Target platform toolchains (Android SDK, Xcode, Visual Studio/CMake for Windows, etc.)

## Run & Test

```bash
cd hello-grpc-app/hello-grpc-flutter
flutter pub get

# Run widget smoke tests
flutter test
```

**Native mode** (start a gRPC server on port 9996 first):

```bash
flutter run -d windows   # or macos, linux, android, ios, or a device ID
```

Keep Host as `localhost` and Port as `9996`, then click **ASK gRPC Server From Flutter**.

**Web mode** (start both the gRPC server on 9996 and the gateway on 9997 first):

```bash
flutter run -d chrome
```

Change Port from `9996` to `9997`, then click the button. Web mode calls the gateway's `/api/talk*` endpoints and labels results with `Web Request/Response`, `Web Server Streaming`, etc.

> Platform directories such as `android/`, `ios/`, `web/`, `windows/`, `macos/`, and `linux/` are ignored by the repository root `.gitignore`. If a platform scaffold is missing locally, generate it first with `flutter create --platforms=web .` (or the required platform).

## Project Layout

- [`lib/main.dart`](lib/main.dart) — UI, connection configuration, and the four RPC calls.
- [`lib/conn/web_grpc_client.dart`](lib/conn/web_grpc_client.dart) — HTTP gateway client for Web mode.
- [`lib/common`](lib/common) — generated Dart/gRPC code from [`protos/landing.proto`](protos/landing.proto).

## Connection Settings

The UI defaults to `localhost:9996` for native gRPC and expects the gateway port (usually `9997`) in Web mode. Host and port can be edited directly in the UI.
