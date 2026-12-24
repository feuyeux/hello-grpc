<?php declare(strict_types=1);

namespace Tests;

use Common\Utils\Otel;
use Grpc\Reflection\V1alpha\ReflectionServiceImpl;
use Grpc\Reflection\V1alpha\ServerReflectionRequest;
use OpenTelemetry\API\Metrics\CounterInterface;
use OpenTelemetry\SDK\Metrics\MeterProviderInterface;
use PHPUnit\Framework\TestCase;

error_reporting(E_ALL & ~E_DEPRECATED);

require_once __DIR__ . '/../vendor/autoload.php';
require_once __DIR__ . '/../common/utils/Otel.php';
require_once __DIR__ . '/../common/utils/ReflectionServiceImpl.php';

final class OtelAndReflectionTest extends TestCase
{
    protected function tearDown(): void
    {
        putenv('GRPC_HELLO_OTEL');
        Otel::reset();
    }

    public function testOtelMetricsDisabledByDefault(): void
    {
        putenv('GRPC_HELLO_OTEL');
        Otel::reset();

        $this->assertFalse(Otel::enabled());
        $this->assertNull(Otel::meterProvider());
        $this->assertNull(Otel::rpcCallsCounter());
        Otel::recordRpcCall('Talk');
        $this->assertNull(Otel::meterProvider());
    }

    public function testOtelMetricsCreatesAndIncrementsRpcCallsTotalCounter(): void
    {
        putenv('GRPC_HELLO_OTEL=Y');
        Otel::reset();

        $this->assertTrue(Otel::enabled());
        Otel::initOtel('hello-grpc-php-test');

        $this->assertInstanceOf(MeterProviderInterface::class, Otel::meterProvider());
        $this->assertInstanceOf(CounterInterface::class, Otel::rpcCallsCounter());

        // Should record without throwing
        Otel::recordRpcCall('Talk');
        Otel::recordRpcCall('TalkOneAnswerMore');
        $this->assertTrue(true);
    }

    public function testReflectionListsServicesAndServesLandingDescriptor(): void
    {
        $service = new ReflectionServiceImpl();
        $descriptors = $service->getMethodDescriptors();

        $this->assertArrayHasKey(
            '/grpc.reflection.v1alpha.ServerReflection/ServerReflectionInfo',
            $descriptors
        );
        $this->assertArrayHasKey(
            '/grpc.reflection.v1.ServerReflection/ServerReflectionInfo',
            $descriptors
        );

        // Field 7 (list_services) empty string: tag (7<<3)|2 = 0x3a, len 0x00
        $listReq = new ServerReflectionRequest();
        $listReq->mergeFromString("\x3a\x00");
        $listResp = $service->handleRequest($listReq)->serializeToString();
        $this->assertStringContainsString('hello.LandingService', $listResp);
        $this->assertStringContainsString('grpc.health.v1.Health', $listResp);
        $this->assertStringContainsString('grpc.reflection.v1alpha.ServerReflection', $listResp);

        // Field 3 (file_by_filename) = "landing.proto"
        $fileName = 'landing.proto';
        $fileReq = new ServerReflectionRequest();
        $fileReq->mergeFromString("\x1a" . chr(strlen($fileName)) . $fileName);
        $fileResp = $service->handleRequest($fileReq)->serializeToString();
        $this->assertStringContainsString('landing.proto', $fileResp);
        $this->assertStringContainsString('LandingService', $fileResp);

        // Field 4 (file_containing_symbol) = "hello.LandingService"
        $symbol = 'hello.LandingService';
        $symReq = new ServerReflectionRequest();
        $symReq->mergeFromString("\x22" . chr(strlen($symbol)) . $symbol);
        $symResp = $service->handleRequest($symReq)->serializeToString();
        $this->assertStringContainsString('landing.proto', $symResp);

        // Unknown symbol returns error response
        $unknown = 'unknown.Service';
        $errReq = new ServerReflectionRequest();
        $errReq->mergeFromString("\x22" . chr(strlen($unknown)) . $unknown);
        $errResp = $service->handleRequest($errReq)->serializeToString();
        $this->assertStringContainsString('not available', $errResp);
    }
}
