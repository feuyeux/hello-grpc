use crate::proto::hello::{
    landing_service_client::LandingServiceClient, TalkRequest, TalkResponse,
};
use rand::Rng;
use std::path::PathBuf;
use std::time::Duration;
use thiserror::Error;
use tokio::sync::mpsc;
use tokio::time::timeout;
use tokio_stream::wrappers::ReceiverStream;
use tonic::codec::CompressionEncoding;
use tonic::transport::{Certificate, Channel, ClientTlsConfig, Endpoint, Identity};
use tonic::Request;

pub const DEFAULT_HOST: &str = "localhost";
pub const DEFAULT_PORT: u16 = 9996;
pub const DEFAULT_TIMEOUT_SECS: u64 = 15;
pub const DEFAULT_TLS_DOMAIN: &str = "hello.grpc.io";
pub const CLIENT_META: &str = "DIOXUS";

#[derive(Error, Debug)]
pub enum GrpcError {
    #[error("Connection error: {0}")]
    Connection(#[from] tonic::transport::Error),

    #[error("gRPC status error: {0}")]
    Status(#[from] tonic::Status),

    #[error("Request timed out: {0}")]
    Timeout(String),

    #[error("Configuration error: {0}")]
    Config(String),

    #[error("TLS certificate error: {0}")]
    Tls(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ConnectionSettings {
    pub host: String,
    pub port: u16,
    pub use_tls: bool,
    pub tls_domain: String,
    pub cert_base_path: String,
    pub timeout_seconds: u64,
}

impl Default for ConnectionSettings {
    fn default() -> Self {
        let host = std::env::var("GRPC_SERVER").unwrap_or_else(|_| DEFAULT_HOST.to_string());
        let port = std::env::var("GRPC_SERVER_PORT")
            .ok()
            .and_then(|v| v.parse::<u16>().ok())
            .filter(|&p| p > 0)
            .unwrap_or(DEFAULT_PORT);
        let use_tls = std::env::var("GRPC_HELLO_SECURE").as_deref() == Ok("Y");
        let tls_domain =
            std::env::var("TLS_SERVER_NAME").unwrap_or_else(|_| DEFAULT_TLS_DOMAIN.to_string());
        let cert_base_path = std::env::var("CERT_BASE_PATH").unwrap_or_default();

        Self {
            host,
            port,
            use_tls,
            tls_domain,
            cert_base_path,
            timeout_seconds: DEFAULT_TIMEOUT_SECS,
        }
    }
}

impl ConnectionSettings {
    pub fn validate(&self) -> Result<(), GrpcError> {
        if self.host.trim().is_empty() {
            return Err(GrpcError::Config("Server host cannot be empty".to_string()));
        }
        if self.port == 0 {
            return Err(GrpcError::Config("Port must be between 1 and 65535".to_string()));
        }
        if self.timeout_seconds == 0 {
            return Err(GrpcError::Config("Timeout must be greater than 0 seconds".to_string()));
        }
        Ok(())
    }

    pub fn endpoint_url(&self) -> String {
        let scheme = if self.use_tls { "https" } else { "http" };
        format!("{}://{}:{}", scheme, self.host.trim(), self.port)
    }

    fn effective_cert_dir(&self) -> PathBuf {
        if !self.cert_base_path.trim().is_empty() {
            return PathBuf::from(self.cert_base_path.trim());
        }
        if cfg!(windows) {
            PathBuf::from(r"C:\var\hello_grpc\client_certs")
        } else {
            PathBuf::from("/var/hello_grpc/client_certs")
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RpcKind {
    Unary,
    ServerStreaming,
    ClientStreaming,
    BidirectionalStreaming,
}

impl RpcKind {
    pub fn label(self) -> &'static str {
        match self {
            RpcKind::Unary => "Unary (Talk)",
            RpcKind::ServerStreaming => "Server Streaming (TalkOneAnswerMore)",
            RpcKind::ClientStreaming => "Client Streaming (TalkMoreAnswerOne)",
            RpcKind::BidirectionalStreaming => "Bidirectional (TalkBidirectional)",
        }
    }
}

/// Generate a valid language index in `"0".."5"` matching `proto/landing.proto`.
pub fn random_language_index() -> String {
    let mut rng = rand::rng();
    rng.random_range(0..=5).to_string()
}

/// Build a comma-separated list of 3 valid language indices for server streaming.
pub fn random_language_batch() -> String {
    format!(
        "{},{},{}",
        random_language_index(),
        random_language_index(),
        random_language_index()
    )
}

/// Format a `TalkResponse` into a human-readable single-line summary.
pub fn format_talk_response(response: &TalkResponse) -> String {
    if response.results.is_empty() {
        return format!("status={} (empty results)", response.status);
    }
    let items: Vec<String> = response
        .results
        .iter()
        .map(|r| {
            let idx = r.kv.get("idx").map(String::as_str).unwrap_or("-");
            let data = r.kv.get("data").map(String::as_str).unwrap_or("-");
            let meta = r.kv.get("meta").map(String::as_str).unwrap_or("-");
            format!("[{}] {} (meta={}, id={})", idx, data, meta, r.id)
        })
        .collect();
    format!("status={} | {}", response.status, items.join(" ; "))
}

pub struct GrpcClient {
    client: LandingServiceClient<Channel>,
    timeout_duration: Duration,
}

impl GrpcClient {
    /// Connect to the gRPC server using the given settings.
    /// When `use_tls` is true, missing/invalid certificates fail fast.
    pub async fn connect(settings: &ConnectionSettings) -> Result<Self, GrpcError> {
        settings.validate()?;
        #[allow(deprecated)]
        let _ = rustls::crypto::ring::default_provider().install_default();

        let timeout_duration = Duration::from_secs(settings.timeout_seconds);
        let mut endpoint = Endpoint::from_shared(settings.endpoint_url())?
            .timeout(timeout_duration)
            .connect_timeout(Duration::from_secs(10))
            .http2_keep_alive_interval(Duration::from_secs(30))
            .keep_alive_timeout(Duration::from_secs(10))
            .tcp_keepalive(Some(Duration::from_secs(30)));

        if settings.use_tls {
            let cert_dir = settings.effective_cert_dir();
            let ca_path = cert_dir.join("myssl_root.cer");
            let ca_pem = tokio::fs::read(&ca_path).await.map_err(|e| {
                GrpcError::Tls(format!(
                    "Failed to read CA certificate {}: {}",
                    ca_path.display(),
                    e
                ))
            })?;

            let domain = if settings.tls_domain.trim().is_empty() {
                settings.host.trim()
            } else {
                settings.tls_domain.trim()
            };

            let mut tls_config = ClientTlsConfig::new()
                .domain_name(domain)
                .ca_certificate(Certificate::from_pem(ca_pem));

            // Attach client identity when both full_chain.pem and private.key exist (mTLS).
            let cert_path = cert_dir.join("full_chain.pem");
            let key_path = cert_dir.join("private.key");
            if cert_path.exists() && key_path.exists() {
                let cert_pem = tokio::fs::read(&cert_path).await.map_err(|e| {
                    GrpcError::Tls(format!(
                        "Failed to read client cert {}: {}",
                        cert_path.display(),
                        e
                    ))
                })?;
                let key_pem = tokio::fs::read(&key_path).await.map_err(|e| {
                    GrpcError::Tls(format!(
                        "Failed to read client key {}: {}",
                        key_path.display(),
                        e
                    ))
                })?;
                tls_config = tls_config.identity(Identity::from_pem(cert_pem, key_pem));
            }

            endpoint = endpoint.tls_config(tls_config)?;
        }

        let channel = timeout(Duration::from_secs(10), endpoint.connect())
            .await
            .map_err(|_| GrpcError::Timeout("Connection timed out".to_string()))??;

        let client = LandingServiceClient::new(channel)
            .send_compressed(CompressionEncoding::Gzip)
            .accept_compressed(CompressionEncoding::Gzip);

        Ok(Self {
            client,
            timeout_duration,
        })
    }

    pub async fn unary_call(&mut self, data: String) -> Result<TalkResponse, GrpcError> {
        let req = Request::new(TalkRequest {
            data,
            meta: CLIENT_META.to_string(),
        });
        let resp = timeout(self.timeout_duration, self.client.talk(req))
            .await
            .map_err(|_| GrpcError::Timeout("Unary RPC timed out".to_string()))??;
        Ok(resp.into_inner())
    }

    pub async fn server_streaming_call(
        &mut self,
        data: String,
    ) -> Result<Vec<TalkResponse>, GrpcError> {
        let req = Request::new(TalkRequest {
            data,
            meta: CLIENT_META.to_string(),
        });
        let resp = timeout(
            self.timeout_duration,
            self.client.talk_one_answer_more(req),
        )
        .await
        .map_err(|_| GrpcError::Timeout("Server streaming RPC timed out".to_string()))??;

        let mut stream = resp.into_inner();
        let mut responses = Vec::new();
        while let Some(msg) = timeout(self.timeout_duration, stream.message())
            .await
            .map_err(|_| GrpcError::Timeout("Server stream receive timed out".to_string()))??
        {
            responses.push(msg);
        }
        Ok(responses)
    }

    pub async fn client_streaming_call(
        &mut self,
        items: Vec<String>,
    ) -> Result<TalkResponse, GrpcError> {
        let (tx, rx) = mpsc::channel(16);
        tokio::spawn(async move {
            for data in items {
                let req = TalkRequest {
                    data,
                    meta: CLIENT_META.to_string(),
                };
                if tx.send(req).await.is_err() {
                    break;
                }
            }
        });

        let req = Request::new(ReceiverStream::new(rx));
        let resp = timeout(
            self.timeout_duration,
            self.client.talk_more_answer_one(req),
        )
        .await
        .map_err(|_| GrpcError::Timeout("Client streaming RPC timed out".to_string()))??;
        Ok(resp.into_inner())
    }

    pub async fn bidirectional_streaming_call(
        &mut self,
        items: Vec<String>,
    ) -> Result<Vec<TalkResponse>, GrpcError> {
        let (tx, rx) = mpsc::channel(16);
        tokio::spawn(async move {
            for data in items {
                let req = TalkRequest {
                    data,
                    meta: CLIENT_META.to_string(),
                };
                if tx.send(req).await.is_err() {
                    break;
                }
            }
        });

        let req = Request::new(ReceiverStream::new(rx));
        let resp = timeout(self.timeout_duration, self.client.talk_bidirectional(req))
            .await
            .map_err(|_| GrpcError::Timeout("Bidirectional streaming RPC timed out".to_string()))??;

        let mut stream = resp.into_inner();
        let mut responses = Vec::new();
        while let Some(msg) = timeout(self.timeout_duration, stream.message())
            .await
            .map_err(|_| GrpcError::Timeout("Bidirectional stream receive timed out".to_string()))??
        {
            responses.push(msg);
        }
        Ok(responses)
    }
}

/// Convert a `GrpcError` into a clean display message for the desktop UI.
pub fn format_error(err: &GrpcError) -> String {
    match err {
        GrpcError::Status(s) => format!("gRPC {:?}: {}", s.code(), s.message()),
        other => other.to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::proto::hello::{
        landing_service_server::{LandingService, LandingServiceServer},
        ResultType, TalkResult,
    };
    use std::collections::HashMap;
    use tokio::net::TcpListener;
    use tokio_stream::wrappers::TcpListenerStream;
    use tonic::transport::Server;
    use tonic::{Response, Status, Streaming};

    struct MockLandingService;

    impl MockLandingService {
        fn build_response(data: &str) -> Result<TalkResponse, Status> {
            let idx: usize = data
                .parse()
                .map_err(|_| Status::invalid_argument(format!("invalid index: {}", data)))?;
            if idx > 5 {
                return Err(Status::invalid_argument("index out of range"));
            }
            let mut kv = HashMap::new();
            kv.insert("idx".to_string(), idx.to_string());
            kv.insert("data".to_string(), format!("Hello-{},Thanks-{}", idx, idx));
            kv.insert("meta".to_string(), "MOCK".to_string());
            Ok(TalkResponse {
                status: 200,
                results: vec![TalkResult {
                    id: 1_700_000_000_000,
                    r#type: ResultType::Ok as i32,
                    kv,
                }],
            })
        }
    }

    #[tonic::async_trait]
    impl LandingService for MockLandingService {
        type TalkOneAnswerMoreStream = ReceiverStream<Result<TalkResponse, Status>>;
        type TalkBidirectionalStream = ReceiverStream<Result<TalkResponse, Status>>;

        async fn talk(
            &self,
            request: Request<TalkRequest>,
        ) -> Result<Response<TalkResponse>, Status> {
            Ok(Response::new(Self::build_response(
                &request.into_inner().data,
            )?))
        }

        async fn talk_one_answer_more(
            &self,
            request: Request<TalkRequest>,
        ) -> Result<Response<Self::TalkOneAnswerMoreStream>, Status> {
            let data = request.into_inner().data;
            let mut responses = Vec::new();
            for part in data.split(',') {
                responses.push(Self::build_response(part.trim())?);
            }
            let (tx, rx) = mpsc::channel(8);
            tokio::spawn(async move {
                for resp in responses {
                    if tx.send(Ok(resp)).await.is_err() {
                        break;
                    }
                }
            });
            Ok(Response::new(ReceiverStream::new(rx)))
        }

        async fn talk_more_answer_one(
            &self,
            request: Request<Streaming<TalkRequest>>,
        ) -> Result<Response<TalkResponse>, Status> {
            let mut stream = request.into_inner();
            let mut results = Vec::new();
            while let Some(req) = stream.message().await? {
                let mut r = Self::build_response(&req.data)?;
                results.append(&mut r.results);
            }
            Ok(Response::new(TalkResponse {
                status: 200,
                results,
            }))
        }

        async fn talk_bidirectional(
            &self,
            request: Request<Streaming<TalkRequest>>,
        ) -> Result<Response<Self::TalkBidirectionalStream>, Status> {
            let mut stream = request.into_inner();
            let (tx, rx) = mpsc::channel(8);
            tokio::spawn(async move {
                while let Ok(Some(req)) = stream.message().await {
                    let item = Self::build_response(&req.data);
                    if tx.send(item).await.is_err() {
                        break;
                    }
                }
            });
            Ok(Response::new(ReceiverStream::new(rx)))
        }
    }

    async fn spawn_mock_server() -> (u16, tokio::sync::oneshot::Sender<()>) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let incoming = TcpListenerStream::new(listener);
        let (shutdown_tx, shutdown_rx) = tokio::sync::oneshot::channel::<()>();

        tokio::spawn(async move {
            let svc = LandingServiceServer::new(MockLandingService)
                .accept_compressed(CompressionEncoding::Gzip)
                .send_compressed(CompressionEncoding::Gzip);
            let _ = Server::builder()
                .add_service(svc)
                .serve_with_incoming_shutdown(incoming, async {
                    let _ = shutdown_rx.await;
                })
                .await;
        });

        (port, shutdown_tx)
    }

    #[test]
    fn settings_validation_and_urls() {
        let mut s = ConnectionSettings::default();
        s.host = "127.0.0.1".to_string();
        s.port = 9996;
        s.use_tls = false;
        assert!(s.validate().is_ok());
        assert_eq!(s.endpoint_url(), "http://127.0.0.1:9996");

        s.use_tls = true;
        assert_eq!(s.endpoint_url(), "https://127.0.0.1:9996");

        s.host = "   ".to_string();
        assert!(s.validate().is_err());

        s.host = "localhost".to_string();
        s.port = 0;
        assert!(s.validate().is_err());
    }

    #[tokio::test]
    async fn tls_missing_cert_fails_fast() {
        let settings = ConnectionSettings {
            host: "127.0.0.1".to_string(),
            port: 9996,
            use_tls: true,
            tls_domain: DEFAULT_TLS_DOMAIN.to_string(),
            cert_base_path: "/nonexistent/hello_grpc_dioxus_certs".to_string(),
            timeout_seconds: 5,
        };
        let err = GrpcClient::connect(&settings).await.err().unwrap();
        assert!(matches!(err, GrpcError::Tls(_)));
    }

    #[tokio::test]
    async fn all_four_rpcs_round_trip() {
        let (port, shutdown_tx) = spawn_mock_server().await;
        let settings = ConnectionSettings {
            host: "127.0.0.1".to_string(),
            port,
            use_tls: false,
            tls_domain: DEFAULT_TLS_DOMAIN.to_string(),
            cert_base_path: String::new(),
            timeout_seconds: 5,
        };

        let mut client = GrpcClient::connect(&settings).await.unwrap();

        // 1. Unary
        let unary = client.unary_call("0".to_string()).await.unwrap();
        assert_eq!(unary.status, 200);
        assert_eq!(unary.results.len(), 1);
        assert!(format_talk_response(&unary).contains("Hello-0,Thanks-0"));

        // 2. Server streaming
        let server_stream = client
            .server_streaming_call("0,1,2".to_string())
            .await
            .unwrap();
        assert_eq!(server_stream.len(), 3);

        // 3. Client streaming
        let client_stream = client
            .client_streaming_call(vec!["1".into(), "2".into(), "3".into()])
            .await
            .unwrap();
        assert_eq!(client_stream.status, 200);
        assert_eq!(client_stream.results.len(), 3);

        // 4. Bidirectional streaming
        let bidi = client
            .bidirectional_streaming_call(vec!["3".into(), "4".into(), "5".into()])
            .await
            .unwrap();
        assert_eq!(bidi.len(), 3);

        // Invalid input returns Status::InvalidArgument
        let err = client.unary_call("invalid".to_string()).await.unwrap_err();
        assert!(matches!(err, GrpcError::Status(s) if s.code() == tonic::Code::InvalidArgument));

        let _ = shutdown_tx.send(());
    }
}
