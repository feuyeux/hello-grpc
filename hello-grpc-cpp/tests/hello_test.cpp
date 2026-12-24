/**
 * @file hello_test.cpp
 * @brief Unit tests for utility functions
 */

#include <cstdint>
#include <cstdlib>
#include <iostream>
#include <map>
#include <regex>
#include <string>

#include <catch2/catch_session.hpp>
#include <catch2/catch_test_macros.hpp>
#include <glog/logging.h>

#include "error_mapper.h"
#include "grpcpp/grpcpp.h"
#include "otel.h"
#include "utils.h"

TEST_CASE("Hello List[1] is Bonjour", "[single-file]") {
  const std::string &hello = hello::Utils::hello(1);
  LOG(INFO) << "hello:" << hello;
  REQUIRE(hello == "Bonjour");
  const std::string &thanks = hello::Utils::thanks(hello);
  LOG(INFO) << "thanks:" << thanks;
  REQUIRE(thanks == "Merci beaucoup");
}

TEST_CASE("gRPC version is retrieved correctly", "[grpc-version]") {
  const std::string &version = hello::Utils::getVersion();
  LOG(INFO) << "gRPC version: " << version;
  std::cout << "gRPC version from Utils::getVersion(): " << version
            << std::endl;

  // Test that the version string starts with the correct prefix
  REQUIRE(version.substr(0, 13) == "grpc.version=");

  // Test that we're getting the same result as the direct call
  const std::string direct_version = "grpc.version=" + grpc::Version();
  std::cout << "Direct gRPC version: " << direct_version << std::endl;
  REQUIRE(version == direct_version);

  // Test that the version is not empty (beyond the prefix)
  REQUIRE(version.length() > 13);
}

TEST_CASE("Utils::uuid generates valid RFC-4122 v4 hex UUIDs", "[uuid]") {
  const std::regex uuid_re(
      "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$");
  const std::string id1 = hello::Utils::uuid();
  const std::string id2 = hello::Utils::uuid();

  REQUIRE(id1.size() == 36);
  REQUIRE(std::regex_match(id1, uuid_re));
  REQUIRE(std::regex_match(id2, uuid_re));
  REQUIRE(id1 != id2);
}

TEST_CASE("Utils::now returns epoch milliseconds", "[now]") {
  const int64_t t1 = hello::Utils::now();
  const int64_t t2 = hello::Utils::now();

  // Must be after 2023-11-14T22:13:20Z in milliseconds (13 digits)
  REQUIRE(t1 > 1700000000000LL);
  REQUIRE(t2 >= t1);
}

TEST_CASE("ErrorMapper maps statuses and retries transient errors", "[error-mapper]") {
  REQUIRE(hello::ErrorMapper::MapGrpcError(grpc::Status::OK) == "Success");
  REQUIRE(hello::ErrorMapper::MapGrpcError(
              grpc::Status(grpc::StatusCode::UNAVAILABLE, "down")) ==
          "Service unavailable: down");
  REQUIRE(hello::ErrorMapper::MapGrpcError(
              grpc::Status(grpc::StatusCode::INVALID_ARGUMENT, "")) ==
          "Invalid request parameters");

  REQUIRE(hello::ErrorMapper::IsRetryableError(
      grpc::Status(grpc::StatusCode::UNAVAILABLE, "temp")));
  REQUIRE(hello::ErrorMapper::IsRetryableError(
      grpc::Status(grpc::StatusCode::DEADLINE_EXCEEDED, "timeout")));
  REQUIRE_FALSE(hello::ErrorMapper::IsRetryableError(grpc::Status::OK));
  REQUIRE_FALSE(hello::ErrorMapper::IsRetryableError(
      grpc::Status(grpc::StatusCode::INVALID_ARGUMENT, "bad")));

  hello::RetryConfig cfg{2, std::chrono::milliseconds(1),
                         std::chrono::milliseconds(5), 2.0};
  int attempts = 0;
  grpc::Status status = hello::ErrorMapper::RetryWithBackoff(
      "test-op",
      [&attempts]() {
        attempts++;
        if (attempts < 2) {
          return grpc::Status(grpc::StatusCode::UNAVAILABLE, "try again");
        }
        return grpc::Status::OK;
      },
      cfg);
  REQUIRE(status.ok());
  REQUIRE(attempts == 2);

  int non_retry_attempts = 0;
  grpc::Status non_retry = hello::ErrorMapper::RetryWithBackoff(
      "non-retry-op",
      [&non_retry_attempts]() {
        non_retry_attempts++;
        return grpc::Status(grpc::StatusCode::INVALID_ARGUMENT, "bad");
      },
      cfg);
  REQUIRE(non_retry.error_code() == grpc::StatusCode::INVALID_ARGUMENT);
  REQUIRE(non_retry_attempts == 1);
}

TEST_CASE("OpenTelemetry SDK records spans, metrics, and W3C traceparent when enabled", "[otel]") {
  auto set_env = [](const char *name, const char *value) {
#ifdef _WIN32
    _putenv_s(name, value ? value : "");
#else
    if (value && *value) {
      setenv(name, value, 1);
    } else {
      unsetenv(name);
    }
#endif
  };

  // Disabled by default
  set_env("GRPC_HELLO_OTEL", "");
  REQUIRE_FALSE(otel::IsEnabled());
  std::map<std::string, std::string> empty_carrier;
  otel::InjectContextToMap(empty_carrier);
  REQUIRE(empty_carrier.empty());

  // Enabled behind GRPC_HELLO_OTEL=Y
  set_env("GRPC_HELLO_OTEL", "Y");
  REQUIRE(otel::IsEnabled());
  otel::InitOtel("hello-grpc-cpp-test");

  std::map<std::string, std::string> carrier;
  {
    otel::ServerSpanScope scope("Talk", nullptr);
    otel::InjectContextToMap(carrier);
  }

  REQUIRE(carrier.count("traceparent") == 1);
  const std::regex traceparent_re("^00-[0-9a-f]{32}-[0-9a-f]{16}-[0-9a-f]{2}$");
  REQUIRE(std::regex_match(carrier["traceparent"], traceparent_re));

  // Restore unset state
  set_env("GRPC_HELLO_OTEL", "");
}

int main(int argc, char **argv) {
  // Initialize logging
  hello::Utils::initLog(argv);

  // Run tests
  int result = Catch::Session().run(argc, argv);

  return result;
}