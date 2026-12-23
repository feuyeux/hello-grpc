import ArgumentParser
@preconcurrency import Dispatch
import Foundation
import GRPCCore
import GRPCNIOTransportHTTP2
import GRPCProtobuf
import HelloCommon
import Logging
import NIOCore
import NIOPosix
import NIOSSL

/// Main server command for the gRPC Hello service.
/// Supports both secure (TLS) and insecure connections.
struct HelloServer: AsyncParsableCommand {
    /// Command-line options for server configuration
    struct Options {
        /// Determines whether the server should run in proxy mode
        var isProxyMode: Bool {
            ProcessInfo.processInfo.environment["GRPC_HELLO_PROXY"] == "Y"
        }

        /// Determines whether TLS is enabled from environment variable
        var useTLS: Bool {
            ProcessInfo.processInfo.environment["GRPC_HELLO_SECURE"] == "Y"
        }

        /// Gets the certificate base path from environment or default location
        var certBasePath: String {
            if let path = ProcessInfo.processInfo.environment["CERT_BASE_PATH"] {
                return path
            }

            #if os(macOS)
                return "/var/hello_grpc/server_certs"
            #elseif os(Windows)
                return "D:\\garden\\var\\hello_grpc\\server_certs"
            #else
                return "/var/hello_grpc/server_certs"
            #endif
        }
    }

    /// The entry point for the server command
    func run() async throws {
        let logger = Logger(label: "HelloServer")

        // Initialize OpenTelemetry when GRPC_HELLO_OTEL=Y. This is a
        // no-op when the env var is unset. Per-RPC interceptor wiring
        // is a follow-up PR; we start with the SDK-level hook so the
        // future tracer provider can be installed here.
        Otel.initOtel("hello-grpc-swift-server")

        logger.info("Starting gRPC server...")

        let options = Options()
        let conn: Connection = HelloConn()

        do {
            // Store backend configuration for lazy initialization
            var backendConfig: (host: String, port: Int, useTLS: Bool)? = nil

            if options.isProxyMode || conn.hasBackend {
                logger.info("Proxy mode enabled - backend client will be initialized on first request")
                let backendHost = conn.backendHost ?? "127.0.0.1"
                let backendPort = conn.backendPort ?? 9996
                backendConfig = (host: backendHost, port: backendPort, useTLS: options.useTLS)
                logger.info("Backend configured: \(backendHost):\(backendPort)")
            }

            // Create HelloService with backend configuration (client will be created lazily)
            let service = HelloService(backendConfig: backendConfig, certBasePath: options.certBasePath)
            defer { service.shutdownBackendClient() }
            logger.info("Service initialized \(backendConfig != nil ? "with" : "without") backend configuration")

            let transport: HTTP2ServerTransport.Posix

            // Configure transport with gzip compression enabled
            let transportConfig: HTTP2ServerTransport.Posix.Config = .defaults { config in
                config.compression.enabledAlgorithms = [.gzip, .deflate]
            }

            // Configure TLS if enabled
            if options.useTLS {
                logger.info("TLS is enabled, configuring secure transport")
                guard let host = conn.host, !host.isEmpty else {
                    logger.error("GRPC_SERVER 环境变量未设置，必须指定 host 以支持多实例启动")
                    throw RuntimeError("GRPC_SERVER 环境变量未设置，必须指定 host")
                }
                transport = try createSecureTransport(
                    options: options,
                    host: host,
                    port: conn.port ?? 9996,
                    config: transportConfig,
                    logger: logger
                )
            } else {
                logger.info("Using plaintext transport")
                guard let host = conn.host, !host.isEmpty else {
                    logger.error("GRPC_SERVER 环境变量未设置，必须指定 host 以支持多实例启动")
                    throw RuntimeError("GRPC_SERVER 环境变量未设置，必须指定 host")
                }
                transport = HTTP2ServerTransport.Posix(
                    address: .ipv4(host: host, port: conn.port ?? 9996),
                    transportSecurity: .plaintext,
                    config: transportConfig
                )
            }

            let services: [any RegistrableRPCService] = [
                service,
                HealthService(),
                ReflectionService(),
            ]

            // Create and start the server with optional OTel interceptor.
            let server: GRPCServer<HTTP2ServerTransport.Posix>
            if Otel.enabled {
                server = GRPCServer(
                    transport: transport,
                    services: services,
                    interceptors: [HelloServerInterceptor()]
                )
            } else {
                server = GRPCServer(transport: transport, services: services)
            }

            // Handle signals for graceful shutdown
            let signalSource = makeSignalSource()

            try await withThrowingDiscardingTaskGroup { group in
                // Start the server
                group.addTask { try await server.serve() }

                // Wait for the server to start and log the address
                let address = try await transport.listeningAddress
                logger.info("Server started on port \(address)")
                logger.info("Version: \(Utils.getVersion())")

                // Handle graceful shutdown with an event-driven approach
                // This task will complete when a signal is received
                try await withTaskCancellationHandler {
                    for await _ in signalSource {
                        logger.info("Received shutdown signal, stopping server...")
                        throw CancellationError()
                    }
                } onCancel: {
                    logger.info("Server shutdown initiated")
                }
            }
        } catch is CancellationError {
            logger.info("Server shut down gracefully")
        } catch {
            logger.error("Server failed with error: \(error)")
            throw error
        }
    }

    /// Creates a secure transport with TLS configuration
    private func createSecureTransport(
        options: Options,
        host: String,
        port: Int,
        config: HTTP2ServerTransport.Posix.Config,
        logger: Logger
    ) throws -> HTTP2ServerTransport.Posix {
        let keyPath = "\(options.certBasePath)/private.key"
        let chainPath = "\(options.certBasePath)/full_chain.pem"

        logger.info("Using certificates from: \(options.certBasePath)")

        let hasKey = FileManager.default.fileExists(atPath: keyPath)
        let hasChain = FileManager.default.fileExists(atPath: chainPath)
        if !hasKey || !hasChain {
            let allowFallback =
                ProcessInfo.processInfo.environment["GRPC_HELLO_INSECURE_FALLBACK"] == "Y"
            if allowFallback {
                logger.warning(
                    "GRPC_HELLO_INSECURE_FALLBACK=Y - TLS certificate files missing in \(options.certBasePath), falling back to plaintext"
                )
                return HTTP2ServerTransport.Posix(
                    address: .ipv4(host: host, port: port),
                    transportSecurity: .plaintext,
                    config: config
                )
            }
            throw RuntimeError(
                "GRPC_HELLO_SECURE=Y but required TLS files are missing in \(options.certBasePath) (expected full_chain.pem and private.key; set GRPC_HELLO_INSECURE_FALLBACK=Y to explicitly allow insecure server)"
            )
        }

        // Create TLS certificate chain and private key
        return HTTP2ServerTransport.Posix(
            address: .ipv4(host: host, port: port),
            transportSecurity: .tls(
                certificateChain: [.file(path: chainPath, format: .pem)],
                privateKey: .file(path: keyPath, format: .pem)
            ),
            config: config
        )
    }

    /// Creates a signal source for graceful shutdown
    private func makeSignalSource() -> AsyncStream<Void> {
        let signalQueue = DispatchQueue(label: "signal-queue")
        let signalSource = AsyncStream<Void> { continuation in
            let sigintSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: signalQueue)
            let sigtermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: signalQueue)

            sigintSource.setEventHandler {
                continuation.yield()
                continuation.finish()
            }

            sigtermSource.setEventHandler {
                continuation.yield()
                continuation.finish()
            }

            sigintSource.resume()
            sigtermSource.resume()

            signal(SIGINT, SIG_IGN)
            signal(SIGTERM, SIG_IGN)

            continuation.onTermination = { _ in
                sigintSource.cancel()
                sigtermSource.cancel()
                signal(SIGINT, SIG_DFL)
                signal(SIGTERM, SIG_DFL)
            }
        }

        return signalSource
    }
}

struct RuntimeError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@main
extension HelloServer {}
