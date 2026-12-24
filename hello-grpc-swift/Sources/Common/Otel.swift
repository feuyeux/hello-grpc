import Foundation
import GRPCCore
import OpenTelemetryApi
import OpenTelemetrySdk
import StdoutExporter

/// hello-grpc-swift OpenTelemetry wiring.
///
/// Mirrors the env-gate pattern used by the prior OTel PRs across
/// the other languages. opt-in via `GRPC_HELLO_OTEL=Y`.
public enum Otel {
    public static let envEnabled = "GRPC_HELLO_OTEL"

    /// Returns `true` iff `GRPC_HELLO_OTEL=Y`.
    public static var enabled: Bool {
        return ProcessInfo.processInfo.environment[envEnabled] == "Y"
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var _initialized = false
    nonisolated(unsafe) private static var _rpcCallsCounter: (any LongCounter)?

    /// One-time SDK setup (TracerProvider + MeterProvider). No-op when the env var is unset.
    public static func initOtel(_ serviceName: String) {
        guard enabled else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !_initialized else { return }
        _initialized = true

        let exporter = StdoutExporter()
        let processor = SimpleSpanProcessor(spanExporter: exporter)
        let resource = Resource().merging(
            other: Resource(attributes: [
                "service.name": AttributeValue.string(serviceName),
            ])
        )

        OpenTelemetry.registerTracerProvider(
            tracerProvider: TracerProviderBuilder()
                .add(spanProcessor: processor)
                .with(resource: resource)
                .build()
        )

        // B2: Register MeterProvider + rpc_calls_total counter behind GRPC_HELLO_OTEL=Y.
        let metricExporter = StdoutMetricExporter(isDebug: false)
        let metricReader = PeriodicMetricReaderBuilder(exporter: metricExporter)
            .setInterval(timeInterval: 5.0)
            .build()
        let meterProvider = MeterProviderSdk.builder()
            .registerMetricReader(reader: metricReader)
            .setResource(resource: resource)
            .build()
        OpenTelemetry.registerMeterProvider(meterProvider: meterProvider)

        let meter = meterProvider.get(name: "hello-grpc-swift")
        _rpcCallsCounter = meter.counterBuilder(name: "rpc_calls_total").build()
    }

    /// Increment the OTel-gated `rpc_calls_total` counter instrument.
    public static func recordRpcCall(_ method: String) {
        guard enabled else { return }
        lock.lock()
        defer { lock.unlock() }
        _rpcCallsCounter?.add(
            value: 1,
            attributes: [
                "rpc.system": AttributeValue.string("grpc"),
                "rpc.service": AttributeValue.string("LandingService"),
                "rpc.method": AttributeValue.string(method),
            ]
        )
    }

    /// Global tracer from the configured provider, or the no-op tracer.
    public static var tracer: Tracer {
        return OpenTelemetry.instance.tracerProvider.get(
            instrumentationName: "hello-grpc-swift"
        )
    }

    /// Starts a span with rpc.system/grpc attributes if OTel is enabled.
    public static func startSpan(
        _ name: String,
        kind: SpanKind = .internal
    ) -> Span? {
        guard enabled else { return nil }
        return tracer.spanBuilder(spanName: name)
            .setSpanKind(spanKind: kind)
            .setAttribute(key: "rpc.system", value: "grpc")
            .setAttribute(key: "rpc.method", value: name)
            .startSpan()
    }
}

// MARK: - Simple RPC metrics counters

/// Thread-safe counters for basic RPC observability.
///
/// Mirrors the ServerMetrics struct in the Rust implementation:
/// - `rpc_calls_total`  increments on every inbound RPC
/// - `rpc_errors_total` increments whenever an RPC returns an error
///
/// Usage:
/// ```swift
/// OtelMetrics.shared.recordCall()
/// OtelMetrics.shared.recordError()
/// OtelMetrics.shared.printSummary()
/// ```
public final class OtelMetrics: @unchecked Sendable {
    public static let shared = OtelMetrics()

    private let lock = NSLock()
    private var _calls: Int = 0
    private var _errors: Int = 0

    private init() {}

    /// Increment the total RPC call counter.
    public func recordCall() {
        lock.lock()
        defer { lock.unlock() }
        _calls += 1
    }

    /// Increment the total RPC error counter.
    public func recordError() {
        lock.lock()
        defer { lock.unlock() }
        _errors += 1
    }

    /// Current snapshot of the counters.
    public var snapshot: (calls: Int, errors: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (_calls, _errors)
    }

    /// Emit a one-line summary to standard output.
    public func printSummary() {
        let s = snapshot
        print("[OtelMetrics] rpc_calls_total=\(s.calls) rpc_errors_total=\(s.errors)")
    }
}

// MARK: - Server interceptor

/// gRPC Swift 2.x server interceptor that emits an inbound [SpanKind.server] span
/// around each RPC and records metrics.
public struct HelloServerInterceptor: ServerInterceptor, Sendable {
    public init() {}

    public func intercept<Input: Sendable, Output: Sendable>(
        request: StreamingServerRequest<Input>,
        context: ServerContext,
        next: @Sendable (
            _ request: StreamingServerRequest<Input>,
            _ context: ServerContext
        ) async throws -> StreamingServerResponse<Output>
    ) async throws -> StreamingServerResponse<Output> {
        OtelMetrics.shared.recordCall()
        Otel.recordRpcCall(context.descriptor.fullyQualifiedMethod)

        guard let span = Otel.startSpan(context.descriptor.fullyQualifiedMethod, kind: .server)
        else {
            do {
                return try await next(request, context)
            } catch {
                OtelMetrics.shared.recordError()
                throw error
            }
        }

        defer { span.end() }

        do {
            return try await next(request, context)
        } catch {
            OtelMetrics.shared.recordError()
            span.status = .error(description: String(describing: error))
            throw error
        }
    }
}

// MARK: - Client interceptor

/// gRPC Swift 2.x client interceptor that emits an outbound [SpanKind.client] span
/// around each RPC.
public struct HelloClientInterceptor: ClientInterceptor, Sendable {
    public init() {}

    public func intercept<Input: Sendable, Output: Sendable>(
        request: StreamingClientRequest<Input>,
        context: ClientContext,
        next: (
            _ request: StreamingClientRequest<Input>,
            _ context: ClientContext
        ) async throws -> StreamingClientResponse<Output>
    ) async throws -> StreamingClientResponse<Output> {
        guard let span = Otel.startSpan(context.descriptor.fullyQualifiedMethod, kind: .client)
        else {
            return try await next(request, context)
        }

        defer { span.end() }

        do {
            return try await next(request, context)
        } catch {
            span.status = .error(description: String(describing: error))
            throw error
        }
    }
}
