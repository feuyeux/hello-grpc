/**
 * @file connection.cpp
 * @brief Implementation of connection management for gRPC client
 */

#include "connection.h"

#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <stdexcept>
#include <string>

#include "glog/logging.h"
#include "grpcpp/grpcpp.h"

#include "utils.h"

namespace hello
{

  std::string Connection::getFileContent(const char *path)
  {
    std::ifstream stream(path);
    if (!stream.is_open())
    {
      LOG(ERROR) << "Failed to open file: " << path;
      return "";
    }

    std::string contents;
    contents.assign((std::istreambuf_iterator<char>(stream)),
                    std::istreambuf_iterator<char>());
    stream.close();

    return contents;
  }

  std::shared_ptr<grpc::Channel> Connection::getChannel()
  {
    // Client resilience defaults shared by secure and insecure channels:
    // HTTP/2 keepalive pings plus transparent retries per gRPC A6
    // (https://github.com/grpc/proposal/blob/master/A6-client-retries.md).
    const auto applyResilienceArgs = [](grpc::ChannelArguments &args)
    {
      args.SetInt("grpc.keepalive_time_ms", 10000);
      args.SetInt("grpc.keepalive_timeout_ms", 1000);
      args.SetInt("grpc.keepalive_permit_without_calls", 1);
      args.SetInt("grpc.enable_retries", 1);
      // Enables gzip compression for outgoing client messages.
      args.SetCompressionAlgorithm(GRPC_COMPRESS_GZIP);
      args.SetString("grpc.service_config",
                     "{\"methodConfig\": [{"
                     "\"name\": [{\"service\": \"hello.LandingService\"}],"
                     "\"waitForReady\": true,"
                     "\"retryPolicy\": {"
                     "\"maxAttempts\": 4,"
                     "\"initialBackoff\": \"0.1s\","
                     "\"maxBackoff\": \"1s\","
                     "\"backoffMultiplier\": 2.0,"
                     "\"retryableStatusCodes\": [\"UNAVAILABLE\"]}}]}");
    };

    // Certificate paths for TLS. CERT_BASE_PATH (directory containing the
    // client certificates) takes precedence over the platform default.
#ifdef _WIN32
    std::string cert_base = "C:\\var\\hello_grpc\\client_certs";
#else
    std::string cert_base = "/var/hello_grpc/client_certs";
#endif
    if (const char *env_base = std::getenv("CERT_BASE_PATH"))
    {
      if (env_base[0] != '\0')
      {
        cert_base = env_base;
      }
    }
    const std::string cert_key = cert_base + "/private.key";
    const std::string cert_chain = cert_base + "/full_chain.pem";
    const std::string root_cert = cert_base + "/myssl_root.cer";
    const std::string server_name = "hello.grpc.io";

    const std::string &port = Utils::getBackendPort();
    const std::string target = Utils::getBackend() + ":" + port;
    const std::string &secure = Utils::getSecure();

    if (!secure.empty() && secure == "Y")
    {
      const bool missing_required =
          !std::filesystem::exists(root_cert) ||
          !std::filesystem::exists(cert_chain) ||
          !std::filesystem::exists(cert_key);

      std::string pem_root_certs;
      std::string pem_private_key;
      std::string pem_cert_chain;

      if (!missing_required)
      {
        pem_root_certs = Connection::getFileContent(root_cert.c_str());
        pem_private_key = Connection::getFileContent(cert_key.c_str());
        pem_cert_chain = Connection::getFileContent(cert_chain.c_str());
      }

      if (missing_required || pem_root_certs.empty() ||
          pem_private_key.empty() || pem_cert_chain.empty())
      {
        const std::string msg =
            "TLS certificate files missing or unreadable in " + cert_base +
            " (expected myssl_root.cer, full_chain.pem, private.key)";
        LOG(ERROR) << msg;
        const char *fallback = std::getenv("GRPC_HELLO_INSECURE_FALLBACK");
        if (fallback != nullptr && std::string(fallback) == "Y")
        {
          LOG(WARNING) << "GRPC_HELLO_INSECURE_FALLBACK=Y - falling back to insecure channel";
          grpc::ChannelArguments channel_args;
          applyResilienceArgs(channel_args);
          return grpc::CreateCustomChannel(target, grpc::InsecureChannelCredentials(),
                                           channel_args);
        }
        throw std::runtime_error(msg);
      }

      // Create secure channel with TLS
      grpc::SslCredentialsOptions ssl_opts;
      ssl_opts.pem_root_certs = pem_root_certs;
      ssl_opts.pem_private_key = pem_private_key;
      ssl_opts.pem_cert_chain = pem_cert_chain;

      grpc::ChannelArguments channel_args;
      channel_args.SetString("grpc.default_authority", server_name);
      applyResilienceArgs(channel_args);

      LOG(INFO) << "Connecting with TLS to " << target;
      return grpc::CreateCustomChannel(target, grpc::SslCredentials(ssl_opts),
                                       channel_args);
    }
    else
    {
      // Create insecure channel
      grpc::ChannelArguments channel_args;
      applyResilienceArgs(channel_args);
      LOG(INFO) << "Connecting without TLS to " << target;
      return grpc::CreateCustomChannel(target, grpc::InsecureChannelCredentials(),
                                       channel_args);
    }
  }

} // namespace hello
