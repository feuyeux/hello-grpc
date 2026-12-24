// hello-grpc-cpp OpenTelemetry wiring.
//
// Opt-in via GRPC_HELLO_OTEL=Y:
//   - B2: MeterProvider + rpc_calls_total UInt64Counter (OStreamMetricExporter)
//   - B3: TracerProvider + Span creation (OStreamSpanExporter)
//   - B4: W3C TraceContext extract/inject across gRPC metadata
//   - B5: Per-RPC attributes (rpc.system=grpc, rpc.service, rpc.method)
//   - B6: Native opentelemetry-cpp SDK wired behind GRPC_HELLO_OTEL=Y

#include "common/otel.h"

#include <chrono>
#include <cstdlib>
#include <iostream>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <utility>

#include "opentelemetry/context/propagation/global_propagator.h"
#include "opentelemetry/context/propagation/text_map_propagator.h"
#include "opentelemetry/context/runtime_context.h"
#include "opentelemetry/exporters/ostream/metric_exporter_factory.h"
#include "opentelemetry/exporters/ostream/span_exporter_factory.h"
#include "opentelemetry/metrics/provider.h"
#include "opentelemetry/nostd/shared_ptr.h"
#include "opentelemetry/nostd/string_view.h"
#include "opentelemetry/nostd/unique_ptr.h"
#include "opentelemetry/sdk/metrics/export/periodic_exporting_metric_reader_factory.h"
#include "opentelemetry/sdk/metrics/export/periodic_exporting_metric_reader_options.h"
#include "opentelemetry/sdk/metrics/meter_context_factory.h"
#include "opentelemetry/sdk/metrics/meter_provider_factory.h"
#include "opentelemetry/sdk/metrics/view/view_registry_factory.h"
#include "opentelemetry/sdk/resource/resource.h"
#include "opentelemetry/sdk/trace/simple_processor_factory.h"
#include "opentelemetry/sdk/trace/tracer_provider_factory.h"
#include "opentelemetry/trace/propagation/http_trace_context.h"
#include "opentelemetry/trace/provider.h"
#include "opentelemetry/trace/scope.h"

namespace otel {
namespace {

namespace context = opentelemetry::context;
namespace metrics_api = opentelemetry::metrics;
namespace metrics_sdk = opentelemetry::sdk::metrics;
namespace nostd = opentelemetry::nostd;
namespace resource_sdk = opentelemetry::sdk::resource;
namespace trace_api = opentelemetry::trace;
namespace trace_sdk = opentelemetry::sdk::trace;

std::mutex g_otel_mutex;
bool g_initialized = false;
nostd::unique_ptr<metrics_api::Counter<uint64_t>> g_rpc_calls_counter;

class GrpcServerMetadataCarrier
    : public context::propagation::TextMapCarrier {
 public:
  explicit GrpcServerMetadataCarrier(const grpc::ServerContext* ctx)
      : ctx_(ctx) {}

  nostd::string_view Get(nostd::string_view key) const noexcept override {
    if (!ctx_) return "";
    const auto& md = ctx_->client_metadata();
    auto it = md.find(grpc::string_ref(key.data(), key.size()));
    if (it == md.end()) return "";
    return nostd::string_view(it->second.data(), it->second.size());
  }

  void Set(nostd::string_view, nostd::string_view) noexcept override {}

 private:
  const grpc::ServerContext* ctx_;
};

class GrpcClientMetadataCarrier
    : public context::propagation::TextMapCarrier {
 public:
  explicit GrpcClientMetadataCarrier(grpc::ClientContext& ctx) : ctx_(ctx) {}

  nostd::string_view Get(nostd::string_view) const noexcept override {
    return "";
  }

  void Set(nostd::string_view key, nostd::string_view value) noexcept override {
    ctx_.AddMetadata(std::string(key.data(), key.size()),
                     std::string(value.data(), value.size()));
  }

 private:
  grpc::ClientContext& ctx_;
};

class MapTextMapCarrier : public context::propagation::TextMapCarrier {
 public:
  explicit MapTextMapCarrier(std::map<std::string, std::string>& carrier)
      : carrier_(carrier) {}

  nostd::string_view Get(nostd::string_view key) const noexcept override {
    auto it = carrier_.find(std::string(key.data(), key.size()));
    if (it == carrier_.end()) return "";
    return it->second;
  }

  void Set(nostd::string_view key, nostd::string_view value) noexcept override {
    carrier_[std::string(key.data(), key.size())] =
        std::string(value.data(), value.size());
  }

 private:
  std::map<std::string, std::string>& carrier_;
};

void EnsureInitialized(const std::string& service_name) {
  std::lock_guard<std::mutex> lock(g_otel_mutex);
  if (g_initialized) return;
  g_initialized = true;

  auto resource = resource_sdk::Resource::Create({
      {"service.name", service_name},
      {"service.version", "1.0.0"},
  });

  // B3 / B6: TracerProvider with OStreamSpanExporter
  auto span_exporter =
      opentelemetry::exporter::trace::OStreamSpanExporterFactory::Create();
  auto span_processor =
      trace_sdk::SimpleSpanProcessorFactory::Create(std::move(span_exporter));
  std::unique_ptr<trace_sdk::TracerProvider> tracer_provider =
      trace_sdk::TracerProviderFactory::Create(std::move(span_processor),
                                               resource);
  trace_api::Provider::SetTracerProvider(
      nostd::shared_ptr<trace_api::TracerProvider>(tracer_provider.release()));

  // B2 / B6: MeterProvider with OStreamMetricExporter + rpc_calls_total counter
  auto metric_exporter =
      opentelemetry::exporter::metrics::OStreamMetricExporterFactory::Create();
  metrics_sdk::PeriodicExportingMetricReaderOptions reader_options;
  reader_options.export_interval_millis = std::chrono::milliseconds(5000);
  reader_options.export_timeout_millis = std::chrono::milliseconds(1000);
  auto metric_reader =
      metrics_sdk::PeriodicExportingMetricReaderFactory::Create(
          std::move(metric_exporter), reader_options);
  auto meter_context = metrics_sdk::MeterContextFactory::Create(
      metrics_sdk::ViewRegistryFactory::Create(), resource);
  meter_context->AddMetricReader(std::move(metric_reader));
  std::unique_ptr<metrics_sdk::MeterProvider> meter_provider =
      metrics_sdk::MeterProviderFactory::Create(std::move(meter_context));
  nostd::shared_ptr<metrics_api::MeterProvider> shared_meter_provider(
      meter_provider.release());
  metrics_api::Provider::SetMeterProvider(shared_meter_provider);

  auto meter = shared_meter_provider->GetMeter("hello-grpc-cpp", "1.0.0");
  g_rpc_calls_counter = meter->CreateUInt64Counter(
      "rpc_calls_total", "Total number of gRPC RPC calls", "1");

  // B4: W3C TraceContext propagator
  context::propagation::GlobalTextMapPropagator::SetGlobalPropagator(
      nostd::shared_ptr<context::propagation::TextMapPropagator>(
          new trace_api::propagation::HttpTraceContext()));

  std::cerr << "[otel] hello-grpc-cpp OpenTelemetry SDK enabled for "
            << service_name << std::endl;
}

nostd::shared_ptr<trace_api::Tracer> GetTracer() {
  return trace_api::Provider::GetTracerProvider()->GetTracer("hello-grpc-cpp",
                                                             "1.0.0");
}

}  // namespace

bool IsEnabled() {
  const char* v = std::getenv("GRPC_HELLO_OTEL");
  return v != nullptr && std::string(v) == "Y";
}

void InitOtel(const std::string& service_name) {
  if (!IsEnabled()) return;
  EnsureInitialized(service_name);
}

void RecordRpcCall(const std::string& method_name,
                   const std::string& service_name) {
  if (!IsEnabled()) return;
  EnsureInitialized("hello-grpc-cpp");

  std::lock_guard<std::mutex> lock(g_otel_mutex);
  if (g_rpc_calls_counter) {
    g_rpc_calls_counter->Add(1, {{"rpc.system", "grpc"},
                                 {"rpc.service", service_name},
                                 {"rpc.method", method_name}});
  }
}

void EmitRpcSpan(const std::string& method_name,
                 const std::string& service_name,
                 const grpc::ServerContext* server_context) {
  if (!IsEnabled()) return;
  EnsureInitialized("hello-grpc-cpp");

  trace_api::StartSpanOptions options;
  options.kind = trace_api::SpanKind::kServer;
  if (server_context != nullptr) {
    GrpcServerMetadataCarrier carrier(server_context);
    auto propagator =
        context::propagation::GlobalTextMapPropagator::GetGlobalPropagator();
    auto extracted =
        propagator->Extract(carrier, context::RuntimeContext::GetCurrent());
    options.parent = trace_api::GetSpan(extracted)->GetContext();
  }

  auto span = GetTracer()->StartSpan(
      service_name + "/" + method_name,
      {{"rpc.system", "grpc"},
       {"rpc.service", service_name},
       {"rpc.method", method_name}},
      options);
  span->End();
}

void InjectContext(grpc::ClientContext& client_context) {
  if (!IsEnabled()) return;
  EnsureInitialized("hello-grpc-cpp");

  GrpcClientMetadataCarrier carrier(client_context);
  auto propagator =
      context::propagation::GlobalTextMapPropagator::GetGlobalPropagator();
  propagator->Inject(carrier, context::RuntimeContext::GetCurrent());
}

void InjectContextToMap(std::map<std::string, std::string>& carrier_map) {
  if (!IsEnabled()) return;
  EnsureInitialized("hello-grpc-cpp");

  MapTextMapCarrier carrier(carrier_map);
  auto propagator =
      context::propagation::GlobalTextMapPropagator::GetGlobalPropagator();
  propagator->Inject(carrier, context::RuntimeContext::GetCurrent());
}

struct ServerSpanScope::Impl {
  nostd::shared_ptr<trace_api::Span> span;
  std::unique_ptr<trace_api::Scope> scope;
};

ServerSpanScope::ServerSpanScope(const std::string& method_name,
                                 const grpc::ServerContext* server_context,
                                 const std::string& service_name) {
  if (!IsEnabled()) return;
  EnsureInitialized("hello-grpc-cpp-server");
  RecordRpcCall(method_name, service_name);

  trace_api::StartSpanOptions options;
  options.kind = trace_api::SpanKind::kServer;
  if (server_context != nullptr) {
    GrpcServerMetadataCarrier carrier(server_context);
    auto propagator =
        context::propagation::GlobalTextMapPropagator::GetGlobalPropagator();
    auto extracted =
        propagator->Extract(carrier, context::RuntimeContext::GetCurrent());
    options.parent = trace_api::GetSpan(extracted)->GetContext();
  }

  auto span = GetTracer()->StartSpan(
      service_name + "/" + method_name,
      {{"rpc.system", "grpc"},
       {"rpc.service", service_name},
       {"rpc.method", method_name}},
      options);
  auto scope = std::make_unique<trace_api::Scope>(span);
  impl_ = std::make_unique<Impl>(Impl{std::move(span), std::move(scope)});
}

ServerSpanScope::~ServerSpanScope() {
  if (impl_ && impl_->span) {
    impl_->span->End();
  }
}

struct ClientSpanScope::Impl {
  nostd::shared_ptr<trace_api::Span> span;
  std::unique_ptr<trace_api::Scope> scope;
};

ClientSpanScope::ClientSpanScope(const std::string& method_name,
                                 grpc::ClientContext& client_context,
                                 const std::string& service_name) {
  if (!IsEnabled()) return;
  EnsureInitialized("hello-grpc-cpp-client");

  trace_api::StartSpanOptions options;
  options.kind = trace_api::SpanKind::kClient;
  auto span = GetTracer()->StartSpan(
      service_name + "/" + method_name,
      {{"rpc.system", "grpc"},
       {"rpc.service", service_name},
       {"rpc.method", method_name}},
      options);
  auto scope = std::make_unique<trace_api::Scope>(span);
  InjectContext(client_context);
  impl_ = std::make_unique<Impl>(Impl{std::move(span), std::move(scope)});
}

ClientSpanScope::~ClientSpanScope() {
  if (impl_ && impl_->span) {
    impl_->span->End();
  }
}

}  // namespace otel
