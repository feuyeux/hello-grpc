using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Net.Http;
using System.Net.Security;
using System.Runtime.InteropServices;
using System.Security.Cryptography.X509Certificates;
using Grpc.Core;
using Grpc.Net.Client;
using Grpc.Net.Client.Configuration;
using Grpc.Net.Compression;
using log4net;

namespace Common
{
    /// <summary>
    /// Manages gRPC channel connections with support for both secure (TLS) and insecure connections.
    /// </summary>
    public static class Connection
    {
        private static readonly ILog Log = LogManager.GetLogger(typeof(Connection));
        private const string ServerName = "hello.grpc.io";

        private static string GetCertBasePath()
        {
            // Get custom base path from environment variable if set
            var basePath = Environment.GetEnvironmentVariable("CERT_BASE_PATH");
            if (!string.IsNullOrEmpty(basePath))
            {
                return basePath;
            }

            // Use platform-specific default paths
            if (RuntimeInformation.IsOSPlatform(OSPlatform.Windows))
            {
                return @"d:\garden\var\hello_grpc\client_certs";
            }
            else if (RuntimeInformation.IsOSPlatform(OSPlatform.OSX))
            {
                return "/var/hello_grpc/client_certs";
            }
            else // Linux and others
            {
                return "/var/hello_grpc/client_certs";
            }
        }

        /// <summary>
        /// Retry service config for hello.LandingService following gRPC A6 client retries
        /// (https://github.com/grpc/proposal/blob/master/A6-client-retries.md).
        /// </summary>
        private static ServiceConfig BuildRetryServiceConfig()
        {
            return new ServiceConfig
            {
                MethodConfigs =
                {
                    new MethodConfig
                    {
                        Names = { new MethodName { Service = "hello.LandingService" } },
                        RetryPolicy = new RetryPolicy
                        {
                            MaxAttempts = 4,
                            InitialBackoff = TimeSpan.FromMilliseconds(100),
                            MaxBackoff = TimeSpan.FromSeconds(1),
                            BackoffMultiplier = 2,
                            RetryableStatusCodes = { StatusCode.Unavailable }
                        }
                    }
                }
            };
        }

        /// <summary>
        /// Applies HTTP/2 keepalive ping settings shared by secure and insecure channels.
        /// </summary>
        private static void ConfigureKeepalive(SocketsHttpHandler handler)
        {
            handler.KeepAlivePingDelay = TimeSpan.FromSeconds(10);
            handler.KeepAlivePingTimeout = TimeSpan.FromSeconds(1);
            handler.KeepAlivePingPolicy = HttpKeepAlivePingPolicy.Always;
            handler.EnableMultipleHttp2Connections = true;
        }

        /// <summary>
        /// Creates and returns a gRPC channel configured based on environment variables.
        /// Supports both secure (TLS) and insecure connections.
        /// </summary>
        /// <returns>A configured GrpcChannel</returns>
        public static GrpcChannel GetChannel()
        {
            string endpoint;

            // Check etcd service discovery first
            if (EtcdDiscovery.IsEtcdDiscovery())
            {
                var resolved = EtcdDiscovery.ResolveFromEtcdAsync().GetAwaiter().GetResult();
                if (resolved == null)
                    throw new InvalidOperationException("GRPC_HELLO_DISCOVERY=etcd but no service instance found in etcd");
                Log.Info($"Resolved service via etcd: {resolved}");
                endpoint = resolved;
            }
            else
            {
                var backPort = Environment.GetEnvironmentVariable("GRPC_HELLO_BACKEND_PORT");
                var port = string.IsNullOrWhiteSpace(backPort) ? GetGrcServerPort() : backPort;
                var backServer = Environment.GetEnvironmentVariable("GRPC_HELLO_BACKEND");
                var connectTo = string.IsNullOrWhiteSpace(backServer) ? GetGrcServerHost() : backServer;
                endpoint = connectTo + ":" + port;
            }

            var tls = Environment.GetEnvironmentVariable("GRPC_HELLO_SECURE");

            if (tls is "Y")
            {
                Log.Info($"Connect with TLS({endpoint})");

                var certBasePath = GetCertBasePath();
                var certPath = Path.Combine(certBasePath, "cert.pem");
                var certKeyPath = Path.Combine(certBasePath, "private.pkcs8.key");
                var rootCertPath = Path.Combine(certBasePath, "myssl_root.cer");
                var serverName = Environment.GetEnvironmentVariable("TLS_SERVER_NAME");
                if (string.IsNullOrWhiteSpace(serverName))
                {
                    serverName = ServerName;
                }

                try
                {
                    if (!File.Exists(rootCertPath))
                    {
                        throw new FileNotFoundException($"Root certificate file not found: {rootCertPath}", rootCertPath);
                    }

                    var rootCert = X509CertificateLoader.LoadCertificateFromFile(rootCertPath);
                    Log.Info($"Loaded root certificate from: {rootCertPath}");

                    var handler = new SocketsHttpHandler
                    {
                        SslOptions = new SslClientAuthenticationOptions
                        {
                            TargetHost = serverName,
                            RemoteCertificateValidationCallback = (sender, certificate, chain, errors) =>
                            {
                                if (certificate == null)
                                {
                                    return false;
                                }
                                if (errors == SslPolicyErrors.None)
                                {
                                    return true;
                                }
                                if ((errors & (SslPolicyErrors.RemoteCertificateNotAvailable | SslPolicyErrors.RemoteCertificateNameMismatch)) != 0)
                                {
                                    return false;
                                }

                                using var customChain = new X509Chain();
                                customChain.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
                                customChain.ChainPolicy.TrustMode = X509ChainTrustMode.CustomRootTrust;
                                customChain.ChainPolicy.CustomTrustStore.Add(rootCert);
                                if (chain != null)
                                {
                                    foreach (var element in chain.ChainElements)
                                    {
                                        customChain.ChainPolicy.ExtraStore.Add(element.Certificate);
                                    }
                                }

                                var serverCert = certificate as X509Certificate2 ?? new X509Certificate2(certificate);
                                return customChain.Build(serverCert);
                            }
                        }
                    };
                    ConfigureKeepalive(handler);

                    // Add client certificate for mTLS if required or available
                    var requireClientCert = Environment.GetEnvironmentVariable("GRPC_HELLO_REQUIRE_CLIENT_CERT") == "Y";
                    var fallbackKeyPath = Path.Combine(certBasePath, "private.key");
                    var resolvedKeyPath = File.Exists(certKeyPath) ? certKeyPath : fallbackKeyPath;

                    if (requireClientCert)
                    {
                        if (!File.Exists(certPath) || !File.Exists(resolvedKeyPath))
                        {
                            throw new FileNotFoundException(
                                $"Client certificate material not found for mTLS in {certBasePath}");
                        }
                        var clientCert = X509Certificate2.CreateFromPemFile(certPath, resolvedKeyPath);
                        handler.SslOptions.ClientCertificates = new X509CertificateCollection { clientCert };
                        Log.Info("Client certificate loaded successfully for mTLS");
                    }
                    else if (File.Exists(certPath) && File.Exists(resolvedKeyPath))
                    {
                        try
                        {
                            var clientCert = X509Certificate2.CreateFromPemFile(certPath, resolvedKeyPath);
                            handler.SslOptions.ClientCertificates = new X509CertificateCollection { clientCert };
                            Log.Info("Client certificate loaded successfully");
                        }
                        catch (Exception ex)
                        {
                            Log.Warn($"Failed to load optional client certificate: {ex.Message}");
                        }
                    }

                    var channelOptions = new GrpcChannelOptions
                    {
                        HttpHandler = handler,
                        ServiceConfig = BuildRetryServiceConfig(),
                        // Enables gzip compression for outgoing/incoming messages.
                        CompressionProviders = new List<ICompressionProvider>
                        {
                            new GzipCompressionProvider(CompressionLevel.Fastest)
                        }
                    };

                    return GrpcChannel.ForAddress($"https://{endpoint}", channelOptions);
                }
                catch (Exception ex)
                {
                    if (Environment.GetEnvironmentVariable("GRPC_HELLO_INSECURE_FALLBACK") == "Y")
                    {
                        Log.Warn($"TLS configuration failed: {ex.Message}. GRPC_HELLO_INSECURE_FALLBACK=Y - falling back to insecure.");
                    }
                    else
                    {
                        Log.Error($"TLS configuration failed: {ex.Message}. Set GRPC_HELLO_INSECURE_FALLBACK=Y to explicitly allow an insecure connection.");
                        throw;
                    }
                }
            }

            Log.Info($"Connect with InSecure({endpoint})");
            var insecureHandler = new SocketsHttpHandler();
            ConfigureKeepalive(insecureHandler);
            return GrpcChannel.ForAddress($"http://{endpoint}", new GrpcChannelOptions
            {
                HttpHandler = insecureHandler,
                ServiceConfig = BuildRetryServiceConfig(),
                // Enables gzip compression for outgoing/incoming messages.
                CompressionProviders = new List<ICompressionProvider>
                {
                    new GzipCompressionProvider(CompressionLevel.Fastest)
                }
            });
        }

        /// <summary>
        /// Gets the gRPC server host from environment variable or returns default.
        /// </summary>
        /// <returns>Server host address</returns>
        private static string GetGrcServerHost()
        {
            var server = Environment.GetEnvironmentVariable("GRPC_SERVER");
            return server ?? "localhost";
        }

        /// <summary>
        /// Gets the gRPC server port from environment variable or returns default.
        /// </summary>
        /// <returns>Server port number</returns>
        public static string GetGrcServerPort()
        {
            var server = Environment.GetEnvironmentVariable("GRPC_SERVER_PORT");
            return server ?? "9996";
        }
    }
}