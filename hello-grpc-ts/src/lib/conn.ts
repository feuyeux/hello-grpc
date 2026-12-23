import * as grpc from '@grpc/grpc-js';
import {createLogger, format, transports} from "winston";
import * as fs from "fs";
import * as path from "path";
import * as os from "os";
import {LandingServiceClient} from "../proto/landing_grpc_pb";
import { isEtcdDiscovery, resolveFromEtcd } from "./etcd_discovery";
import { createClientCredentials } from "./tls";

// 定义默认端口
export const port = "9996";

/**
 * Client resilience defaults shared by secure and insecure channels:
 * HTTP/2 keepalive pings plus transparent retries per gRPC A6
 * (https://github.com/grpc/proposal/blob/master/A6-client-retries.md).
 */
export const RESILIENCE_OPTIONS: Record<string, string | number> = {
  "grpc.keepalive_time_ms": 120000,
  "grpc.keepalive_timeout_ms": 20000,
  "grpc.keepalive_permit_without_calls": 1,
  "grpc.http2.min_time_between_pings_ms": 120000,
  "grpc.http2.max_pings_without_data": 0,
  "grpc.enable_retries": 1,
  // Enables gzip compression of outgoing messages on this channel.
  "grpc.default_compression_algorithm": 2,
  "grpc.service_config": JSON.stringify({
    methodConfig: [{
      name: [{ service: "hello.LandingService" }],
      waitForReady: true,
      retryPolicy: {
        maxAttempts: 4,
        initialBackoff: "0.1s",
        maxBackoff: "1s",
        backoffMultiplier: 2,
        retryableStatusCodes: ["UNAVAILABLE"]
      }
    }]
  })
};

// 确保日志目录存在
try {
  fs.mkdirSync('log', { recursive: true });
} catch (e) {
  // 目录已存在或无法创建
}

// 创建自定义日志格式
const consoleFormat = format.printf(({ timestamp, message }) => {
  return `${timestamp} ${message}`;
});

const fileFormat = format.printf(({ timestamp, level, message }) => {
  return `${timestamp} [${process.pid}] ${level.toUpperCase()} Server - ${message}`;
});

export const logger = createLogger({
  level: 'info',
  format: format.combine(
    format.splat(),
    format.timestamp({
      format: 'YYYY-MM-DD HH:mm:ss,SSS'
    }),
    fileFormat
  ),
  transports: [
    // 控制台输出
    new transports.Console({
      format: format.combine(
        format.colorize(),
        format.timestamp({
          format: 'HH:mm:ss.SSS'
        }),
        consoleFormat
      )
    }),
    // 文件输出
    new transports.File({
      filename: path.join('log', 'hello-grpc.log'),
      maxsize: 19500 * 1024,
      maxFiles: 5
    })
  ]
});

/**
 * Gets the gRPC server host from environment or defaults to localhost
 */
export function grpcServerHost(): string {
  const server = process.env.GRPC_SERVER;
  return typeof server !== 'undefined' && server !== null ? server : "localhost";
}

/**
 * Gets the gRPC server port from environment or defaults to 9996
 */
export function getServerPort(): string {
  const serverPort = process.env.GRPC_SERVER_PORT;
  return typeof serverPort !== 'undefined' && serverPort !== null ? serverPort : "9996";
}

/**
 * Creates a gRPC client with proper connection settings
 * @returns {LandingServiceClient} The configured gRPC client
 */
export async function createClient(): Promise<LandingServiceClient> {
  // Determine server to connect to
  let connectTo: string;
  let port: string;

  if (isEtcdDiscovery()) {
    const resolved = await resolveFromEtcd();
    if (!resolved) {
      throw new Error("GRPC_HELLO_DISCOVERY=etcd but no service instance found in etcd");
    }
    logger.info("Resolved service via etcd: %s", resolved);
    const parts = resolved.split(':');
    connectTo = parts[0];
    port = parts[1] || getServerPort();
  } else {
    const backend = process.env.GRPC_HELLO_BACKEND;
    connectTo = backend && backend.trim() ? backend : grpcServerHost();
    const backPort = process.env.GRPC_HELLO_BACKEND_PORT;
    if (backPort && backPort.trim()) {
      port = backPort;
    } else {
      port = getServerPort();
    }
  }

  const address = `${connectTo}:${port}`;
  const secure = process.env.GRPC_HELLO_SECURE;

  if (secure === "Y") {
    try {
      logger.info("Connect With TLS to %s", address);
      const { credentials, options } = createClientCredentials();
      logger.info("TLS credentials created successfully");
      return new LandingServiceClient(address, credentials, options);
    } catch (error: unknown) {
      if (process.env.GRPC_HELLO_INSECURE_FALLBACK === "Y") {
        logger.error("TLS connection failed: %s. GRPC_HELLO_INSECURE_FALLBACK=Y - falling back to insecure.",
                   error instanceof Error ? error.message : String(error));
        return new LandingServiceClient(address, grpc.credentials.createInsecure(), RESILIENCE_OPTIONS);
      }
      logger.error("TLS connection failed: %s. Set GRPC_HELLO_INSECURE_FALLBACK=Y to explicitly allow an insecure connection.",
                 error instanceof Error ? error.message : String(error));
      throw error;
    }
  } else {
    logger.info("Connect With InSecure to %s", address);
    return new LandingServiceClient(address, grpc.credentials.createInsecure(), RESILIENCE_OPTIONS);
  }
}