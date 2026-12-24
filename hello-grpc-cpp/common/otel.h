// hello-grpc-cpp OpenTelemetry wiring.
//
// Mirrors the env-gate pattern used by the other implementations:
// GRPC_HELLO_OTEL=Y installs stdout-exporting OpenTelemetry tracer and
// meter providers plus W3C TraceContext propagation. When the env var is
// unset, all helpers are no-ops and the existing server/client paths are
// preserved unchanged.

#pragma once

#include <map>
#include <memory>
#include <string>

#include "grpcpp/grpcpp.h"

namespace otel {

// Returns true iff GRPC_HELLO_OTEL=Y.
bool IsEnabled();

// Install the OpenTelemetry SDK TracerProvider, MeterProvider (with
// rpc_calls_total counter), and W3C TraceContext propagator. Idempotent;
// safe to call from both server and client mains.
void InitOtel(const std::string& service_name);

// Increment the env-gated rpc_calls_total counter.
void RecordRpcCall(const std::string& method_name,
                   const std::string& service_name = "LandingService");

// Create and end an env-gated server RPC span with rpc.system/rpc.method
// attributes, extracting W3C traceparent/tracestate from server_context if
// provided.
void EmitRpcSpan(const std::string& method_name,
                 const std::string& service_name = "LandingService",
                 const grpc::ServerContext* server_context = nullptr);

// Inject the active W3C traceparent/tracestate headers into outgoing gRPC
// client metadata when GRPC_HELLO_OTEL=Y.
void InjectContext(grpc::ClientContext& client_context);

// Inject the active W3C traceparent/tracestate headers into a plain map
// carrier (useful for testing and custom carriers).
void InjectContextToMap(std::map<std::string, std::string>& carrier);

// RAII span scope for inbound server RPCs. Extracts incoming W3C context,
// starts a kServer span with rpc.system / rpc.service / rpc.method
// attributes, activates it in RuntimeContext for downstream propagation,
// records rpc_calls_total, and ends the span on destruction.
class ServerSpanScope {
 public:
  ServerSpanScope(const std::string& method_name,
                  const grpc::ServerContext* server_context,
                  const std::string& service_name = "LandingService");
  ~ServerSpanScope();

  ServerSpanScope(const ServerSpanScope&) = delete;
  ServerSpanScope& operator=(const ServerSpanScope&) = delete;

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
};

// RAII span scope for outbound client RPCs. Starts a kClient span with
// rpc.system / rpc.service / rpc.method attributes, injects W3C traceparent
// into client_context, and ends the span on destruction.
class ClientSpanScope {
 public:
  ClientSpanScope(const std::string& method_name,
                  grpc::ClientContext& client_context,
                  const std::string& service_name = "LandingService");
  ~ClientSpanScope();

  ClientSpanScope(const ClientSpanScope&) = delete;
  ClientSpanScope& operator=(const ClientSpanScope&) = delete;

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
};

}  // namespace otel
