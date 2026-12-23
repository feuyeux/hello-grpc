# encoding: utf-8
"""
gRPC server implementation that demonstrates four gRPC communication patterns.

This module implements a gRPC server that supports:
1. Unary RPC (Talk)
2. Server Streaming RPC (TalkOneAnswerMore)
3. Client Streaming RPC (TalkMoreAnswerOne)
4. Bidirectional Streaming RPC (TalkBidirectional)

The server can act as an endpoint or proxy requests to a backend service.

This server follows the standardized structure:
1. Configuration constants
2. Logger initialization
3. Service implementation
4. Helper functions
5. Main server function
6. Cleanup and shutdown
"""

import logging
import os
import platform
import signal
import sys
import threading
import time
import uuid
from concurrent import futures
from logging.handlers import RotatingFileHandler
from pathlib import Path

import grpc
from grpc_health.v1 import health, health_pb2, health_pb2_grpc
from grpc_reflection.v1alpha import reflection

# Add the parent directory to the Python path so `conn` resolves when this
# script is run directly (e.g. `python server/protoServer.py`) from a
# working directory other than the package root. Must run before the
# `from conn import ...` imports below.
sys.path.append(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from conn import connection, error_mapper, landing_pb2, landing_pb2_grpc, otel, utils
from conn.log_formatter import LoggingInterceptor


# Configuration constants
MAX_WORKERS = os.cpu_count() or 4
DEFAULT_PORT = "9996"
SHUTDOWN_GRACE_PERIOD_SECONDS = 30

# Configure logging
# Dual handler: StreamHandler for terminal visibility (so users running
# the server interactively see live output), RotatingFileHandler into the
# same log/hello-grpc.log the client writes to so a single log file
# captures the whole client<->server conversation. Pattern mirrors
# conn/connection.py (client side).
os.makedirs("log", exist_ok=True)
logger = logging.getLogger("grpc-server")
logger.setLevel(logging.INFO)

console = logging.StreamHandler()
console.setLevel(logging.INFO)
console_formatter = logging.Formatter(
    "[%(asctime)s.%(msecs)03d] [%(levelname)s] [%(name)s] %(message)s",
    datefmt="%Y-%m-%d %H:%M:%S",
)
console.setFormatter(console_formatter)

file_handler = RotatingFileHandler(
    "log/hello-grpc.log", maxBytes=19500 * 1024, backupCount=5
)
file_handler.setLevel(logging.INFO)
file_formatter = logging.Formatter(
    "[%(asctime)s.%(msecs)03d] [%(threadName)s] [%(levelname)s] [%(name)s] %(message)s",
    datefmt="%Y-%m-%d %H:%M:%S",
)
file_handler.setFormatter(file_formatter)

logger.addHandler(console)
logger.addHandler(file_handler)

# Global flag for graceful shutdown
shutdown_requested = False
shutdown_event = threading.Event()
rpc_calls_counter = None

# Define tracing headers to propagate
TRACING_HEADERS = [
    "x-request-id",
    "x-b3-traceid",
    "x-b3-spanid",
    "x-b3-parentspanid",
    "x-b3-sampled",
    "x-b3-flags",
    "x-ot-span-context",
]


def signal_handler(signum, frame):
    """
    Handle shutdown signals for graceful termination.

    Args:
        signum: Signal number
        frame: Current stack frame
    """
    global shutdown_requested
    logger.info("Received shutdown signal, initiating graceful shutdown")
    shutdown_requested = True
    shutdown_event.set()


def get_certificate_paths():
    """
    Get platform-specific certificate paths.

    Uses environment variable CERT_BASE_PATH if set, otherwise
    determines appropriate path based on operating system.

    Returns:
        tuple: A tuple containing (cert_path, key_path, chain_path, root_path)
    """
    # Check for environment variable override
    base_path = os.getenv("CERT_BASE_PATH")
    if not base_path:
        # Use platform-specific paths
        system = platform.system()
        if system == "Windows":
            base_path = Path("d:/garden/var/hello_grpc/server_certs")
        elif system == "Darwin":  # macOS
            base_path = Path("/var/hello_grpc/server_certs")
        else:  # Linux or other Unix
            base_path = Path("/var/hello_grpc/server_certs")
    else:
        base_path = Path(base_path)

    return (
        base_path / "cert.pem",
        base_path / "private.key",
        base_path / "full_chain.pem",
        base_path / "myssl_root.cer",
    )


def create_response(data, context=None):
    """
    Create a TalkResult object with response data.

    Args:
        data (str): The request ID (typically a language index)

    Returns:
        landing_pb2.TalkResult: A result object with timestamp, type and key-value data
    """
    try:
        index = int(data)
    except (TypeError, ValueError):
        index = -1

    if index < 0 or index >= len(utils.hellos):
        message = f"data must be an integer between 0 and {len(utils.hellos) - 1}"
        if context is not None:
            context.abort(grpc.StatusCode.INVALID_ARGUMENT, message)
        raise ValueError(message)
    hello = utils.hellos[index]
    answer = utils.ans.get(hello)

    result = landing_pb2.TalkResult()
    result.id = int(time.time())
    result.type = landing_pb2.OK

    # Add metadata to the response
    result.kv.update(
        {
            "id": str(uuid.uuid4()),
            "idx": data,
            "data": f"{hello},{answer}",
            "meta": "PYTHON",
        }
    )

    return result


def extract_tracing_headers(method_name, context):
    """
    Extract tracing headers from the incoming request context.

    Args:
        method_name (str): The name of the gRPC method being called
        context (grpc.ServicerContext): The RPC context

    Returns:
        list: A list of (key, value) tuples containing the tracing headers
    """
    metadata = context.invocation_metadata()
    tracing_data = {}

    for item in metadata:
        key = item.key if hasattr(item, "key") else item[0]
        value = item.value if hasattr(item, "value") else item[1]
        if key in TRACING_HEADERS:
            logger.info("%s - Tracing header: %s:%s", method_name, key, value)
            tracing_data[key] = value

    return list(tracing_data.items())


def log_request_headers(method_name, context):
    """
    Log headers from the incoming request context.

    Args:
        method_name (str): The name of the gRPC method being called
        context (grpc.ServicerContext): The RPC context
    """
    metadata = context.invocation_metadata()
    for item in metadata:
        key = item.key if hasattr(item, "key") else item[0]
        value = item.value if hasattr(item, "value") else item[1]
        logger.info("%s - Header: %s:%s", method_name, key, value)


def record_rpc_call(method_name):
    """Increment the OTel-gated rpc_calls_total counter when enabled."""
    if rpc_calls_counter is None:
        return
    rpc_calls_counter.add(
        1,
        {
            "rpc.system": "grpc",
            "rpc.service": "LandingService",
            "rpc.method": method_name,
        },
    )


class LandingServiceServer(landing_pb2_grpc.LandingServiceServicer):
    """
    Implementation of the LandingService gRPC service.

    This class demonstrates four types of gRPC communication patterns:
    1. Unary RPC
    2. Server Streaming RPC
    3. Client Streaming RPC
    4. Bidirectional Streaming RPC
    """

    def __init__(self, backend_service=None):
        """
        Initialize the LandingServiceServer.

        Args:
            backend_service: The next service in the chain (for proxying requests),
                           or None if this is the final server in the chain
        """
        self.backend_service = backend_service

    def Talk(self, request, context):
        """
        Unary RPC implementation.

        Args:
            request (landing_pb2.TalkRequest): Client request with data and metadata
            context (grpc.ServicerContext): The RPC context

        Returns:
            landing_pb2.TalkResponse: Response to send back to the client
        """
        record_rpc_call("Talk")
        request_id = f"unary-{time.time_ns()}"
        logger.info("Unary call - data: %s, meta: %s", request.data, request.meta)

        if self.backend_service:
            # Forward request to backend service
            headers = extract_tracing_headers("Talk", context)
            try:
                return self.backend_service.Talk(request=request, metadata=headers)
            except Exception as e:
                logger.error("Error forwarding unary request: %s", e)
                error_mapper.set_error_status(context, e, request_id)
                return landing_pb2.TalkResponse()
        else:
            # Process request locally
            log_request_headers("Talk", context)
            response = landing_pb2.TalkResponse()
            response.status = 200
            response.results.append(create_response(request.data, context))
            return response

    def TalkOneAnswerMore(self, request, context):
        """
        Server streaming RPC implementation.

        Args:
            request (landing_pb2.TalkRequest): Client request with comma-separated data
            context (grpc.ServicerContext): The RPC context

        Yields:
            landing_pb2.TalkResponse: Multiple responses to send back to the client
        """
        record_rpc_call("TalkOneAnswerMore")
        request_id = f"server-stream-{time.time_ns()}"
        logger.info(
            "Server streaming call - data: %s, meta: %s", request.data, request.meta
        )

        if self.backend_service:
            # Forward request to backend service
            headers = extract_tracing_headers("TalkOneAnswerMore", context)
            try:
                responses = self.backend_service.TalkOneAnswerMore(
                    request=request, metadata=headers
                )
                for response in responses:
                    yield response
            except Exception as e:
                logger.error("Error in server streaming: %s", e)
                error_mapper.abort_with_error(context, e, request_id)
        else:
            # Process request locally
            log_request_headers("TalkOneAnswerMore", context)
            data_items = request.data.split(",")

            for item in data_items:
                response = landing_pb2.TalkResponse()
                response.status = 200
                response.results.append(create_response(item, context))
                yield response

    def TalkMoreAnswerOne(self, request_iterator, context):
        """
        Client streaming RPC implementation.

        Args:
            request_iterator: An iterator of client requests
            context (grpc.ServicerContext): The RPC context

        Returns:
            landing_pb2.TalkResponse: A single response for all requests
        """
        record_rpc_call("TalkMoreAnswerOne")
        request_id = f"client-stream-{time.time_ns()}"

        if self.backend_service:
            # Forward requests to backend service
            headers = extract_tracing_headers("TalkMoreAnswerOne", context)
            try:
                return self.backend_service.TalkMoreAnswerOne(
                    request_iterator=request_iterator, metadata=headers
                )
            except Exception as e:
                logger.error("Error in client streaming: %s", e)
                error_mapper.abort_with_error(context, e, request_id)
                return landing_pb2.TalkResponse()
        else:
            # Process requests locally
            log_request_headers("TalkMoreAnswerOne", context)
            response = landing_pb2.TalkResponse()
            response.status = 200

            for request in request_iterator:
                logger.info(
                    "Client streaming request - data: %s, meta: %s",
                    request.data,
                    request.meta,
                )
                response.results.append(create_response(request.data, context))

            return response

    def TalkBidirectional(self, request_iterator, context):
        """
        Bidirectional streaming RPC implementation.

        Args:
            request_iterator: An iterator of client requests
            context (grpc.ServicerContext): The RPC context

        Yields:
            landing_pb2.TalkResponse: Multiple responses, one for each request
        """
        record_rpc_call("TalkBidirectional")
        request_id = f"bidirectional-{time.time_ns()}"

        if self.backend_service:
            # Forward requests to backend service
            headers = extract_tracing_headers("TalkBidirectional", context)
            try:
                responses = self.backend_service.TalkBidirectional(
                    request_iterator=request_iterator, metadata=headers
                )
                for response in responses:
                    yield response
            except Exception as e:
                logger.error("Error in bidirectional streaming: %s", e)
                error_mapper.abort_with_error(context, e, request_id)
        else:
            # Process requests locally
            log_request_headers("TalkBidirectional", context)

            for request in request_iterator:
                logger.info(
                    "Bidirectional streaming request - data: %s, meta: %s",
                    request.data,
                    request.meta,
                )

                response = landing_pb2.TalkResponse()
                response.status = 200
                response.results.append(create_response(request.data, context))
                yield response


def serve():
    """
    Start the gRPC server with the LandingService implementation.

    The server can be configured with the following environment variables:
    - GRPC_HELLO_BACKEND: Backend service to proxy requests to
    - GRPC_SERVER_PORT: Port to listen on (default: 9996)
    - GRPC_HELLO_SECURE: Whether to use TLS ('Y' for TLS)
    - GRPC_HELLO_OTEL: Set to 'Y' to install the OpenTelemetry tracing
      pipeline (conn/otel.init_otel). Spans go to stdout via the
      ConsoleSpanExporter; swap for OtlpExporter at the conn/otel
      call site to ship to a real backend.
    """
    # Initialize OpenTelemetry before constructing the server so
    # the server-side interceptor factory (below) sees a configured
    # global TracerProvider. No-op when the env var is off.
    global rpc_calls_counter
    otel.init_otel("hello-grpc-python-server")
    meter = otel.init_metrics("hello-grpc-python-server")
    if meter is not None:
        rpc_calls_counter = meter.create_counter(
            "rpc_calls_total",
            unit="{call}",
            description="Total number of gRPC calls handled",
        )

    # Setup signal handling for graceful shutdown
    signal.signal(signal.SIGINT, signal_handler)
    signal.signal(signal.SIGTERM, signal_handler)

    # Set up backend connection if configured
    backend_host = os.getenv("GRPC_HELLO_BACKEND")
    backend_service = None
    channel = None

    if backend_host:
        logger.info("Configuring backend service: %s", backend_host)
        channel = connection.build_channel()
        backend_service = landing_pb2_grpc.LandingServiceStub(channel)

    # Create and configure gRPC server. The LoggingInterceptor class is
    # defined in conn/log_formatter.py with full unary-unary /
    # unary-stream / stream-unary / stream-stream wrappers for B4
    # (server interceptor) — see the parity audit report. Register it
    # here so it actually runs on every RPC instead of being dead code.
    # The OpenTelemetry interceptor is added to the same chain when
    # GRPC_HELLO_OTEL=Y; conn/otel.py returns None otherwise.
    server_impl = LandingServiceServer(backend_service)
    chain = [LoggingInterceptor(logger)]
    otel_server = otel.server_interceptor()
    if otel_server is not None:
        chain.append(otel_server)
    server = grpc.server(
        futures.ThreadPoolExecutor(max_workers=MAX_WORKERS),
        interceptors=tuple(chain),
        options=(
            # Server-side HTTP/2 keepalive, mirroring the Go server settings.
            ("grpc.keepalive_time_ms", 30000),
            ("grpc.keepalive_timeout_ms", 5000),
            ("grpc.http2.min_recv_ping_interval_without_data_ms", 5000),
            ("grpc.keepalive_permit_without_calls", 1),
        ),
    )
    landing_pb2_grpc.add_LandingServiceServicer_to_server(server_impl, server)

    # B7 — gRPC Health Check
    health_servicer = health.HealthServicer()
    health_pb2_grpc.add_HealthServicer_to_server(health_servicer, server)
    health_servicer.set("", health_pb2.HealthCheckResponse.SERVING)

    # C4 — gRPC Server Reflection
    SERVICE_NAMES = (
        landing_pb2.DESCRIPTOR.services_by_name["LandingService"].full_name,
        reflection.SERVICE_NAME,
    )
    reflection.enable_server_reflection(SERVICE_NAMES, server)

    # Configure server port and optional TLS
    port = os.getenv("GRPC_SERVER_PORT", DEFAULT_PORT)
    address = f"[::]:{port}"
    secure_mode = os.getenv("GRPC_HELLO_SECURE") == "Y"

    if secure_mode:
        # Set up TLS
        try:
            cert_path, key_path, chain_path, root_path = get_certificate_paths()
            logger.info("Using TLS with certificates from: %s", cert_path.parent)

            with open(cert_path, "rb") as f:
                certificate = f.read()
            with open(key_path, "rb") as f:
                private_key = f.read()
            with open(chain_path, "rb") as f:
                certificate_chain = f.read()
            with open(root_path, "rb") as f:
                root_certificates = f.read()

            server_credentials = grpc.ssl_server_credentials(
                [(private_key, certificate_chain)],
                root_certificates,
                # Require and verify the client certificate (mutual TLS). The
                # Python client (conn/connection.py build_channel) always
                # presents a client certificate when GRPC_HELLO_SECURE=Y, so
                # this matches the README's documented mTLS support and the
                # Go server's tls.RequireAndVerifyClientCert behavior.
                require_client_auth=True,
            )
            server.add_secure_port(address, server_credentials)
            logger.info("Starting secure gRPC server on port %s", port)
        except (FileNotFoundError, PermissionError) as e:
            logger.error("TLS certificate error: %s", e)
            if os.getenv("GRPC_HELLO_INSECURE_FALLBACK") == "Y":
                logger.warning(
                    "GRPC_HELLO_INSECURE_FALLBACK=Y - falling back to insecure mode"
                )
                server.add_insecure_port(address)
                logger.info("Starting insecure gRPC server on port %s", port)
            else:
                raise RuntimeError(
                    "GRPC_HELLO_SECURE=Y but TLS certificates could not be loaded: "
                    f"{e}. Set CERT_BASE_PATH to the certificate directory, or set "
                    "GRPC_HELLO_INSECURE_FALLBACK=Y to explicitly allow insecure "
                    "mode."
                ) from e
    else:
        server.add_insecure_port(address)
        logger.info("Starting insecure gRPC server on port %s", port)

    # Register with etcd if discovery is enabled
    from conn.etcd_discovery import is_etcd_discovery, register_to_etcd

    etcd_stop = None
    if is_etcd_discovery():
        server_host = os.getenv("GRPC_SERVER", "localhost")
        etcd_stop = register_to_etcd(server_host, port)
        logger.info("Registered with etcd: %s:%s", server_host, port)

    # Start server
    python_version = (
        f"{sys.version_info.major}.{sys.version_info.minor}.{sys.version_info.micro}"
    )
    logger.info(
        "Python gRPC server [version: %s] (Python %s)",
        utils.get_version(),
        python_version,
    )
    server.start()

    try:
        logger.info("Server started successfully, waiting for requests...")
        shutdown_event.wait()
    except KeyboardInterrupt:
        logger.info("Received interrupt signal, shutting down...")
    finally:
        # Stop etcd keepalive if active
        if etcd_stop:
            etcd_stop.set()
            logger.info("Stopped etcd keepalive")

        # Graceful shutdown
        logger.info(
            "Initiating graceful shutdown (grace period: %ds)...",
            SHUTDOWN_GRACE_PERIOD_SECONDS,
        )
        stopped_event = server.stop(SHUTDOWN_GRACE_PERIOD_SECONDS)
        stopped_event.wait()

        if channel:
            logger.debug("Closing backend channel")
            channel.close()

        logger.info("Server shutdown complete")


if __name__ == "__main__":
    serve()
