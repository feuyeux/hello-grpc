/// gRPC Client implementation for the Landing service (Swift).
///
/// This client demonstrates all four gRPC communication patterns:
/// 1. Unary RPC
/// 2. Server streaming RPC
/// 3. Client streaming RPC
/// 4. Bidirectional streaming RPC
///
/// The implementation follows standardized patterns for error handling,
/// logging, and graceful shutdown.

import ArgumentParser
import Foundation
import GRPCCore
import GRPCNIOTransportHTTP2
import GRPCProtobuf
import HelloCommon
import Logging
import NIOCore
import NIOSSL

// Configuration constants
private let retryAttempts = 3
private let retryDelaySeconds: UInt64 = 2
private let iterationCount = 3
private let requestDelayMs: UInt64 = 200
private let sendDelayMs: UInt64 = 2
private let requestTimeoutSeconds: UInt64 = 5
private let defaultBatchSize = 5

// Async-signal-safe global shutdown flag
nonisolated(unsafe) private var globalShutdownRequested: sig_atomic_t = 0

private struct ClientRuntimeError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct HelloClient: AsyncParsableCommand {
    private var shutdownRequested: Bool {
        globalShutdownRequested != 0
    }

    private var defaultCallOptions: CallOptions {
        var options = CallOptions.defaults
        options.timeout = .seconds(Int64(requestTimeoutSeconds))
        return options
    }
    
    func run() async throws {
        let logger = Logger(label: "HelloClient")
        setupSignalHandling()

        // Initialize OpenTelemetry when GRPC_HELLO_OTEL=Y. This is a
        // no-op when the env var is unset. Per-RPC interceptor wiring
        // is a follow-up PR; we start with the SDK-level hook so the
        // future tracer provider can be installed here.
        Otel.initOtel("hello-grpc-swift-client")

        logger.info("Starting gRPC client [version: \(getVersion())]")
        
        var succeeded = false
        var lastError: Error?

        // Retry logic for connection
        for attempt in 1...retryAttempts {
            if shutdownRequested {
                logger.info("Client shutting down, aborting connection attempts")
                return
            }
            
            logger.info("Connection attempt \(attempt)/\(retryAttempts)")
            
            do {
                let transport = try await createTransport(logger: logger)
                
                let attemptSucceeded = try await withGRPCClient(
                    transport: transport,
                    interceptors: Otel.enabled ? [HelloClientInterceptor()] : []
                ) { client -> Bool in
                    let serviceClient: Hello_LandingService.Client<HTTP2ClientTransport.Posix> =
                        Hello_LandingService.Client(wrapping: client)
                    
                    return await runGrpcCalls(
                        client: serviceClient,
                        logger: logger,
                        delayMs: requestDelayMs,
                        iterations: iterationCount
                    )
                }

                if attemptSucceeded {
                    succeeded = true
                    break
                }
                if shutdownRequested {
                    break
                }
                lastError = ClientRuntimeError("gRPC calls failed on attempt \(attempt)")
            } catch {
                logger.error("Connection attempt \(attempt) failed: \(error)")
                lastError = error
            }

            if attempt < retryAttempts && !shutdownRequested {
                logger.info("Retrying in \(retryDelaySeconds) seconds...")
                try await Task.sleep(nanoseconds: retryDelaySeconds * 1_000_000_000)
            }
        }
        
        if shutdownRequested {
            logger.info("Client execution was cancelled")
            return
        }

        if !succeeded {
            logger.error("All \(retryAttempts) connection attempts failed")
            throw lastError ?? ExitCode.failure
        }

        logger.info("Client execution completed successfully")
    }
    
    /// Set up signal handling for graceful shutdown
    private func setupSignalHandling() {
        signal(SIGINT) { _ in
            globalShutdownRequested = 1
        }
        
        signal(SIGTERM) { _ in
            globalShutdownRequested = 1
        }
    }
    
    /// Create and configure the gRPC transport
    private func createTransport(logger: Logger) async throws -> HTTP2ClientTransport.Posix {
        let conn = HelloConn()
        let connectTo = conn.host ?? "127.0.0.1"
        let useTLS = ProcessInfo.processInfo.environment["GRPC_HELLO_SECURE"] == "Y"

        // Client-side HTTP/2 keepalive and gzip compression, mirroring the
        // Go/Java/Python/etc. client settings.
        let transportConfig: HTTP2ClientTransport.Posix.Config = .defaults { config in
            config.connection.keepalive = .init(
                time: .seconds(10),
                timeout: .seconds(1),
                allowWithoutCalls: true
            )
            // Enable gzip compression for outbound and inbound messages
            config.compression.algorithm = .gzip
            config.compression.enabledAlgorithms = [.gzip, .deflate]
        }
        
        logger.info("Connecting to \(connectTo):\(conn.port ?? 9996)")
        logger.info("TLS Mode: \(useTLS ? "Enabled" : "Disabled")")
        
        if useTLS {
            let certBasePath = getCertBasePath()
            let preferredRootCertPath = "\(certBasePath)/myssl_root.cer"
            let fallbackRootCertPath = "\(certBasePath)/full_chain.pem"
            let resolvedRootCertPath: String?
            if FileManager.default.fileExists(atPath: preferredRootCertPath) {
                resolvedRootCertPath = preferredRootCertPath
            } else if FileManager.default.fileExists(atPath: fallbackRootCertPath) {
                resolvedRootCertPath = fallbackRootCertPath
            } else {
                resolvedRootCertPath = nil
            }
            
            logger.info("Using certificates from: \(certBasePath)")
            
            if let rootCertPath = resolvedRootCertPath {
                logger.info("Loading root certificate: \(rootCertPath)")
                
                return try HTTP2ClientTransport.Posix(
                    target: .ipv4(host: connectTo, port: conn.port ?? 9996),
                    transportSecurity: .tls(
                        .init(
                            certificateChain: [],
                            privateKey: nil,
                            serverCertificateVerification: .fullVerification,
                            trustRoots: .certificates([.file(path: rootCertPath, format: .pem)])
                        )
                    ),
                    config: transportConfig
                )
            } else {
                let allowFallback =
                    ProcessInfo.processInfo.environment["GRPC_HELLO_INSECURE_FALLBACK"] == "Y"
                if allowFallback {
                    logger.warning(
                        "GRPC_HELLO_INSECURE_FALLBACK=Y - root certificate not found in \(certBasePath), falling back to plaintext"
                    )
                } else {
                    throw ClientRuntimeError(
                        "GRPC_HELLO_SECURE=Y but root certificate not found in \(certBasePath) (set GRPC_HELLO_INSECURE_FALLBACK=Y to explicitly allow insecure fallback)"
                    )
                }
            }
        }
        
        logger.info("Using plaintext connection")
        return try HTTP2ClientTransport.Posix(
            target: .ipv4(host: connectTo, port: conn.port ?? 9996),
            transportSecurity: .plaintext,
            config: transportConfig
        )
    }
    
    /// Run all gRPC call patterns multiple times
    private func runGrpcCalls(
        client: Hello_LandingService.ClientProtocol,
        logger: Logger,
        delayMs: UInt64,
        iterations: Int
    ) async -> Bool {
        for iteration in 1...iterations {
            if shutdownRequested {
                return false
            }
            
            logger.info("====== Starting iteration \(iteration)/\(iterations) ======")
            
            do {
                // 1. Unary RPC
                logger.info("----- Executing unary RPC -----")
                try await executeUnaryCall(client: client, logger: logger)
                
                // 2. Server streaming RPC
                logger.info("----- Executing server streaming RPC -----")
                try await executeServerStreamingCall(client: client, logger: logger)
                
                // 3. Client streaming RPC
                logger.info("----- Executing client streaming RPC -----")
                let response = try await executeClientStreamingCall(client: client, logger: logger)
                logResponse(response, logger: logger)
                
                // 4. Bidirectional streaming RPC
                logger.info("----- Executing bidirectional streaming RPC -----")
                try await executeBidirectionalStreamingCall(client: client, logger: logger)
                
                if iteration < iterations && !shutdownRequested {
                    logger.info("Waiting \(delayMs)ms before next iteration...")
                    try await Task.sleep(nanoseconds: delayMs * 1_000_000)
                }
            } catch {
                logger.error("Error in iteration \(iteration): \(error)")
                return false
            }
        }
        
        logger.info("All gRPC calls completed successfully")
        return true
    }
    
    /// Execute unary RPC call
    private func executeUnaryCall(
        client: Hello_LandingService.ClientProtocol,
        logger: Logger
    ) async throws {
        let requestId = "unary-\(Date().timeIntervalSince1970)"
        
        let request: Hello_TalkRequest = .with {
            $0.data = "0"
            $0.meta = "SWIFT"
        }
        
        let metadata: Metadata = [
            "request-id": .string(requestId),
            "client": .string("swift-client")
        ]
        
        logger.info("Sending unary request: data=\(request.data), meta=\(request.meta)")
        let startTime = Date()
        
        do {
            // A6 client retry: retries only on UNAVAILABLE with exponential
            // backoff, matching the retryPolicy service config used by the
            // other language clients (grpc-swift has no built-in
            // service-config support).
            let callOptions = defaultCallOptions
            let response = try await Retry.call(method: "Talk", logger: logger) {
                try await client.talk(request, metadata: metadata, options: callOptions)
            }
            let duration = Date().timeIntervalSince(startTime) * 1000
            logger.info("Unary call successful in \(Int(duration))ms")
            logResponse(response, logger: logger)
        } catch {
            logError(error, requestId: requestId, method: "Talk", logger: logger)
            throw error
        }
    }
    
    /// Execute server streaming RPC call
    private func executeServerStreamingCall(
        client: Hello_LandingService.ClientProtocol,
        logger: Logger
    ) async throws {
        let requestId = "server-stream-\(Date().timeIntervalSince1970)"
        
        let request: Hello_TalkRequest = .with {
            $0.data = "0,1,2"
            $0.meta = "SWIFT"
        }
        
        let metadata: Metadata = [
            "request-id": .string(requestId),
            "client": .string("swift-client")
        ]
        
        logger.info("Starting server streaming with request: data=\(request.data), meta=\(request.meta)")
        let startTime = Date()
        
        do {
            final class Counter: @unchecked Sendable {
                var value = 0
            }
            let responseCount = Counter()
            try await client.talkOneAnswerMore(
                request,
                metadata: metadata,
                options: defaultCallOptions
            ) { response in
                for try await resp in response.messages {
                    if shutdownRequested {
                        logger.info("Server streaming cancelled")
                        return
                    }
                    responseCount.value += 1
                    logger.info("Received server streaming response #\(responseCount.value):")
                    logResponse(resp, logger: logger)
                }
            }
            
            let duration = Date().timeIntervalSince(startTime) * 1000
            logger.info("Server streaming completed: received \(responseCount.value) responses in \(Int(duration))ms")
        } catch {
            logError(error, requestId: requestId, method: "TalkOneAnswerMore", logger: logger)
            throw error
        }
    }
    
    /// Execute client streaming RPC call
    private func executeClientStreamingCall(
        client: Hello_LandingService.ClientProtocol,
        logger: Logger
    ) async throws -> Hello_TalkResponse {
        let requestId = "client-stream-\(Date().timeIntervalSince1970)"
        let requests = buildLinkRequests()
        
        let metadata: Metadata = [
            "request-id": .string(requestId),
            "client": .string("swift-client")
        ]

        logger.info("Starting client streaming with \(requests.count) requests")
        let startTime = Date()
        
        do {
            let response = try await client.talkMoreAnswerOne(
                metadata: metadata,
                options: defaultCallOptions
            ) { writer in
                var requestCount = 0
                for request in requests {
                    if shutdownRequested {
                        logger.info("Client streaming cancelled")
                        return
                    }
                    requestCount += 1
                    logger.info("Sending client streaming request #\(requestCount): data=\(request.data), meta=\(request.meta)")
                    try await writer.write(request)
                    try await Task.sleep(nanoseconds: sendDelayMs * 1_000_000)
                }
            }
            
            let duration = Date().timeIntervalSince(startTime) * 1000
            logger.info("Client streaming completed: sent \(requests.count) requests in \(Int(duration))ms")
            return response
        } catch {
            logError(error, requestId: requestId, method: "TalkMoreAnswerOne", logger: logger)
            throw error
        }
    }
    
    /// Execute bidirectional streaming RPC call
    private func executeBidirectionalStreamingCall(
        client: Hello_LandingService.ClientProtocol,
        logger: Logger
    ) async throws {
        let requestId = "bidirectional-\(Date().timeIntervalSince1970)"
        let requests = buildLinkRequests()
        
        let metadata: Metadata = [
            "request-id": .string(requestId),
            "client": .string("swift-client")
        ]

        logger.info("Starting bidirectional streaming with \(requests.count) requests")
        let startTime = Date()
        
        do {
            final class Counter: @unchecked Sendable {
                var value = 0
            }
            let responseCount = Counter()
            try await client.talkBidirectional(
                metadata: metadata,
                options: defaultCallOptions
            ) { writer in
                var requestCount = 0
                for request in requests {
                    if shutdownRequested {
                        logger.info("Bidirectional streaming cancelled")
                        return
                    }
                    requestCount += 1
                    logger.info("Sending bidirectional streaming request #\(requestCount): data=\(request.data), meta=\(request.meta)")
                    try await writer.write(request)
                    try await Task.sleep(nanoseconds: sendDelayMs * 1_000_000)
                }
            } onResponse: { responses in
                for try await response in responses.messages {
                    if shutdownRequested {
                        logger.info("Bidirectional streaming cancelled")
                        return
                    }
                    responseCount.value += 1
                    logger.info("Received bidirectional streaming response #\(responseCount.value):")
                    logResponse(response, logger: logger)
                }
            }
            
            let duration = Date().timeIntervalSince(startTime) * 1000
            logger.info("Bidirectional streaming completed in \(Int(duration))ms")
        } catch {
            logError(error, requestId: requestId, method: "TalkBidirectional", logger: logger)
            throw error
        }
    }
    
    /// Build a list of link requests for testing streaming RPCs
    private func buildLinkRequests() -> [Hello_TalkRequest] {
        return (0..<defaultBatchSize).map { _ in
            .with {
                $0.data = String(Int.random(in: 0..<6))
                $0.meta = "SWIFT"
            }
        }
    }
    
    /// Log response details
    private func logResponse(_ response: Hello_TalkResponse, logger: Logger) {
        logger.info("Response status: \(response.status), results: \(response.results.count)")
        
        for (index, result) in response.results.enumerated() {
            let meta = result.kv["meta"] ?? ""
            let id = result.kv["id"] ?? ""
            let idx = result.kv["idx"] ?? ""
            let data = result.kv["data"] ?? ""
            
            logger.info("  Result #\(index + 1): id=\(result.id), type=\(result.type), meta=\(meta), id=\(id), idx=\(idx), data=\(data)")
        }
    }
    
    /// Log error with context
    private func logError(_ error: Error, requestId: String, method: String, logger: Logger) {
        let mapped = ErrorMapper.mapGrpcError(error)
        logger.error("Request failed - request_id: \(requestId), method: \(method), error: \(mapped)")
    }
    
    /// Get the certificate base path from environment or default location
    private func getCertBasePath() -> String {
        if let path = ProcessInfo.processInfo.environment["CERT_BASE_PATH"] {
            return path
        }
        
        #if os(macOS)
            return "/var/hello_grpc/client_certs"
        #elseif os(Windows)
            return "D:\\garden\\var\\hello_grpc\\client_certs"
        #else
            return "/var/hello_grpc/client_certs"
        #endif
    }
    
    /// Get version information
    private func getVersion() -> String {
        return Utils.getVersion()
    }
}

@main
extension HelloClient {}
