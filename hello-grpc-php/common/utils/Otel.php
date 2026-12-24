<?php

declare(strict_types=1);

namespace Common\Utils;

use Exception;
use OpenTelemetry\SDK\Common\Attribute\Attributes;
use OpenTelemetry\API\Metrics\CounterInterface;
use OpenTelemetry\API\Metrics\MeterInterface;
use OpenTelemetry\API\Metrics\Noop\NoopMeter;
use OpenTelemetry\API\Trace\TracerInterface;
use OpenTelemetry\Contrib\Otlp\MetricExporter;
use OpenTelemetry\Contrib\Otlp\OtlpHttpTransportFactory;
use OpenTelemetry\Contrib\Otlp\SpanExporter;
use OpenTelemetry\SDK\Metrics\MeterProvider;
use OpenTelemetry\SDK\Metrics\MeterProviderBuilder;
use OpenTelemetry\SDK\Metrics\MeterProviderInterface;
use OpenTelemetry\SDK\Metrics\MetricExporter\ConsoleMetricExporterFactory;
use OpenTelemetry\SDK\Metrics\MetricReader\ExportingReader;
use OpenTelemetry\SDK\Resource\ResourceInfo;
use OpenTelemetry\SDK\Resource\ResourceInfoFactory;
use OpenTelemetry\SDK\Trace\SpanExporter\ConsoleSpanExporterFactory;
use OpenTelemetry\SDK\Trace\SpanProcessor\SimpleSpanProcessor;
use OpenTelemetry\SDK\Trace\TracerProvider;
use Throwable;

/**
 * hello-grpc-php OpenTelemetry wiring.
 *
 * Mirrors the env-gate pattern used by the prior OTel PRs in this
 * repository: read GRPC_HELLO_OTEL, install an OpenTelemetry SDK +
 * tracer provider when it is "Y", otherwise stay a no-op.
 *
 * PHP gRPC extension note
 * -----------------------
 * The grpc PHP extension does not expose interceptor callbacks at the
 * ServerBuilder / Channel construction level. Therefore per-gRPC-call
 * spans are emitted by wrapping each service handler in user code
 * with `Otel::wrapper($name, $callback, $attrs)`. This is the same
 * approach documented in our initial OTel PR (#493).
 */
final class Otel
{
    public const ENV_ENABLED = 'GRPC_HELLO_OTEL';

    /** Cached service name passed to initOtel(). */
    private static string $serviceName = 'hello-grpc-php';

    /** Cached tracer provider to avoid double-init. */
    private static ?TracerProvider $tracerProvider = null;

    /** Cached tracer. */
    private static ?TracerInterface $tracer = null;

    /** Cached meter provider to avoid double-init. */
    private static ?MeterProviderInterface $meterProvider = null;

    /** Cached meter. */
    private static ?MeterInterface $meter = null;

    /** OTel-gated rpc_calls_total counter instrument. */
    private static ?CounterInterface $rpcCallsCounter = null;

    public static function enabled(): bool
    {
        return getenv(self::ENV_ENABLED) === 'Y';
    }

    /**
     * Initialize the PHP OpenTelemetry tracer and meter providers.
     *
     * The PHP gRPC extension has no server interceptor hook, so handler
     * methods create spans through wrapper(). This method exists so the
     * server/client startup path can eagerly validate and cache the SDK.
     */
    public static function initOtel(string $serviceName): ?TracerProvider
    {
        self::$serviceName = $serviceName;
        if (!self::enabled()) {
            return null;
        }

        self::tracer($serviceName);
        self::meter($serviceName);
        return self::$tracerProvider;
    }

    /**
     * Build (or return cached) SDK MeterProvider and meter, plus the
     * `rpc_calls_total` counter instrument.
     */
    public static function meter(?string $serviceName = null): MeterInterface
    {
        if (self::$meter !== null) {
            return self::$meter;
        }

        if (!self::enabled()) {
            return new NoopMeter();
        }

        $name = $serviceName ?? self::$serviceName;
        $endpoint = $_ENV['OTEL_EXPORTER_OTLP_ENDPOINT']
            ?? $_SERVER['OTEL_EXPORTER_OTLP_ENDPOINT']
            ?? (getenv('OTEL_EXPORTER_OTLP_ENDPOINT') ?: null);

        $exporter = null;
        if ($endpoint !== null && $endpoint !== '') {
            try {
                $transport = (new OtlpHttpTransportFactory())->create(
                    rtrim($endpoint, '/') . '/v1/metrics',
                    'application/x-protobuf'
                );
                $exporter = new MetricExporter($transport);
            } catch (Throwable) {
                $exporter = null;
            }
        }
        if ($exporter === null) {
            $exporter = (new ConsoleMetricExporterFactory())->create();
        }
        $reader = new ExportingReader($exporter);

        $resource = ResourceInfoFactory::defaultResource()->merge(
            ResourceInfo::create(Attributes::create([
                'service.name' => $name,
            ]))
        );

        self::$meterProvider = (new MeterProviderBuilder())
            ->setResource($resource)
            ->addReader($reader)
            ->build();

        self::$meter = self::$meterProvider->getMeter($name);
        self::$rpcCallsCounter = self::$meter->createCounter(
            'rpc_calls_total',
            '1',
            'Total number of gRPC RPC calls'
        );
        return self::$meter;
    }

    /**
     * Return the active MeterProvider if initialized.
     */
    public static function meterProvider(): ?MeterProviderInterface
    {
        return self::$meterProvider;
    }

    /**
     * Return the OTel `rpc_calls_total` counter instrument when enabled.
     */
    public static function rpcCallsCounter(): ?CounterInterface
    {
        if (!self::enabled()) {
            return null;
        }
        if (self::$rpcCallsCounter === null) {
            self::meter();
        }
        return self::$rpcCallsCounter;
    }

    /**
     * Increment the OTel-gated rpc_calls_total counter instrument.
     */
    public static function recordRpcCall(string $method): void
    {
        $counter = self::rpcCallsCounter();
        if ($counter === null) {
            return;
        }

        $counter->add(1, [
            'rpc.system' => 'grpc',
            'rpc.service' => 'LandingService',
            'rpc.method' => $method,
        ]);
    }

    /**
     * Reset cached SDK providers/instruments (for unit tests).
     */
    public static function reset(): void
    {
        self::$tracerProvider = null;
        self::$tracer = null;
        self::$meterProvider = null;
        self::$meter = null;
        self::$rpcCallsCounter = null;
    }

    /**
     * Build (or return cached) Sdk TracerProvider and tracer.
     */
    public static function tracer(?string $serviceName = null): TracerInterface
    {
        if (self::$tracer !== null) {
            return self::$tracer;
        }

        if (!self::enabled()) {
            // Should not be called when disabled; wrapper() gates before
            // calling tracer(). Returning the SDK no-op tracer is safe.
            return \OpenTelemetry\API\Trace\NoopTracer::getInstance();
        }

        $name = $serviceName ?? self::$serviceName;
        $endpoint = $_ENV['OTEL_EXPORTER_OTLP_ENDPOINT']
            ?? $_SERVER['OTEL_EXPORTER_OTLP_ENDPOINT']
            ?? (getenv('OTEL_EXPORTER_OTLP_ENDPOINT') ?: null);

        $exporter = null;
        if ($endpoint !== null && $endpoint !== '') {
            try {
                $transport = (new OtlpHttpTransportFactory())->create(
                    rtrim($endpoint, '/') . '/v1/traces',
                    'application/x-protobuf'
                );
                $exporter = new SpanExporter($transport);
            } catch (Throwable) {
                $exporter = null;
            }
        }
        if ($exporter === null) {
            $exporter = (new ConsoleSpanExporterFactory())->create();
        }

        $resource = ResourceInfoFactory::defaultResource()->merge(
            ResourceInfo::create(Attributes::create([
                'service.name' => $name,
            ]))
        );

        self::$tracerProvider = TracerProvider::builder()
            ->addSpanProcessor(new SimpleSpanProcessor($exporter))
            ->setResource($resource)
            ->build();

        self::$tracer = self::$tracerProvider->getTracer($name);
        return self::$tracer;
    }

    /**
     * Execute `$callback` inside an OTel span. When GRPC_HELLO_OTEL is
     * unset this degrades to a plain callback invocation with near-zero
     * overhead.
     *
     * @param string   $name     span name, typically the gRPC method
     * @param callable $callback body to wrap
     * @param array    $attrs    key/value pairs added as span attributes
     *
     * @return mixed the value returned by $callback
     * @throws Throwable any exception thrown by $callback is re-thrown
     *                   after being recorded on the span
     */
    public static function wrapper(string $name, callable $callback, array $attrs = [])
    {
        if (!self::enabled()) {
            return $callback();
        }

        self::recordRpcCall($name);
        $tracer = self::tracer();
        $builder = $tracer->spanBuilder($name);
        foreach ($attrs as $key => $value) {
            $builder = $builder->setAttribute((string) $key, $value);
        }
        $span = $builder->startSpan();

        try {
            $result = $callback();
            return $result;
        } catch (Throwable $e) {
            $span->recordException($e);
            throw $e;
        } finally {
            $span->end();
        }
    }
}
