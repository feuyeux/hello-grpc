#![allow(dead_code)]
#![allow(unused_variables)]

use std::env;
use std::error::Error;
use std::fs;
use std::future::Future;
use std::time::Duration;

use log::{error, info, warn};
use tonic::codec::CompressionEncoding;
use tonic::transport::{Certificate, Channel, ClientTlsConfig, Endpoint, Identity};
use tonic::{Code, Status};

use crate::common::etcd;
use crate::common::landing::landing_service_client::LandingServiceClient;
use crate::common::trans;

const DOMAIN_NAME: &str = "hello.grpc.io";
pub const CONFIG_PATH: &str = "config/log4rs.yml";

/// A6 client-retry parameters for hello.LandingService, mirroring the
/// grpc.service_config retryPolicy used by the other language clients:
/// https://github.com/grpc/proposal/blob/master/A6-client-retries.md
///
/// tonic (0.14.x) has no built-in service-config/retryPolicy support, so
/// this is applied at the application level around unary calls instead of
/// via channel configuration.
pub const RETRY_MAX_ATTEMPTS: u32 = 4;
pub const RETRY_INITIAL_BACKOFF: Duration = Duration::from_millis(100);
pub const RETRY_MAX_BACKOFF: Duration = Duration::from_secs(1);
pub const RETRY_BACKOFF_MULTIPLIER: f64 = 2.0;

/// Returns true when `code` matches the retryableStatusCodes used by the
/// shared A6 retry policy (`UNAVAILABLE` only).
fn is_retryable(code: Code) -> bool {
    code == Code::Unavailable
}

/// Runs `attempt` up to [`RETRY_MAX_ATTEMPTS`] times, retrying only on
/// `UNAVAILABLE` with exponential backoff (initial 0.1s, multiplier 2.0,
/// capped at 1s) — the same policy encoded in the other languages'
/// `retryPolicy` service config for `hello.LandingService`.
pub async fn call_with_retry<T, F, Fut>(method: &str, mut attempt: F) -> Result<T, Status>
where
    F: FnMut() -> Fut,
    Fut: Future<Output = Result<T, Status>>,
{
    let mut backoff = RETRY_INITIAL_BACKOFF;
    let mut last_err = None;
    for attempt_no in 1..=RETRY_MAX_ATTEMPTS {
        match attempt().await {
            Ok(value) => return Ok(value),
            Err(status) => {
                if attempt_no == RETRY_MAX_ATTEMPTS || !is_retryable(status.code()) {
                    last_err = Some(status);
                    break;
                }
                warn!(
                    "{} attempt {}/{} failed with {:?}, retrying in {:?}",
                    method,
                    attempt_no,
                    RETRY_MAX_ATTEMPTS,
                    status.code(),
                    backoff
                );
                tokio::time::sleep(backoff).await;
                backoff = std::cmp::min(
                    Duration::from_secs_f64(backoff.as_secs_f64() * RETRY_BACKOFF_MULTIPLIER),
                    RETRY_MAX_BACKOFF,
                );
                last_err = Some(status);
            }
        }
    }
    Err(last_err.unwrap_or_else(|| Status::unavailable("retry loop exhausted")))
}

/// HTTP/2 keepalive settings shared by secure and insecure channels.
fn with_keepalive(endpoint: Endpoint) -> Endpoint {
    endpoint
        .http2_keep_alive_interval(Duration::from_secs(10))
        .keep_alive_timeout(Duration::from_secs(1))
        .keep_alive_while_idle(true)
}

async fn connect_to_target(
    raw_target: &str,
    is_tls: bool,
) -> Result<LandingServiceClient<Channel>, Box<dyn Error + Send + Sync>> {
    let authority = raw_target
        .strip_prefix("https://")
        .or_else(|| raw_target.strip_prefix("http://"))
        .unwrap_or(raw_target);

    if is_tls {
        let address = format!("https://{}", authority);

        // Load certificates at runtime. Resolution order: CERT_BASE_PATH env
        // var, then the platform default. Fail fast when TLS is requested
        // unless GRPC_HELLO_INSECURE_FALLBACK=Y is explicitly set.
        let tls_result: Result<Channel, Box<dyn Error + Send + Sync>> = async {
            let cert = fs::read(trans::client_cert_chain()).map_err(|e| {
                format!(
                    "GRPC_HELLO_SECURE=Y but failed to read client cert chain {:?}: {}",
                    trans::client_cert_chain(),
                    e
                )
            })?;
            let key = fs::read(trans::client_cert_key()).map_err(|e| {
                format!(
                    "GRPC_HELLO_SECURE=Y but failed to read client key {:?}: {}",
                    trans::client_cert_key(),
                    e
                )
            })?;
            let ca = fs::read(trans::client_root_cert()).map_err(|e| {
                format!(
                    "GRPC_HELLO_SECURE=Y but failed to read root cert {:?}: {}",
                    trans::client_root_cert(),
                    e
                )
            })?;

            let identity_cert = Identity::from_pem(cert, key);
            let ca = Certificate::from_pem(ca);
            let tls = ClientTlsConfig::new()
                .domain_name(DOMAIN_NAME)
                .identity(identity_cert)
                .ca_certificate(ca);

            let endpoint = Endpoint::from_shared(address.clone())?;
            let channel_builder = with_keepalive(endpoint.tls_config(tls)?);
            let channel = channel_builder.connect().await?;
            Ok(channel)
        }
        .await;

        match tls_result {
            Ok(channel) => {
                info!("Connect with TLS ({})", address);
                return Ok(LandingServiceClient::new(channel)
                    .send_compressed(CompressionEncoding::Gzip)
                    .accept_compressed(CompressionEncoding::Gzip));
            }
            Err(err) => {
                error!("Failed to establish TLS connection to {}: {}", address, err);
                let allow_fallback =
                    env::var("GRPC_HELLO_INSECURE_FALLBACK").is_ok_and(|v| v == "Y");
                if !allow_fallback {
                    return Err(format!(
                        "TLS connection failed (set GRPC_HELLO_INSECURE_FALLBACK=Y to explicitly allow insecure fallback): {}",
                        err
                    )
                    .into());
                }
                warn!("GRPC_HELLO_INSECURE_FALLBACK=Y - falling back to insecure connection");
            }
        }
    }

    let address = format!("http://{}", authority);
    info!("Connect with insecure address: {}", address);
    let endpoint = Endpoint::from_shared(address)?;
    let channel = with_keepalive(endpoint).connect().await?;
    Ok(LandingServiceClient::new(channel)
        .send_compressed(CompressionEncoding::Gzip)
        .accept_compressed(CompressionEncoding::Gzip))
}

pub async fn build_client() -> Result<LandingServiceClient<Channel>, Box<dyn Error + Send + Sync>> {
    let is_tls = env::var("GRPC_HELLO_SECURE").is_ok_and(|v| v == "Y");

    // Check etcd service discovery first
    if etcd::is_etcd_discovery() {
        let resolved = etcd::resolve_from_etcd().await.map_err(|e| {
            error!("etcd discovery enabled but resolution failed: {}", e);
            format!(
                "GRPC_HELLO_DISCOVERY=etcd but no service instance found: {}",
                e
            )
        })?;
        info!("Resolved service via etcd: {}", resolved);
        return connect_to_target(&resolved, is_tls).await;
    }

    let target = format!("{}:{}", grpc_backend_host(), grpc_backend_port());
    connect_to_target(&target, is_tls).await
}

fn grpc_server() -> String {
    // Default to IPv4 "localhost" rather than "[::1]" so that this client
    // interoperates with TS / Java / Go servers, which default to binding
    // `0.0.0.0` / `127.0.0.1`. A pure-IPv6 target here would hit
    // `ConnectionRefused` when the server only listens on IPv4. Override with
    // `GRPC_SERVER=<host>` if you need to point at an explicit address.
    env::var("GRPC_SERVER").unwrap_or_else(|_| "localhost".to_string())
}

pub fn has_backend() -> bool {
    env::var("GRPC_HELLO_BACKEND").is_ok_and(|val| !val.is_empty())
}

#[inline]
pub fn grpc_backend_host() -> String {
    env::var("GRPC_HELLO_BACKEND").unwrap_or_else(|_| grpc_server())
}

#[inline]
fn grpc_backend_port() -> String {
    env::var("GRPC_HELLO_BACKEND_PORT")
        .or_else(|_| env::var("GRPC_SERVER_PORT"))
        .unwrap_or_else(|_| "9996".to_string())
}
