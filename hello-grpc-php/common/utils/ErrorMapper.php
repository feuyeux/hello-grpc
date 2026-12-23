<?php

declare(strict_types=1);

namespace Common\Utils;

use Grpc\Status;
use InvalidArgumentException;
use Throwable;

/**
 * Maps gRPC status codes and PHP exceptions to consistent messages and retryability.
 */
final class ErrorMapper
{
    public const STATUS_OK = 0;
    public const STATUS_CANCELLED = 1;
    public const STATUS_UNKNOWN = 2;
    public const STATUS_INVALID_ARGUMENT = 3;
    public const STATUS_DEADLINE_EXCEEDED = 4;
    public const STATUS_NOT_FOUND = 5;
    public const STATUS_ALREADY_EXISTS = 6;
    public const STATUS_PERMISSION_DENIED = 7;
    public const STATUS_RESOURCE_EXHAUSTED = 8;
    public const STATUS_FAILED_PRECONDITION = 9;
    public const STATUS_ABORTED = 10;
    public const STATUS_OUT_OF_RANGE = 11;
    public const STATUS_UNIMPLEMENTED = 12;
    public const STATUS_INTERNAL = 13;
    public const STATUS_UNAVAILABLE = 14;
    public const STATUS_DATA_LOSS = 15;
    public const STATUS_UNAUTHENTICATED = 16;

    private const STATUS_DESCRIPTIONS = [
        self::STATUS_OK => 'Success',
        self::STATUS_CANCELLED => 'Operation cancelled',
        self::STATUS_UNKNOWN => 'Unknown error',
        self::STATUS_INVALID_ARGUMENT => 'Invalid request parameters',
        self::STATUS_DEADLINE_EXCEEDED => 'Request timeout',
        self::STATUS_NOT_FOUND => 'Resource not found',
        self::STATUS_ALREADY_EXISTS => 'Resource already exists',
        self::STATUS_PERMISSION_DENIED => 'Permission denied',
        self::STATUS_RESOURCE_EXHAUSTED => 'Resource exhausted',
        self::STATUS_FAILED_PRECONDITION => 'Precondition failed',
        self::STATUS_ABORTED => 'Operation aborted',
        self::STATUS_OUT_OF_RANGE => 'Value out of range',
        self::STATUS_UNIMPLEMENTED => 'Operation not implemented',
        self::STATUS_INTERNAL => 'Internal server error',
        self::STATUS_UNAVAILABLE => 'Service unavailable',
        self::STATUS_DATA_LOSS => 'Data loss',
        self::STATUS_UNAUTHENTICATED => 'Authentication required',
    ];

    private const RETRYABLE_CODES = [
        self::STATUS_UNAVAILABLE,
        self::STATUS_DEADLINE_EXCEEDED,
        self::STATUS_RESOURCE_EXHAUSTED,
        self::STATUS_ABORTED,
    ];

    public static function mapStatusCode(int $code, string $details = ''): string
    {
        $description = self::STATUS_DESCRIPTIONS[$code] ?? "Unknown error code ({$code})";
        return $details !== '' ? "{$description}: {$details}" : $description;
    }

    public static function isRetryable(int $code): bool
    {
        return in_array($code, self::RETRYABLE_CODES, true);
    }

    public static function toGrpcStatus(int $code, string $details = ''): array
    {
        return Status::status($code, $details);
    }

    public static function fromException(Throwable $e): array
    {
        $code = $e instanceof InvalidArgumentException
            ? self::STATUS_INVALID_ARGUMENT
            : self::STATUS_INTERNAL;
        return Status::status($code, $e->getMessage());
    }
}
