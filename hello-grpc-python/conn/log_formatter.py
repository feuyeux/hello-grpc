# encoding: utf-8
"""
Unified log formatter for gRPC services.

Provides consistent logging format across all RPC methods with standard fields:
service, request_id, method, peer, secure, duration_ms, status
"""

import logging
import os
import time
import uuid

import grpc

SERVICE_NAME = "python"


def _is_secure_env():
    """Return True iff GRPC_HELLO_SECURE is currently set to 'Y'."""
    return os.getenv("GRPC_HELLO_SECURE") == "Y"


def _extract_error_status(context, exc):
    """Extract gRPC status name and message from an RpcError or aborted context."""
    status_name = None
    message = str(exc)

    if isinstance(exc, grpc.RpcError):
        code_fn = getattr(exc, "code", None)
        if callable(code_fn):
            code = code_fn()
            if code is not None:
                status_name = getattr(code, "name", str(code))
        details_fn = getattr(exc, "details", None)
        if not message and callable(details_fn):
            message = details_fn() or ""

    if status_name is None and context is not None:
        code_fn = getattr(context, "code", None)
        if callable(code_fn):
            ctx_code = code_fn()
            if ctx_code is not None and ctx_code != grpc.StatusCode.OK:
                status_name = getattr(ctx_code, "name", str(ctx_code))
        details_fn = getattr(context, "details", None)
        if not message and callable(details_fn):
            message = details_fn() or ""

    if status_name is None:
        status_name = "INTERNAL"
    return status_name, message

# Substrings that appear in auth_context()["security_level"] when the
# underlying transport has no encryption. grpc-python sets this entry on
# every connection (secure or not), so checking the value is the only way
# to tell an unauthenticated plaintext channel from a TLS-without-mTLS
# one. Inspecting "len(auth_context()) > 0" reports insecure channels as
# secure because the dict still contains the security_level marker.
_INSECURITY_MARKERS = (
    b"TSI_SECURITY_NONE",
    b"INTEGRITY_ONLY",
)

# Define tracing headers to extract
TRACING_HEADERS = [
    "x-request-id",
    "request-id",
    "x-b3-traceid",
    "x-b3-spanid",
    "x-b3-parentspanid",
    "x-b3-sampled",
    "x-b3-flags",
    "x-ot-span-context",
]


def extract_request_id(context, generate=True):
    """
    Extract request ID from context metadata.

    The client is encouraged to send ``x-request-id`` (or ``request-id``)
    so a single id can correlate the call across server log, client log,
    and any downstream tracing system. When the client omits the header,
    generate a UUID server-side so the log line still carries a unique
    tag and operators can grep for it. Pass ``generate=False`` to fall
    back to the literal string ``"unknown"``.

    Args:
        context (grpc.ServicerContext): The RPC context
        generate (bool): If True and no header is present, mint a UUID.

    Returns:
        str: The request ID, a freshly minted UUID, or ``"unknown"``.
    """
    metadata = context.invocation_metadata()

    # Try multiple request ID header variants
    for item in metadata:
        if item.key in ["x-request-id", "request-id"]:
            return item.value

    if generate:
        return f"gen-{uuid.uuid4()}"
    return "unknown"


def extract_peer(context):
    """
    Extract peer address from context.

    Args:
        context (grpc.ServicerContext): The RPC context

    Returns:
        str: The peer address or "unknown" if not found
    """
    try:
        peer = context.peer()
        return peer if peer else "unknown"
    except Exception:
        return "unknown"


def is_secure(context):
    """
    Check whether the underlying transport is actually encrypted.

    grpc-python's ``auth_context()`` returns a non-empty dict on every
    connection (insecure included) because the security metadata itself
    is recorded there as ``transport_security_type`` and
    ``security_level``. The previous implementation only checked the
    dict length, which made insecure channels report ``secure=True``.

    Returns:
        bool: True only when ``security_level`` indicates a real cipher
        (i.e. anything other than ``TSI_SECURITY_NONE`` /
        ``INTEGRITY_ONLY``). Falls back to the ``GRPC_HELLO_SECURE``
        env var if the auth context cannot be read.
    """
    try:
        auth_context = context.auth_context()
    except Exception:
        return _is_secure_env()

    if not auth_context:
        return _is_secure_env()

    # security_level is a list of bytes entries; any marker that names
    # the no-encryption or integrity-only levels means the wire is
    # plaintext (or signed but not encrypted).
    for level in auth_context.get("security_level", ()) or ():
        if isinstance(level, (bytes, bytearray)):
            for marker in _INSECURITY_MARKERS:
                if marker in level:
                    return False

    # No insecure marker -> the transport negotiated an actual cipher.
    return True


def log_request_start(logger, method, context):
    """
    Log the start of an RPC request and (best-effort) echo the request
    id back as initial metadata so the client side of the same RPC can
    see the same id in its own log lines.

    Args:
        logger (logging.Logger): The logger instance
        method (str): The RPC method name
        context (grpc.ServicerContext): The RPC context

    Returns:
        tuple: (request_id, peer, secure, start_time) for use in log_request_end
    """
    request_id = extract_request_id(context)
    peer = extract_peer(context)
    secure = is_secure(context)
    start_time = time.time()

    logger.info(
        "service=%s request_id=%s method=%s peer=%s secure=%s status=STARTED",
        SERVICE_NAME,
        request_id,
        method,
        peer,
        secure,
    )

    # Try to attach the (possibly generated) request id as initial
    # metadata so the client can correlate its log line with ours.
    # Initial metadata can only be sent from the servicer thread on
    # unary-unary / unary-stream; for streaming handlers the call may
    # already be in progress, so failures are swallowed.
    try:
        context.send_initial_metadata((("x-request-id", request_id),))
    except Exception:
        pass

    return request_id, peer, secure, start_time


def log_request_end(
    logger, method, request_id, peer, secure, start_time, status_code="OK"
):
    """
    Log the completion of an RPC request.

    Args:
        logger (logging.Logger): The logger instance
        method (str): The RPC method name
        request_id (str): The request ID
        peer (str): The peer address
        secure (bool): Whether the connection is secure
        start_time (float): The request start time
        status_code (str): The gRPC status code
    """
    duration_ms = int((time.time() - start_time) * 1000)

    logger.info(
        "service=%s request_id=%s method=%s peer=%s secure=%s duration_ms=%d status=%s",
        SERVICE_NAME,
        request_id,
        method,
        peer,
        secure,
        duration_ms,
        status_code,
    )


def log_request_error(
    logger,
    method,
    request_id,
    peer,
    secure,
    start_time,
    status_code,
    error_code,
    message,
    exception=None,
):
    """
    Log an error during RPC processing.

    Args:
        logger (logging.Logger): The logger instance
        method (str): The RPC method name
        request_id (str): The request ID
        peer (str): The peer address
        secure (bool): Whether the connection is secure
        start_time (float): The request start time
        status_code (str): The gRPC status code
        error_code (str): Error classification code
        message (str): Error message
        exception (Exception): Optional exception for stack trace
    """
    duration_ms = int((time.time() - start_time) * 1000)

    if exception:
        logger.error(
            "service=%s request_id=%s method=%s peer=%s secure=%s duration_ms=%d status=%s error_code=%s message=%s",
            SERVICE_NAME,
            request_id,
            method,
            peer,
            secure,
            duration_ms,
            status_code,
            error_code,
            message,
            exc_info=exception,
        )
    else:
        logger.error(
            "service=%s request_id=%s method=%s peer=%s secure=%s duration_ms=%d status=%s error_code=%s message=%s",
            SERVICE_NAME,
            request_id,
            method,
            peer,
            secure,
            duration_ms,
            status_code,
            error_code,
            message,
        )


def extract_tracing_headers(context):
    """
    Extract tracing headers from the incoming request context.

    Args:
        context (grpc.ServicerContext): The RPC context

    Returns:
        list: A list of (key, value) tuples containing the tracing headers
    """
    metadata = context.invocation_metadata()
    tracing_data = []

    for item in metadata:
        if item.key in TRACING_HEADERS:
            tracing_data.append((item.key, item.value))

    return tracing_data


def set_response_headers(context, request_id):
    """
    Set standard response headers for the RPC call.

    Args:
        context (grpc.ServicerContext): The RPC context
        request_id (str): The request ID to include in headers
    """
    try:
        # Send initial metadata (headers)
        context.send_initial_metadata(
            [
                ("server-id", "python-server"),
                ("x-server-version", "1.0.0"),
                ("x-request-id", request_id),
                ("x-response-timestamp", str(int(time.time() * 1000))),
            ]
        )
    except Exception as e:
        # Ignore errors if headers already sent
        pass


def set_response_trailers(context, duration_ms, status_code):
    """
    Set standard trailing metadata for the RPC call.

    Args:
        context (grpc.ServicerContext): The RPC context
        duration_ms (int): Request duration in milliseconds
        status_code (str): The gRPC status code
    """
    try:
        context.set_trailing_metadata(
            [("x-duration-ms", str(duration_ms)), ("x-status", status_code)]
        )
    except Exception as e:
        # Ignore errors if trailers already set
        pass


class LoggingInterceptor(grpc.ServerInterceptor):
    """
    gRPC server interceptor that logs requests with unified format.
    """

    def __init__(self, logger):
        self.logger = logger

    def intercept_service(self, continuation, handler_call_details):
        """
        Intercept the service call to add logging.

        Args:
            continuation: The next handler in the chain
            handler_call_details: Details about the RPC call

        Returns:
            The RPC handler
        """
        # Get the handler from the continuation
        handler = continuation(handler_call_details)

        if handler is None:
            return None

        # Wrap the handler to add logging
        if handler.unary_unary:
            return self._wrap_unary_unary(handler, handler_call_details.method)
        elif handler.unary_stream:
            return self._wrap_unary_stream(handler, handler_call_details.method)
        elif handler.stream_unary:
            return self._wrap_stream_unary(handler, handler_call_details.method)
        elif handler.stream_stream:
            return self._wrap_stream_stream(handler, handler_call_details.method)

        return handler

    def _wrap_unary_unary(self, handler, method):
        """Wrap unary-unary handler with logging."""

        def wrapper(request, context):
            request_id, peer, secure, start_time = log_request_start(
                self.logger, method, context
            )
            try:
                response = handler.unary_unary(request, context)
                log_request_end(
                    self.logger, method, request_id, peer, secure, start_time
                )
                return response
            except Exception as e:
                status_code, message = _extract_error_status(context, e)
                log_request_error(
                    self.logger,
                    method,
                    request_id,
                    peer,
                    secure,
                    start_time,
                    status_code,
                    status_code,
                    message,
                    e,
                )
                raise

        return grpc.unary_unary_rpc_method_handler(
            wrapper,
            request_deserializer=handler.request_deserializer,
            response_serializer=handler.response_serializer,
        )

    def _wrap_unary_stream(self, handler, method):
        """Wrap unary-stream handler with logging."""

        def wrapper(request, context):
            request_id, peer, secure, start_time = log_request_start(
                self.logger, method, context
            )
            try:
                for response in handler.unary_stream(request, context):
                    yield response
                log_request_end(
                    self.logger, method, request_id, peer, secure, start_time
                )
            except Exception as e:
                status_code, message = _extract_error_status(context, e)
                log_request_error(
                    self.logger,
                    method,
                    request_id,
                    peer,
                    secure,
                    start_time,
                    status_code,
                    status_code,
                    message,
                    e,
                )
                raise

        return grpc.unary_stream_rpc_method_handler(
            wrapper,
            request_deserializer=handler.request_deserializer,
            response_serializer=handler.response_serializer,
        )

    def _wrap_stream_unary(self, handler, method):
        """Wrap stream-unary handler with logging."""

        def wrapper(request_iterator, context):
            request_id, peer, secure, start_time = log_request_start(
                self.logger, method, context
            )
            try:
                response = handler.stream_unary(request_iterator, context)
                log_request_end(
                    self.logger, method, request_id, peer, secure, start_time
                )
                return response
            except Exception as e:
                status_code, message = _extract_error_status(context, e)
                log_request_error(
                    self.logger,
                    method,
                    request_id,
                    peer,
                    secure,
                    start_time,
                    status_code,
                    status_code,
                    message,
                    e,
                )
                raise

        return grpc.stream_unary_rpc_method_handler(
            wrapper,
            request_deserializer=handler.request_deserializer,
            response_serializer=handler.response_serializer,
        )

    def _wrap_stream_stream(self, handler, method):
        """Wrap stream-stream handler with logging."""

        def wrapper(request_iterator, context):
            request_id, peer, secure, start_time = log_request_start(
                self.logger, method, context
            )
            try:
                for response in handler.stream_stream(request_iterator, context):
                    yield response
                log_request_end(
                    self.logger, method, request_id, peer, secure, start_time
                )
            except Exception as e:
                status_code, message = _extract_error_status(context, e)
                log_request_error(
                    self.logger,
                    method,
                    request_id,
                    peer,
                    secure,
                    start_time,
                    status_code,
                    status_code,
                    message,
                    e,
                )
                raise

        return grpc.stream_stream_rpc_method_handler(
            wrapper,
            request_deserializer=handler.request_deserializer,
            response_serializer=handler.response_serializer,
        )
