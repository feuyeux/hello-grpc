import Foundation
import Logging

public protocol Connection {
    var host: String? { get }
    var port: Int? { get }
    var backendHost: String? { get }
    var backendPort: Int? { get }
    var hasBackend: Bool { get }
}

public class HelloConn: Connection {
    let logger = Logger(label: "HelloConn")
    public var host: String?
    public var backendHost: String?
    public var port: Int?
    public var backendPort: Int?

    public var hasBackend: Bool {
        guard let backendHost else { return false }
        return !backendHost.isEmpty
    }

    public init() {
        // Get backend configuration from environment
        if let envHost = ProcessInfo.processInfo.environment["GRPC_SERVER"], !envHost.isEmpty {
            // Convert "localhost" to "127.0.0.1" for Swift gRPC compatibility
            if envHost.lowercased() == "localhost" {
                host = "127.0.0.1"
                logger.info("GRPC_SERVER 设置为 localhost，转换为 127.0.0.1")
            } else {
                host = envHost
            }
        } else {
            // 检测是否为 docker 环境
            let dockerHost: String = {
                if let cgroup = try? String(contentsOfFile: "/proc/1/cgroup", encoding: .utf8),
                   cgroup.contains("docker") || cgroup.contains("containerd")
                {
                    return "0.0.0.0"
                }
                // 兼容 macOS 本地开发
                #if os(macOS)
                    return "127.0.0.1"
                #else
                    return "0.0.0.0"
                #endif
            }()
            host = dockerHost
            logger.info("GRPC_SERVER 未设置，自动使用默认 host: \(dockerHost)")
        }

        if let portStr = ProcessInfo.processInfo.environment["GRPC_SERVER_PORT"] {
            if let port0 = Int(portStr) {
                port = port0
            }
        } else {
            // Set default port when not specified in environment
            port = 9996
        }

        // Get backend configuration from environment
        if let envBackendHost = ProcessInfo.processInfo.environment["GRPC_HELLO_BACKEND"], !envBackendHost.isEmpty {
            // Convert "localhost" to "127.0.0.1" for Swift gRPC compatibility
            if envBackendHost.lowercased() == "localhost" {
                backendHost = "127.0.0.1"
            } else {
                backendHost = envBackendHost
            }
        }

        if let backendPortStr = ProcessInfo.processInfo.environment["GRPC_HELLO_BACKEND_PORT"] {
            if let port = Int(backendPortStr) {
                backendPort = port
            }
        }

        logger.info("Hello service port: \(port ?? 9996)")
        if let backendHost, !backendHost.isEmpty {
            logger.info("Backend configured: \(backendHost):\(backendPort ?? 9996)")
        }
    }
}
