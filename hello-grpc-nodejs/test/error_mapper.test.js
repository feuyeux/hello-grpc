const assert = require('assert');
const grpc = require('@grpc/grpc-js');
const EventEmitter = require('events');
const errorMapper = require('../src/common/error_mapper');

describe('error_mapper', () => {
    it('returns OK for null/undefined error', () => {
        assert.strictEqual(errorMapper.mapToStatusCode(null), grpc.status.OK);
        assert.strictEqual(errorMapper.mapToStatusCode(undefined), grpc.status.OK);
    });

    it('preserves existing numeric gRPC status codes', () => {
        const err = { code: grpc.status.FAILED_PRECONDITION, message: 'precondition failed' };
        assert.strictEqual(errorMapper.mapToStatusCode(err), grpc.status.FAILED_PRECONDITION);
    });

    it('maps common JavaScript errors to expected gRPC status codes', () => {
        assert.strictEqual(errorMapper.mapToStatusCode(new Error('Request timed out')), grpc.status.DEADLINE_EXCEEDED);
        assert.strictEqual(errorMapper.mapToStatusCode(new Error('connect ECONNREFUSED')), grpc.status.UNAVAILABLE);
        assert.strictEqual(errorMapper.mapToStatusCode(new TypeError('bad type')), grpc.status.INVALID_ARGUMENT);
        assert.strictEqual(errorMapper.mapToStatusCode(new Error('unauthorized access')), grpc.status.UNAUTHENTICATED);
        assert.strictEqual(errorMapper.mapToStatusCode(new Error('permission denied')), grpc.status.PERMISSION_DENIED);
        assert.strictEqual(errorMapper.mapToStatusCode(new Error('resource not found')), grpc.status.NOT_FOUND);
        assert.strictEqual(errorMapper.mapToStatusCode(new Error('item already exists')), grpc.status.ALREADY_EXISTS);
        assert.strictEqual(errorMapper.mapToStatusCode(new Error('operation cancelled')), grpc.status.CANCELLED);
        assert.strictEqual(errorMapper.mapToStatusCode(new Error('unexpected failure')), grpc.status.INTERNAL);
    });

    it('builds gRPC error object with optional requestId prefix', () => {
        const grpcErr = errorMapper.toGrpcError(new Error('invalid input'), 'req-123');
        assert.strictEqual(grpcErr.code, grpc.status.INVALID_ARGUMENT);
        assert.strictEqual(grpcErr.details, '[request_id=req-123] invalid input');
        assert.ok(grpcErr.metadata instanceof grpc.Metadata);

        const noReqErr = errorMapper.toGrpcError(new Error('not found'));
        assert.strictEqual(noReqErr.code, grpc.status.NOT_FOUND);
        assert.strictEqual(noReqErr.details, 'not found');
    });

    it('returns human-readable error code name', () => {
        assert.strictEqual(errorMapper.getErrorCode(new Error('request timeout')), 'DEADLINE_EXCEEDED');
        assert.strictEqual(errorMapper.getErrorCode(null), '');
    });

    it('wraps callbacks and emits stream errors with mapped codes', () => {
        let capturedErr = null;
        const wrapped = errorMapper.wrapCallback((err) => { capturedErr = err; }, 'req-456');
        wrapped(new Error('not found'), null);
        assert.strictEqual(capturedErr.code, grpc.status.NOT_FOUND);
        assert.ok(capturedErr.details.includes('req-456'));

        const fakeCall = new EventEmitter();
        let emitted = null;
        fakeCall.on('error', (e) => { emitted = e; });
        errorMapper.handleStreamError(fakeCall, new Error('connect ECONNREFUSED'), 'req-789');
        assert.strictEqual(emitted.code, grpc.status.UNAVAILABLE);
        assert.ok(emitted.details.includes('req-789'));
    });
});
