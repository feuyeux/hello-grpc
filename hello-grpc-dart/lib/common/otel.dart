// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:io';

import 'package:grpc/grpc.dart' as grpc;
import 'package:opentelemetry/api.dart' as api;
import 'package:opentelemetry/sdk.dart' as sdk;

/// hello-grpc-dart OpenTelemetry wiring.
///
/// Mirrors the env-gate pattern in the prior OTel PRs across the
/// other languages. opt-in via `GRPC_HELLO_OTEL=Y`.

bool _enabled = false;
bool _initialized = false;
bool _metricsInitialized = false;

bool otelEnabled() {
  if (_enabled) {
    return true;
  }
  final v = Platform.environment['GRPC_HELLO_OTEL'];
  _enabled = v == 'Y';
  return _enabled;
}

/// One-time TracerProvider + tracer install for the calling
/// process. Idempotent. No-op when otel is not enabled.
Future<void> initOtel(String serviceName) async {
  if (!otelEnabled() || _initialized) {
    return;
  }
  _initialized = true;

  final provider = sdk.TracerProviderBase(
    processors: [sdk.SimpleSpanProcessor(sdk.ConsoleExporter())],
    resource: sdk.Resource([
      api.Attribute.fromString('service.name', serviceName),
      api.Attribute.fromString('service.version', '1.0.0'),
    ]),
  );
  api.registerGlobalTracerProvider(provider);

  // Print to stdout so the user can see wiring took effect.
  print('[otel] hello-grpc-dart tracing enabled for $serviceName');
}

// ---------------------------------------------------------------------------
// Metrics (B2)
// ---------------------------------------------------------------------------

/// Total RPC calls counter. `null` when OTel is disabled or [initMetrics] has
/// not yet been called.
int? _rpcCallsTotal;

/// Per-method RPC call counts keyed by gRPC method name.
final Map<String, int> _rpcCallsByMethod = <String, int>{};

/// Lightweight HTTP server exposing `/metrics` in Prometheus text format when
/// `GRPC_HELLO_OTEL=Y` is enabled.
HttpServer? _metricsServer;

/// The bound metrics HTTP server port, or `null` when not running.
int? get metricsServerPort => _metricsServer?.port;

/// Render the current `rpc_calls_total` counter in Prometheus exposition format.
String renderPrometheusMetrics() {
  final buf = StringBuffer()
    ..writeln('# HELP rpc_calls_total Total number of gRPC RPC calls')
    ..writeln('# TYPE rpc_calls_total counter');
  if (_rpcCallsByMethod.isEmpty) {
    buf.writeln('rpc_calls_total ${_rpcCallsTotal ?? 0}');
  } else {
    final methods = _rpcCallsByMethod.keys.toList()..sort();
    for (final method in methods) {
      buf.writeln(
        'rpc_calls_total{rpc_system="grpc",rpc_service="LandingService",'
        'rpc_method="$method"} ${_rpcCallsByMethod[method]}',
      );
    }
  }
  return buf.toString();
}

/// One-time metrics counter + HTTP `/metrics` endpoint setup. Idempotent.
/// No-op when OTel is disabled unless [forceEnable] is `true` (used by tests).
///
/// Call after [initOtel] during server start-up. Once initialised, handlers
/// increment `rpc_calls_total` through [recordRpcCall], and external scrapers
/// can read it from `GET /metrics` on [port] (or `GRPC_METRICS_PORT`).
Future<HttpServer?> initMetrics(
  String serviceName, {
  int? port,
  bool forceEnable = false,
}) async {
  if ((!forceEnable && !otelEnabled()) || _metricsInitialized) {
    return _metricsServer;
  }
  _metricsInitialized = true;
  _rpcCallsTotal = 0;
  _rpcCallsByMethod.clear();

  final envPort = int.tryParse(Platform.environment['GRPC_METRICS_PORT'] ?? '');
  final targetPort = envPort ?? port ?? 9997;

  try {
    final server = await HttpServer.bind(InternetAddress.anyIPv4, targetPort);
    _metricsServer = server;
    unawaited(
      server.forEach((HttpRequest request) async {
        if (request.uri.path == '/metrics') {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType(
              'text',
              'plain',
              charset: 'utf-8',
            )
            ..write(renderPrometheusMetrics());
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      }),
    );
    print(
      '[otel] hello-grpc-dart metrics endpoint listening on '
      ':${server.port}/metrics for $serviceName',
    );
  } on SocketException catch (e) {
    print(
      '[otel] hello-grpc-dart failed to bind metrics endpoint on port '
      '$targetPort: $e',
    );
  }
  return _metricsServer;
}

/// Stop the metrics HTTP server and reset metrics state.
Future<void> stopMetricsServer() async {
  final server = _metricsServer;
  _metricsServer = null;
  _metricsInitialized = false;
  _rpcCallsTotal = null;
  _rpcCallsByMethod.clear();
  if (server != null) {
    await server.close(force: true);
  }
}

/// Increment the OTel-gated `rpc_calls_total` counter.
void recordRpcCall(String methodName) {
  if (_rpcCallsTotal == null) {
    return;
  }
  _rpcCallsTotal = _rpcCallsTotal! + 1;
  _rpcCallsByMethod[methodName] = (_rpcCallsByMethod[methodName] ?? 0) + 1;
}

/// Returns the global [api.Tracer], or `null` if OTel is disabled.
api.Tracer? get _tracer {
  if (!otelEnabled()) {
    return null;
  }
  return api.globalTracerProvider.getTracer('hello-grpc-dart');
}

api.Span? _startSpan(
  String name,
  api.SpanKind kind, {
  api.Context? context,
}) {
  final tracer = _tracer;
  if (tracer == null) {
    return null;
  }
  return tracer.startSpan(
    name,
    kind: kind,
    context: context ?? api.Context.current,
    attributes: [
      api.Attribute.fromString('rpc.system', 'grpc'),
      api.Attribute.fromString('rpc.method', name),
    ],
  );
}

String _formatTraceparent(api.SpanContext sc) {
  final flags = sc.traceFlags.toRadixString(16).padLeft(2, '0');
  return '00-${sc.traceId}-${sc.spanId}-$flags';
}

api.SpanContext? _parseTraceparent(String header) {
  final parts = header.trim().split('-');
  if (parts.length < 4 || parts[0].length != 2) {
    return null;
  }
  final traceIdHex = parts[1];
  final spanIdHex = parts[2];
  final flagsHex = parts[3];
  if (traceIdHex.length != 32 || spanIdHex.length != 16 || flagsHex.length != 2) {
    return null;
  }
  try {
    final traceId = api.TraceId.fromString(traceIdHex);
    final spanId = api.SpanId.fromString(spanIdHex);
    final traceFlags = int.parse(flagsHex, radix: 16);
    return api.SpanContext(
      traceId,
      spanId,
      traceFlags,
      api.TraceState.empty(),
    );
  } on FormatException {
    return null;
  }
}

/// Returns the client interceptor to attach to outgoing channels.
grpc.ClientInterceptor get clientInterceptor => const OtelClientInterceptor();

/// Returns the server interceptor to attach to grpc.Server.create(...).
grpc.ServerInterceptor get serverInterceptor => const OtelServerInterceptor();

// --- Client interceptor -----------------------------------------------------

/// gRPC client interceptor that creates an outbound [api.SpanKind.client] span
/// for each unary or streaming RPC, injects W3C `traceparent` metadata, and
/// ends the span when the response completes.
class OtelClientInterceptor implements grpc.ClientInterceptor {
  const OtelClientInterceptor();

  grpc.CallOptions _injectTraceparent(
    grpc.CallOptions options,
    api.Span span,
  ) {
    return options.mergedWith(
      grpc.CallOptions(
        metadata: {'traceparent': _formatTraceparent(span.spanContext)},
      ),
    );
  }

  @override
  grpc.ResponseFuture<R> interceptUnary<Q, R>(
    grpc.ClientMethod<Q, R> method,
    Q request,
    grpc.CallOptions options,
    grpc.ClientUnaryInvoker<Q, R> invoker,
  ) {
    final span = _startSpan(method.path, api.SpanKind.client);
    if (span == null) {
      return invoker(method, request, options);
    }

    final mergedOptions = _injectTraceparent(options, span);
    final response = invoker(method, request, mergedOptions)
      ..then(
        (_) {
          span.end();
        },
        onError: (Object error) {
          span
            ..setStatus(api.StatusCode.error, error.toString())
            ..end();
        },
      );
    return response;
  }

  @override
  grpc.ResponseStream<R> interceptStreaming<Q, R>(
    grpc.ClientMethod<Q, R> method,
    Stream<Q> requests,
    grpc.CallOptions options,
    grpc.ClientStreamingInvoker<Q, R> invoker,
  ) {
    final span = _startSpan(method.path, api.SpanKind.client);
    if (span == null) {
      return invoker(method, requests, options);
    }

    final mergedOptions = _injectTraceparent(options, span);
    final response = invoker(method, requests, mergedOptions);
    return _SpanFinishingResponseStream<R>(response, span);
  }
}

/// Wraps a [grpc.ResponseStream] so the associated OTel span is ended cleanly
/// on stream completion, error, or cancellation without double-listening.
class _SpanFinishingResponseStream<R> extends Stream<R>
    implements grpc.ResponseStream<R> {
  _SpanFinishingResponseStream(this._inner, this._span);

  final grpc.ResponseStream<R> _inner;
  final api.Span _span;
  bool _ended = false;

  void _endSpan({Object? error}) {
    if (_ended) {
      return;
    }
    _ended = true;
    if (error != null) {
      _span.setStatus(api.StatusCode.error, error.toString());
    }
    _span.end();
  }

  @override
  Future<Map<String, String>> get headers => _inner.headers;

  @override
  Future<Map<String, String>> get trailers => _inner.trailers;

  @override
  grpc.ResponseFuture<R> get single {
    return _inner.single
      ..then(
        (_) => _endSpan(),
        onError: (Object error) => _endSpan(error: error),
      );
  }

  @override
  Future<void> cancel() {
    _endSpan();
    return _inner.cancel();
  }

  @override
  StreamSubscription<R> listen(
    void Function(R event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return _inner.listen(
      onData,
      onError: (Object error, StackTrace stackTrace) {
        _endSpan(error: error);
        if (onError != null) {
          if (onError is void Function(Object, StackTrace)) {
            onError(error, stackTrace);
          } else if (onError is void Function(Object)) {
            onError(error);
          }
        }
      },
      onDone: () {
        _endSpan();
        onDone?.call();
      },
      cancelOnError: cancelOnError,
    );
  }
}

// --- Server interceptor -----------------------------------------------------

/// gRPC server interceptor that extracts W3C `traceparent` metadata and creates
/// an inbound [api.SpanKind.server] span for each RPC.
class OtelServerInterceptor implements grpc.ServerInterceptor {
  const OtelServerInterceptor();

  @override
  Stream<R> intercept<Q, R>(
    grpc.ServiceCall call,
    grpc.ServiceMethod<Q, R> method,
    Stream<Q> requests,
    grpc.ServerStreamingInvoker<Q, R> invoker,
  ) {
    if (!otelEnabled()) {
      return invoker(call, method, requests);
    }

    var parentContext = api.Context.current;
    final traceparent = call.clientMetadata?['traceparent'];
    if (traceparent != null && traceparent.isNotEmpty) {
      final parentSpanContext = _parseTraceparent(traceparent);
      if (parentSpanContext != null) {
        parentContext = api.contextWithSpanContext(
          parentContext,
          parentSpanContext,
        );
      }
    }

    final span = _startSpan(
      method.name,
      api.SpanKind.server,
      context: parentContext,
    );
    if (span == null) {
      return invoker(call, method, requests);
    }

    final context = api.contextWithSpan(parentContext, span);
    final response = api
        .zone(context)
        .run(() => invoker(call, method, requests));
    return _SpanFinishingTransformer<R>(span).bind(response);
  }
}

class _SpanFinishingTransformer<T> extends StreamTransformerBase<T, T> {
  _SpanFinishingTransformer(this.span);
  final api.Span span;

  @override
  Stream<T> bind(Stream<T> stream) {
    return Stream<T>.eventTransformed(
      stream,
      (sink) => _SpanFinishingSink(sink, span),
    );
  }
}

class _SpanFinishingSink<T> implements EventSink<T> {
  _SpanFinishingSink(this._sink, this._span);
  final EventSink<T> _sink;
  final api.Span _span;
  bool _ended = false;

  void _end({Object? error}) {
    if (_ended) {
      return;
    }
    _ended = true;
    if (error != null) {
      _span.setStatus(api.StatusCode.error, error.toString());
    }
    _span.end();
  }

  @override
  void add(T event) => _sink.add(event);

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    _end(error: error);
    _sink.addError(error, stackTrace);
  }

  @override
  void close() {
    _end();
    _sink.close();
  }
}
