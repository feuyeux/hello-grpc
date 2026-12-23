<?php declare(strict_types=1);
namespace Tests;

use Common\Utils\ErrorMapper;
use Grpc\ServerContext;
use Hello\ResultType;
use Hello\TalkRequest;
use Hello\TalkResponse;
use LandingService;
use Monolog\Handler\NullHandler;
use Monolog\Logger;
use PHPUnit\Framework\TestCase;

error_reporting(E_ALL & ~E_DEPRECATED);

require_once __DIR__ . '/../vendor/autoload.php';
if (!isset($GLOBALS['log'])) {
    $GLOBALS['log'] = new Logger('HelloTest', [new NullHandler()]);
}
require_once __DIR__ . '/../LandingService.php';
require_once __DIR__ . '/../common/utils/ErrorMapper.php';

final class HelloTest extends TestCase
{
    private function createStubContext(?array &$capturedStatus = null): ServerContext
    {
        return new class ($capturedStatus) extends ServerContext {
            private $statusRef;

            public function __construct(?array &$statusRef)
            {
                $this->statusRef = &$statusRef;
            }

            public function clientMetadata()
            {
                return [];
            }

            public function setStatus($status)
            {
                $this->statusRef = $status;
            }
        };
    }

    public function testTalkResponseShape(): void
    {
        $service = new LandingService();
        $request = new TalkRequest();
        $request->setData('0');
        $request->setMeta('PHP');

        $capturedStatus = null;
        $context = $this->createStubContext($capturedStatus);

        $beforeMs = (int)(microtime(true) * 1000);
        $response = $service->Talk($request, $context);
        $afterMs = (int)(microtime(true) * 1000);

        $this->assertNull($capturedStatus);
        $this->assertInstanceOf(TalkResponse::class, $response);
        $this->assertSame(200, $response->getStatus());

        $results = $response->getResults();
        $this->assertCount(1, $results);

        $result = $results[0];
        $this->assertGreaterThanOrEqual($beforeMs, $result->getId());
        $this->assertLessThanOrEqual($afterMs, $result->getId());
        $this->assertSame(ResultType::OK, $result->getType());

        $kv = $result->getKv();
        $this->assertNotEmpty($kv['id']);
        $this->assertSame('0', $kv['idx']);
        $this->assertSame('Hello,Thank you very much', $kv['data']);
        $this->assertSame('PHP', $kv['meta']);
    }

    public function testTalkRejectsInvalidDataWithInvalidArgument(): void
    {
        $service = new LandingService();

        foreach (['', 'abc', '-1', '6', '99'] as $invalid) {
            $request = new TalkRequest();
            $request->setData($invalid);
            $request->setMeta('PHP');

            $capturedStatus = null;
            $context = $this->createStubContext($capturedStatus);

            $response = $service->Talk($request, $context);
            $this->assertNull($response, "Expected null response for invalid data '{$invalid}'");
            $this->assertNotNull($capturedStatus, "Expected error status for invalid data '{$invalid}'");
            $this->assertSame(ErrorMapper::STATUS_INVALID_ARGUMENT, $capturedStatus['code']);
        }
    }

    public function testErrorMapper(): void
    {
        $this->assertSame(
            'Invalid request parameters: bad input',
            ErrorMapper::mapStatusCode(ErrorMapper::STATUS_INVALID_ARGUMENT, 'bad input')
        );
        $this->assertSame(
            'Service unavailable',
            ErrorMapper::mapStatusCode(ErrorMapper::STATUS_UNAVAILABLE)
        );

        $this->assertTrue(ErrorMapper::isRetryable(ErrorMapper::STATUS_UNAVAILABLE));
        $this->assertTrue(ErrorMapper::isRetryable(ErrorMapper::STATUS_DEADLINE_EXCEEDED));
        $this->assertFalse(ErrorMapper::isRetryable(ErrorMapper::STATUS_INVALID_ARGUMENT));
        $this->assertFalse(ErrorMapper::isRetryable(ErrorMapper::STATUS_INTERNAL));

        $invalidArgStatus = ErrorMapper::fromException(new \InvalidArgumentException('bad data'));
        $this->assertSame(ErrorMapper::STATUS_INVALID_ARGUMENT, $invalidArgStatus['code']);
        $this->assertSame('bad data', $invalidArgStatus['details']);

        $internalStatus = ErrorMapper::fromException(new \RuntimeException('boom'));
        $this->assertSame(ErrorMapper::STATUS_INTERNAL, $internalStatus['code']);
        $this->assertSame('boom', $internalStatus['details']);
    }
}
