<?php
/**
 * C4 — gRPC Server Reflection (grpc.reflection.v1alpha.ServerReflection & v1)
 *
 * The PHP grpc/grpc C-extension does not ship a built-in reflection service,
 * so this implementation handles the reflection wire format directly and
 * serves the embedded FileDescriptorProto for landing.proto.
 */

declare(strict_types=1);

namespace Grpc\Reflection\V1alpha;

use Grpc\MethodDescriptor;
use Grpc\ServerCallReader;
use Grpc\ServerCallWriter;
use Grpc\ServerContext;

/**
 * Minimal inline protobuf wire decoder for ServerReflectionRequest.
 *
 * Relevant fields in grpc.reflection.v1alpha.ServerReflectionRequest:
 *   field 1 (string): host
 *   field 3 (string): file_by_filename
 *   field 4 (string): file_containing_symbol
 *   field 7 (string): list_services
 */
class ServerReflectionRequest
{
    private string $rawBytes = '';
    private ?string $fileByFilename = null;
    private ?string $fileContainingSymbol = null;
    private ?string $listServices = null;

    public function mergeFromString(string $data): void
    {
        $this->rawBytes = $data;
        $this->fileByFilename = null;
        $this->fileContainingSymbol = null;
        $this->listServices = null;

        $pos = 0;
        $len = strlen($data);
        while ($pos < $len) {
            [$tag, $pos] = self::readVarint($data, $pos);
            $fieldNumber = $tag >> 3;
            $wireType = $tag & 0x07;

            if ($wireType === 2) {
                [$strLen, $pos] = self::readVarint($data, $pos);
                $value = substr($data, $pos, $strLen);
                $pos += $strLen;

                if ($fieldNumber === 3) {
                    $this->fileByFilename = $value;
                } elseif ($fieldNumber === 4) {
                    $this->fileContainingSymbol = $value;
                } elseif ($fieldNumber === 7) {
                    $this->listServices = $value;
                }
            } else {
                $pos = self::skipField($data, $pos, $wireType);
            }
        }
    }

    public function getRawBytes(): string
    {
        return $this->rawBytes;
    }

    public function getFileByFilename(): ?string
    {
        return $this->fileByFilename;
    }

    public function getFileContainingSymbol(): ?string
    {
        return $this->fileContainingSymbol;
    }

    public function getListServices(): ?string
    {
        return $this->listServices;
    }

    /**
     * @return array{0: int, 1: int}
     */
    private static function readVarint(string $data, int $pos): array
    {
        $value = 0;
        $shift = 0;
        $len = strlen($data);
        while ($pos < $len) {
            $byte = ord($data[$pos++]);
            $value |= ($byte & 0x7F) << $shift;
            if (($byte & 0x80) === 0) {
                return [$value, $pos];
            }
            $shift += 7;
        }
        throw new \InvalidArgumentException('Malformed reflection request varint');
    }

    private static function skipField(string $data, int $pos, int $wireType): int
    {
        if ($wireType === 0) {
            [, $next] = self::readVarint($data, $pos);
            return $next;
        }
        if ($wireType === 1) {
            return $pos + 8;
        }
        if ($wireType === 2) {
            [$length, $next] = self::readVarint($data, $pos);
            return $next + $length;
        }
        if ($wireType === 5) {
            return $pos + 4;
        }
        throw new \InvalidArgumentException("Unsupported reflection wire type: {$wireType}");
    }
}

/**
 * Minimal inline protobuf wire encoder for ServerReflectionResponse.
 */
class ServerReflectionResponse
{
    public function __construct(private readonly string $serialized)
    {
    }

    public function serializeToString(): string
    {
        return $this->serialized;
    }
}

/**
 * ReflectionServiceImpl — implements gRPC Server Reflection (v1alpha & v1).
 *
 * Registered via $server->handle(new ReflectionServiceImpl()) in hello_server.php.
 */
class ReflectionServiceImpl
{
    private const LANDING_FILE_DESCRIPTOR_B64 =
        'Cg1sYW5kaW5nLnByb3RvEgVoZWxsbyI1CgtUYWxrUmVxdWVzdBISCgRkYXRhGAEgASgJUgRkYXRhEhIKBG1ldGEYAiABKAlSBG1ldGEiUwoMVGFsa1Jlc3BvbnNlEhYKBnN0YXR1cxgBIAEoBVIGc3RhdHVzEisKB3Jlc3VsdHMYAiADKAsyES5oZWxsby5UYWxrUmVzdWx0UgdyZXN1bHRzIqUBCgpUYWxrUmVzdWx0Eg4KAmlkGAEgASgDUgJpZBIlCgR0eXBlGAIgASgOMhEuaGVsbG8uUmVzdWx0VHlwZVIEdHlwZRIpCgJrdhgDIAMoCzIZLmhlbGxvLlRhbGtSZXN1bHQuS3ZFbnRyeVICa3YaNQoHS3ZFbnRyeRIQCgNrZXkYASABKAlSA2tleRIUCgV2YWx1ZRgCIAEoCVIFdmFsdWU6AjgBKh4KClJlc3VsdFR5cGUSBgoCT0sQABIICgRGQUlMEAEyiwIKDkxhbmRpbmdTZXJ2aWNlEjEKBFRhbGsSEi5oZWxsby5UYWxrUmVxdWVzdBoTLmhlbGxvLlRhbGtSZXNwb25zZSIAEkAKEVRhbGtPbmVBbnN3ZXJNb3JlEhIuaGVsbG8uVGFsa1JlcXVlc3QaEy5oZWxsby5UYWxrUmVzcG9uc2UiADABEkAKEVRhbGtNb3JlQW5zd2VyT25lEhIuaGVsbG8uVGFsa1JlcXVlc3QaEy5oZWxsby5UYWxrUmVzcG9uc2UiACgBEkIKEVRhbGtCaWRpcmVjdGlvbmFsEhIuaGVsbG8uVGFsa1JlcXVlc3QaEy5oZWxsby5UYWxrUmVzcG9uc2UiACgBMAFCLgoWb3JnLmZldXlldXguZ3JwYy5wcm90b0IHTGFuZGluZ1ABWgljb21tb24vcGJiBnByb3RvMw==';

    private const SERVICE_NAMES = [
        'hello.LandingService',
        'grpc.health.v1.Health',
        'grpc.reflection.v1alpha.ServerReflection',
        'grpc.reflection.v1.ServerReflection',
    ];

    /**
     * Return method descriptors for \Grpc\RpcServer::handle().
     *
     * @return array<string, MethodDescriptor>
     */
    public function getMethodDescriptors(): array
    {
        return [
            '/grpc.reflection.v1alpha.ServerReflection/ServerReflectionInfo' => new MethodDescriptor(
                $this,
                'ServerReflectionInfo',
                ServerReflectionRequest::class,
                MethodDescriptor::BIDI_STREAMING_CALL
            ),
            '/grpc.reflection.v1.ServerReflection/ServerReflectionInfo' => new MethodDescriptor(
                $this,
                'ServerReflectionInfo',
                ServerReflectionRequest::class,
                MethodDescriptor::BIDI_STREAMING_CALL
            ),
        ];
    }

    /**
     * Bidirectional streaming ServerReflectionInfo handler.
     */
    public function ServerReflectionInfo(
        ServerCallReader $reader,
        ServerCallWriter $writer,
        ServerContext $context
    ): void {
        while (($request = $reader->read()) !== null) {
            if ($request instanceof ServerReflectionRequest) {
                $writer->write($this->handleRequest($request));
            }
        }
        $writer->finish();
    }

    /**
     * Process a single ServerReflectionRequest and return its encoded response.
     */
    public function handleRequest(ServerReflectionRequest $request): ServerReflectionResponse
    {
        $raw = $request->getRawBytes();

        if ($request->getListServices() !== null) {
            return new ServerReflectionResponse(
                self::buildResponse($raw, 6, self::encodeListServices(self::SERVICE_NAMES))
            );
        }

        if (self::matchesLandingFile($request->getFileByFilename())) {
            return new ServerReflectionResponse(self::fileDescriptorResponse($raw));
        }

        if (self::matchesLandingSymbol($request->getFileContainingSymbol())) {
            return new ServerReflectionResponse(self::fileDescriptorResponse($raw));
        }

        return new ServerReflectionResponse(
            self::buildResponse(
                $raw,
                7,
                self::encodeErrorResponse(5, 'Symbol or file is not available from this PHP server')
            )
        );
    }

    private static function matchesLandingFile(?string $fileName): bool
    {
        return $fileName === 'landing.proto' || $fileName === 'proto/landing.proto';
    }

    private static function matchesLandingSymbol(?string $symbol): bool
    {
        if ($symbol === null || $symbol === '') {
            return false;
        }
        return $symbol === 'hello'
            || $symbol === 'hello.LandingService'
            || str_starts_with($symbol, 'hello.LandingService.')
            || $symbol === 'hello.TalkRequest'
            || $symbol === 'hello.TalkResponse'
            || $symbol === 'hello.TalkResult'
            || $symbol === 'hello.ResultType';
    }

    private static function fileDescriptorResponse(string $originalRequest): string
    {
        $descriptor = base64_decode(self::LANDING_FILE_DESCRIPTOR_B64, true);
        if ($descriptor === false) {
            $descriptor = '';
        }
        $payload = self::bytesField(1, $descriptor);
        return self::buildResponse($originalRequest, 4, $payload);
    }

    private static function buildResponse(string $originalRequest, int $fieldNumber, string $payload): string
    {
        return self::bytesField(1, '')
            . self::bytesField(2, $originalRequest)
            . self::bytesField($fieldNumber, $payload);
    }

    /**
     * @param list<string> $serviceNames
     */
    private static function encodeListServices(array $serviceNames): string
    {
        $out = '';
        foreach ($serviceNames as $serviceName) {
            $out .= self::bytesField(1, self::bytesField(1, $serviceName));
        }
        return $out;
    }

    private static function encodeErrorResponse(int $code, string $message): string
    {
        return self::varintField(1, $code) . self::bytesField(2, $message);
    }

    private static function encodeVarint(int $value): string
    {
        $out = '';
        while ($value > 0x7F) {
            $out .= chr(($value & 0x7F) | 0x80);
            $value >>= 7;
        }
        return $out . chr($value);
    }

    private static function tag(int $fieldNumber, int $wireType): string
    {
        return self::encodeVarint(($fieldNumber << 3) | $wireType);
    }

    private static function varintField(int $fieldNumber, int $value): string
    {
        return self::tag($fieldNumber, 0) . self::encodeVarint($value);
    }

    private static function bytesField(int $fieldNumber, string $value): string
    {
        return self::tag($fieldNumber, 2) . self::encodeVarint(strlen($value)) . $value;
    }
}
