use chrono::prelude::*;
use futures::stream;
use futures::{Stream, StreamExt};
use log::{debug, error, info};
use std::collections::HashMap;
use std::env;
use std::error::Error;
use std::pin::Pin;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::{Mutex, mpsc};
use tonic::{
    Request, Response, Status, Streaming,
    codec::CompressionEncoding,
    metadata::{KeyAndValueRef, MetadataMap},
    transport::{Channel, Identity, Server, ServerTlsConfig},
};
use tonic_health::server::health_reporter;
use tonic_reflection::server::Builder as ReflectionBuilder;
use uuid::Uuid;

use hello_grpc_rust::common::FILE_DESCRIPTOR_SET;
use hello_grpc_rust::common::conn::{CONFIG_PATH, build_client, grpc_backend_host, has_backend};
use hello_grpc_rust::common::etcd;
use hello_grpc_rust::common::landing::landing_service_client::LandingServiceClient;
use hello_grpc_rust::common::landing::landing_service_server::{
    LandingService, LandingServiceServer,
};
use hello_grpc_rust::common::landing::{ResultType, TalkRequest, TalkResponse, TalkResult};
use hello_grpc_rust::common::trans::{TRACING_KEYS, server_cert_chain, server_cert_key};
use hello_grpc_rust::common::utils::{HELLOS, get_version, thanks};

// Add a lightweight metrics collector
struct ServerMetrics {
    requests_total: std::sync::atomic::AtomicUsize,
    errors_total: std::sync::atomic::AtomicUsize,
    last_request_time: Mutex<Option<DateTime<Utc>>>,
}

impl ServerMetrics {
    fn new() -> Self {
        ServerMetrics {
            requests_total: std::sync::atomic::AtomicUsize::new(0),
            errors_total: std::sync::atomic::AtomicUsize::new(0),
            last_request_time: Mutex::new(None),
        }
    }

    async fn record_request(&self) {
        self.requests_total
            .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let mut last_time = self.last_request_time.lock().await;
        *last_time = Some(Utc::now());
    }

    fn record_error(&self) {
        self.errors_total
            .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    }

    async fn get_stats(&self) -> HashMap<String, String> {
        let mut stats = HashMap::new();
        stats.insert(
            "requests_total".to_string(),
            self.requests_total
                .load(std::sync::atomic::Ordering::Relaxed)
                .to_string(),
        );
        stats.insert(
            "errors_total".to_string(),
            self.errors_total
                .load(std::sync::atomic::Ordering::Relaxed)
                .to_string(),
        );
        if let Some(last_time) = *self.last_request_time.lock().await {
            stats.insert("last_request_time".to_string(), last_time.to_rfc3339());
        }
        stats
    }
}

// Configure connection pool size and timeouts
const CONNECTION_POOL_SIZE: usize = 5;
const REQUEST_TIMEOUT_MS: u64 = 5000;

/// C5 — Logging interceptor: logs each incoming gRPC request before forwarding.
fn log_request(req: Request<()>) -> Result<Request<()>, Status> {
    info!("gRPC request intercepted: {:?}", req.metadata());
    Ok(req)
}

/// Main entry point for the gRPC server.
/// Configures and starts the server with appropriate TLS settings if enabled.
#[tokio::main]
async fn main() -> Result<(), Box<dyn Error>> {
    // Initialize rustls crypto provider
    let _ = rustls::crypto::ring::default_provider().install_default();

    // Initialize OpenTelemetry when GRPC_HELLO_OTEL=Y. No-op when the
    // env var is unset so the existing log4rs + tonic/tracing pipeline
    // is preserved by default.
    hello_grpc_rust::otel::init_otel("hello-grpc-rust-server");

    // Initialize logging
    log4rs::init_file(CONFIG_PATH, Default::default())?;

    // Register with etcd if discovery is enabled.
    // The returned `oneshot::Sender` would be used to stop the keepalive task
    // on graceful shutdown, but we currently rely on process-exit cleanup;
    // suppress the unused warning by prefixing with `_`.
    let _etcd_cleanup = if etcd::is_etcd_discovery() {
        let port: u16 = get_server_port().parse().unwrap_or(9996);
        let host = std::env::var("GRPC_SERVER").unwrap_or_else(|_| "localhost".to_string());
        match etcd::register_to_etcd(&host, port).await {
            Ok(tx) => {
                info!("Registered with etcd service discovery");
                Some(tx)
            }
            Err(e) => {
                error!("Failed to register with etcd: {}", e);
                None
            }
        }
    } else {
        None
    };

    let address = format!("[::0]:{}", get_server_port()).parse()?;
    let is_tls = env::var("GRPC_HELLO_SECURE").unwrap_or_default();

    // Configure server with or without TLS
    let mut server = if is_tls == "Y" {
        let cert = tokio::fs::read(server_cert_chain()).await?;
        let key = tokio::fs::read(server_cert_key()).await?;
        let identity = Identity::from_pem(cert, key);

        info!(
            "Starting gRPC TLS server on port {} [version: {}]",
            get_server_port(),
            get_version()
        );

        Server::builder()
            .tls_config(ServerTlsConfig::new().identity(identity))?
            // Server-side HTTP/2 keepalive, mirroring the Go server settings.
            .http2_keepalive_interval(Some(Duration::from_secs(30)))
            .http2_keepalive_timeout(Some(Duration::from_secs(5)))
            .timeout(Duration::from_millis(REQUEST_TIMEOUT_MS)) // Add request timeout
    } else {
        info!(
            "Starting gRPC server on port {} [version: {}]",
            get_server_port(),
            get_version()
        );

        Server::builder()
            // Server-side HTTP/2 keepalive, mirroring the Go server settings.
            .http2_keepalive_interval(Some(Duration::from_secs(30)))
            .http2_keepalive_timeout(Some(Duration::from_secs(5)))
            .timeout(Duration::from_millis(REQUEST_TIMEOUT_MS)) // Add request timeout
    };

    // Create shared metrics
    let metrics = Arc::new(ServerMetrics::new());

    // Create connection pool if backend is configured
    let client_pool = if has_backend() {
        info!(
            "Operating in proxy mode with backend at {} (pool size: {})",
            grpc_backend_host(),
            CONNECTION_POOL_SIZE
        );

        let mut pool = Vec::with_capacity(CONNECTION_POOL_SIZE);
        for i in 0..CONNECTION_POOL_SIZE {
            let client = build_client().await.map_err(|e| -> Box<dyn Error> { e })?;
            pool.push(Some(client));
            info!("Created connection #{} in pool", i);
        }

        Some(Arc::new(Mutex::new(pool)))
    } else {
        info!("Operating in standalone mode (no backend)");
        None
    };

    // Create service implementation with C5 interceptor.
    // accept_compressed(Gzip) is configured on the generated server so that
    // incoming requests with `grpc-encoding: gzip` (sent by conn.rs clients via
    // .send_compressed(CompressionEncoding::Gzip)) are decoded instead of
    // rejected with Code::Unimplemented.
    //
    // We build the chain in two steps because the codegen-provided
    // `LandingServiceServer::with_interceptor(inner: T, ...)` requires a raw
    // `LandingService` trait object and does not let us pass an already-built
    // `LandingServiceServer`. Instead we construct the server with compression
    // enabled, then wrap it in tonic's `InterceptedService` directly.
    let service = tonic::service::interceptor::InterceptedService::new(
        LandingServiceServer::new(ProtoServer {
            backend: if has_backend() {
                grpc_backend_host()
            } else {
                "".to_string()
            },
            client_pool,
            metrics: metrics.clone(),
        })
        .accept_compressed(CompressionEncoding::Gzip),
        log_request,
    );

    // B7 — Health check service
    let (health_reporter, health_service) = health_reporter();
    health_reporter
        .set_serving::<LandingServiceServer<ProtoServer>>()
        .await;
    info!("Health check service registered");

    // C4 — Server reflection service
    let reflection_service = ReflectionBuilder::configure()
        .register_encoded_file_descriptor_set(FILE_DESCRIPTOR_SET)
        .build_v1()
        .expect("Failed to build reflection service");
    info!("Server reflection service registered");

    // Add metrics endpoint using hyper 1.x API
    let metrics_clone = metrics.clone();
    tokio::spawn(async move {
        use hyper::server::conn::http1;
        use hyper::service::service_fn;
        use hyper::{Request, Response};
        use hyper_util::rt::TokioIo;
        use tokio::net::TcpListener;

        let metrics_port = get_server_port().parse::<u16>().unwrap_or(50051) + 1;
        let metrics_address = format!("[::0]:{}", metrics_port);
        info!("Starting metrics server on port {}", metrics_port);

        let listener = match TcpListener::bind(&metrics_address).await {
            Ok(l) => l,
            Err(e) => {
                error!("Failed to bind metrics server: {}", e);
                return;
            }
        };

        loop {
            let (stream, _) = match listener.accept().await {
                Ok(s) => s,
                Err(e) => {
                    error!("Failed to accept connection: {}", e);
                    continue;
                }
            };

            let metrics = metrics_clone.clone();
            tokio::spawn(async move {
                let io = TokioIo::new(stream);
                let service = service_fn(move |_req: Request<hyper::body::Incoming>| {
                    let metrics = metrics.clone();
                    async move {
                        let stats = metrics.get_stats().await;
                        let mut response_text = String::new();
                        for (k, v) in stats {
                            response_text.push_str(&format!("{}={}\n", k, v));
                        }
                        Ok::<_, hyper::Error>(Response::new(response_text))
                    }
                });

                if let Err(e) = http1::Builder::new().serve_connection(io, service).await {
                    error!("Error serving metrics connection: {}", e);
                }
            });
        }
    });

    // Run the server with graceful shutdown on SIGINT / SIGTERM
    server
        .add_service(service)
        .add_service(health_service)
        .add_service(reflection_service)
        .serve_with_shutdown(address, shutdown_signal())
        .await?;

    info!("Server shutdown complete");

    Ok(())
}

/// Waits for termination signals to initiate graceful shutdown.
/// Handles CTRL+C on all platforms and SIGTERM on Unix platforms.
async fn shutdown_signal() {
    let ctrl_c = async {
        tokio::signal::ctrl_c()
            .await
            .expect("Failed to install CTRL+C signal handler");
        info!("Received CTRL+C signal");
    };

    #[cfg(unix)]
    let terminate = async {
        tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
            .expect("Failed to install SIGTERM signal handler")
            .recv()
            .await;
        info!("Received SIGTERM signal");
    };

    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();

    tokio::select! {
        _ = ctrl_c => {}
        _ = terminate => {}
    }
}

/// Gets the server port from environment or uses default.
fn get_server_port() -> String {
    env::var("GRPC_SERVER_PORT").unwrap_or_else(|_| "9996".to_string())
}

// Helper function to copy tracing headers from inbound to outbound metadata
fn copy_tracing_headers(src: &MetadataMap, dst: &mut MetadataMap) {
    for &key_name in TRACING_KEYS {
        if let Some(value) = src.get(key_name) {
            debug!("Propagating tracing header: {}={:?}", key_name, value);
            dst.insert(key_name, value.clone());
        }
    }
}

// Helper function to log metadata
fn log_metadata(method: &str, metadata: &MetadataMap) {
    debug!("Method: {} Metadata:", method);
    for key_and_value in metadata.iter() {
        match key_and_value {
            KeyAndValueRef::Ascii(key, value) => {
                debug!("  {}: {:?}", key.as_str(), value);
            }
            KeyAndValueRef::Binary(key, value) => {
                debug!("  {}-bin: {:?}", key.as_str(), value);
            }
        }
    }
}

// Helper function to create response
fn create_response(data: String) -> Result<TalkResult, Status> {
    let index = data.parse::<usize>().map_err(|_| {
        Status::invalid_argument(format!(
            "data must be an integer between 0 and {}",
            HELLOS.len() - 1
        ))
    })?;
    if index >= HELLOS.len() {
        return Err(Status::invalid_argument(format!(
            "data must be an integer between 0 and {}",
            HELLOS.len() - 1
        )));
    }
    let hello = HELLOS[index];

    // Create a map for the key-value pairs in the result
    let mut result_map = HashMap::new();
    result_map.insert("id".to_string(), Uuid::new_v4().to_string());
    result_map.insert("idx".to_string(), data);

    // Build the data string with greeting and response
    let mut response_data = hello.to_string();
    response_data.push(',');
    response_data.push_str(thanks(hello));

    result_map.insert("data".to_string(), response_data);
    result_map.insert("meta".to_string(), "RUST".to_string());

    Ok(TalkResult {
        id: Utc::now().timestamp_millis(),
        r#type: ResultType::Ok as i32,
        kv: result_map,
    })
}

type ClientPool = Arc<Mutex<Vec<Option<LandingServiceClient<Channel>>>>>;

/// Implementation of the gRPC LandingService.
/// Can operate either as a standalone server or as a proxy to a backend service.
pub struct ProtoServer {
    /// The address of the backend service, empty if operating in standalone mode
    backend: String,
    /// Pool of clients for communicating with the backend service
    client_pool: Option<ClientPool>,
    /// Server metrics collector
    metrics: Arc<ServerMetrics>,
}

impl ProtoServer {
    // Helper method to get a client from the connection pool
    async fn get_client(&self) -> Option<LandingServiceClient<Channel>> {
        if let Some(pool) = &self.client_pool {
            let mut pool_guard = pool.lock().await;

            // Find an available client in the pool
            if let Some(client) = pool_guard.iter_mut().flatten().next() {
                return Some(client.clone());
            }

            // If no clients available, try to create a new one
            let client = match build_client().await {
                Ok(client) => client,
                Err(e) => {
                    error!("Failed to create backend client: {}", e);
                    return None;
                }
            };

            // Try to replace a None slot if available
            for client_opt in pool_guard.iter_mut() {
                if client_opt.is_none() {
                    *client_opt = Some(client.clone());
                    return Some(client);
                }
            }
            Some(client)
        } else {
            None
        }
    }
}

#[tonic::async_trait]
impl LandingService for ProtoServer {
    /// Implements the unary RPC method 'Talk'.
    async fn talk(
        &self,
        request: Request<TalkRequest>,
    ) -> Result<Response<TalkResponse>, Status> {
        self.metrics.record_request().await;

        let talk_request = request.get_ref();
        let data = &talk_request.data;
        let meta = &talk_request.meta;
        info!("Unary call received - data: {}, meta: {}", data, meta);
        log_metadata("Talk", request.metadata());

        // If backend is configured, proxy the request
        if !self.backend.is_empty() {
            match self.get_client().await {
                Some(mut client) => {
                    let mut req = Request::new(talk_request.clone());
                    copy_tracing_headers(request.metadata(), req.metadata_mut());
                    req.set_timeout(Duration::from_millis(REQUEST_TIMEOUT_MS - 500));

                    match client.talk(req).await {
                        Ok(response) => {
                            let talk_response = response.get_ref();
                            info!("Proxy response received from backend");
                            Ok(Response::new(talk_response.clone()))
                        }
                        Err(status) => {
                            error!("Backend call failed: {}", status);
                            self.metrics.record_error();
                            Err(status)
                        }
                    }
                }
                None => {
                    error!("Backend configured but client not available");
                    self.metrics.record_error();
                    Err(Status::internal("Backend connection not available"))
                }
            }
        } else {
            // Process locally
            let result = create_response(data.clone())?;
            let response = TalkResponse {
                status: 200,
                results: vec![result],
            };
            Ok(Response::new(response))
        }
    }

    /// Stream type for server streaming responses
    type TalkOneAnswerMoreStream =
        Pin<Box<dyn Stream<Item = Result<TalkResponse, Status>> + Send + Sync + 'static>>;

    /// Implements the server streaming RPC method 'TalkOneAnswerMore'.
    async fn talk_one_answer_more(
        &self,
        request: Request<TalkRequest>,
    ) -> Result<Response<Self::TalkOneAnswerMoreStream>, Status> {
        self.metrics.record_request().await;

        let talk_request = request.get_ref();
        info!(
            "Server streaming call received - data: {}, meta: {}",
            talk_request.data, talk_request.meta
        );
        log_metadata("TalkOneAnswerMore", request.metadata());

        let (tx, rx) = mpsc::channel(4);

        // If backend is configured, proxy the request
        if !self.backend.is_empty() {
            if let Some(client) = self.get_client().await {
                let mut client_clone = client.clone();
                let mut outbound = Request::new(talk_request.clone());
                copy_tracing_headers(request.metadata(), outbound.metadata_mut());

                match client_clone.talk_one_answer_more(outbound).await {
                    Ok(response) => {
                        let mut stream = response.into_inner();

                        // Spawn a task to forward responses and errors from backend to client
                        tokio::spawn(async move {
                            loop {
                                match stream.message().await {
                                    Ok(Some(result)) => {
                                        if tx.send(Ok(result)).await.is_err() {
                                            break;
                                        }
                                    }
                                    Ok(None) => break,
                                    Err(status) => {
                                        let _ = tx.send(Err(status)).await;
                                        break;
                                    }
                                }
                            }
                        });
                    }
                    Err(status) => {
                        error!("Backend streaming call failed: {}", status);
                        self.metrics.record_error();
                        return Err(status);
                    }
                }
            } else {
                error!("Backend configured but client not available");
                self.metrics.record_error();
                return Err(Status::internal("Backend connection not available"));
            }
        } else {
            // Process locally
            let data = talk_request.data.clone();

            // Spawn a task to send multiple responses
            tokio::spawn(async move {
                for data_part in data.split(',') {
                    let result = match create_response(data_part.to_string()) {
                        Ok(result) => result,
                        Err(status) => {
                            let _ = tx.send(Err(status)).await;
                            return;
                        }
                    };
                    let response = TalkResponse {
                        status: 200,
                        results: vec![result],
                    };

                    if tx.send(Ok(response)).await.is_err() {
                        break;
                    }
                }
            });
        }

        // Return the receiver stream
        Ok(Response::new(Box::pin(
            tokio_stream::wrappers::ReceiverStream::new(rx),
        )))
    }

    /// Implements the client streaming RPC method 'TalkMoreAnswerOne'.
    async fn talk_more_answer_one(
        &self,
        request: Request<Streaming<TalkRequest>>,
    ) -> Result<Response<TalkResponse>, Status> {
        self.metrics.record_request().await;

        info!("Client streaming call received");
        log_metadata("TalkMoreAnswerOne", request.metadata());

        let inbound_metadata = request.metadata().clone();
        let mut inbound_stream = request.into_inner();

        // If backend is configured, proxy the request
        if !self.backend.is_empty() {
            if let Some(client) = self.get_client().await {
                let mut client_clone = client.clone();
                let mut requests = Vec::new();

                // Collect all incoming requests
                while let Some(result) = inbound_stream.next().await {
                    match result {
                        Ok(request) => requests.push(request),
                        Err(status) => {
                            error!("Error receiving client stream: {}", status);
                            self.metrics.record_error();
                            return Err(status);
                        }
                    }
                }

                // Forward collected requests to backend with tracing headers
                let mut outbound = Request::new(stream::iter(requests));
                copy_tracing_headers(&inbound_metadata, outbound.metadata_mut());

                match client_clone.talk_more_answer_one(outbound).await {
                    Ok(response) => Ok(Response::new(response.into_inner())),
                    Err(status) => {
                        error!("Backend client streaming call failed: {}", status);
                        self.metrics.record_error();
                        Err(status)
                    }
                }
            } else {
                error!("Backend configured but client not available");
                self.metrics.record_error();
                Err(Status::internal("Backend connection not available"))
            }
        } else {
            // Process locally
            let mut results = Vec::new();

            // Process each incoming request
            while let Some(result) = inbound_stream.next().await {
                match result {
                    Ok(request) => {
                        info!(
                            "Client stream item - data: {}, meta: {}",
                            request.data, request.meta
                        );
                        results.push(create_response(request.data)?);
                    }
                    Err(status) => {
                        error!("Error receiving client stream: {}", status);
                        self.metrics.record_error();
                        return Err(status);
                    }
                }
            }

            let response = TalkResponse {
                status: 200,
                results,
            };

            Ok(Response::new(response))
        }
    }

    /// Stream type for bidirectional streaming responses
    type TalkBidirectionalStream =
        Pin<Box<dyn Stream<Item = Result<TalkResponse, Status>> + Send + 'static>>;

    /// Implements the bidirectional streaming RPC method 'TalkBidirectional'.
    async fn talk_bidirectional(
        &self,
        request: Request<Streaming<TalkRequest>>,
    ) -> Result<Response<Self::TalkBidirectionalStream>, Status> {
        self.metrics.record_request().await;

        info!("Bidirectional streaming call received");
        log_metadata("TalkBidirectional", request.metadata());

        let inbound_metadata = request.metadata().clone();
        let mut request_stream = request.into_inner();

        // If backend is configured, proxy the request
        if !self.backend.is_empty() {
            if let Some(client) = self.get_client().await {
                let mut client_clone = client.clone();
                let (tx, rx) = mpsc::channel(4);
                let (req_tx, req_rx) = mpsc::channel(16);

                // Stream incoming client requests concurrently to backend
                tokio::spawn(async move {
                    while let Some(result) = request_stream.next().await {
                        match result {
                            Ok(req_item) => {
                                if req_tx.send(req_item).await.is_err() {
                                    break;
                                }
                            }
                            Err(status) => {
                                error!("Error receiving bidirectional stream: {}", status);
                                break;
                            }
                        }
                    }
                });

                let mut outbound =
                    Request::new(tokio_stream::wrappers::ReceiverStream::new(req_rx));
                copy_tracing_headers(&inbound_metadata, outbound.metadata_mut());

                match client_clone.talk_bidirectional(outbound).await {
                    Ok(response) => {
                        let mut response_stream = response.into_inner();

                        // Spawn a task to forward responses and errors from backend
                        tokio::spawn(async move {
                            loop {
                                match response_stream.message().await {
                                    Ok(Some(result)) => {
                                        if tx.send(Ok(result)).await.is_err() {
                                            break;
                                        }
                                    }
                                    Ok(None) => break,
                                    Err(status) => {
                                        let _ = tx.send(Err(status)).await;
                                        break;
                                    }
                                }
                            }
                        });

                        Ok(Response::new(Box::pin(
                            tokio_stream::wrappers::ReceiverStream::new(rx),
                        )))
                    }
                    Err(status) => {
                        error!("Backend bidirectional streaming call failed: {}", status);
                        self.metrics.record_error();
                        Err(status)
                    }
                }
            } else {
                error!("Backend configured but client not available");
                self.metrics.record_error();
                Err(Status::internal("Backend connection not available"))
            }
        } else {
            // Process locally
            let output = async_stream::try_stream! {
                while let Some(result) = request_stream.next().await {
                    match result {
                        Ok(request) => {
                            info!("Bidirectional stream item - data: {}, meta: {}", request.data, request.meta);
                            let result = create_response(request.data)?;
                            yield TalkResponse {
                                status: 200,
                                results: vec![result],
                            };
                        },
                        Err(status) => Err(status)?
                    }
                }
            };

            Ok(Response::new(Box::pin(output)))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::net::TcpListener;
    use tokio_stream::wrappers::TcpListenerStream;

    async fn spawn_test_server() -> (LandingServiceClient<Channel>, tokio::sync::oneshot::Sender<()>)
    {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let incoming = TcpListenerStream::new(listener);

        let metrics = Arc::new(ServerMetrics::new());
        let service = LandingServiceServer::new(ProtoServer {
            backend: String::new(),
            client_pool: None,
            metrics,
        });

        let (shutdown_tx, shutdown_rx) = tokio::sync::oneshot::channel::<()>();
        tokio::spawn(async move {
            Server::builder()
                .add_service(service)
                .serve_with_incoming_shutdown(incoming, async {
                    let _ = shutdown_rx.await;
                })
                .await
                .unwrap();
        });

        let client = LandingServiceClient::connect(format!("http://{}", addr))
            .await
            .unwrap();
        (client, shutdown_tx)
    }

    #[test]
    fn create_response_rejects_invalid_data() {
        for invalid in ["", "not-a-number", "-1", "99"] {
            let error = create_response(invalid.to_string()).unwrap_err();
            assert_eq!(error.code(), tonic::Code::InvalidArgument);
        }
    }

    #[tokio::test]
    async fn test_landing_service_all_four_rpcs() {
        let (mut client, shutdown_tx) = spawn_test_server().await;

        // 1. Unary: talk
        let unary_resp = client
            .talk(TalkRequest {
                data: "0".to_string(),
                meta: "TEST".to_string(),
            })
            .await
            .unwrap()
            .into_inner();
        assert_eq!(unary_resp.status, 200);
        assert_eq!(unary_resp.results.len(), 1);
        assert_eq!(
            unary_resp.results[0].kv.get("data").map(String::as_str),
            Some("Hello,Thank you very much")
        );

        // 2. Server streaming: talk_one_answer_more
        let mut server_stream = client
            .talk_one_answer_more(TalkRequest {
                data: "0,1,2".to_string(),
                meta: "TEST".to_string(),
            })
            .await
            .unwrap()
            .into_inner();
        let mut streamed = Vec::new();
        while let Some(item) = server_stream.message().await.unwrap() {
            streamed.push(item);
        }
        assert_eq!(streamed.len(), 3);
        assert_eq!(
            streamed[1].results[0].kv.get("data").map(String::as_str),
            Some("Bonjour,Merci beaucoup")
        );

        // 3. Client streaming: talk_more_answer_one
        let reqs = vec![
            TalkRequest {
                data: "0".to_string(),
                meta: "TEST".to_string(),
            },
            TalkRequest {
                data: "5".to_string(),
                meta: "TEST".to_string(),
            },
        ];
        let client_stream_resp = client
            .talk_more_answer_one(stream::iter(reqs))
            .await
            .unwrap()
            .into_inner();
        assert_eq!(client_stream_resp.status, 200);
        assert_eq!(client_stream_resp.results.len(), 2);
        assert_eq!(
            client_stream_resp.results[1]
                .kv
                .get("data")
                .map(String::as_str),
            Some("안녕하세요,대단히 감사합니다")
        );

        // 4. Bidirectional streaming: talk_bidirectional
        let bidi_reqs = vec![
            TalkRequest {
                data: "2".to_string(),
                meta: "TEST".to_string(),
            },
            TalkRequest {
                data: "4".to_string(),
                meta: "TEST".to_string(),
            },
        ];
        let mut bidi_stream = client
            .talk_bidirectional(stream::iter(bidi_reqs))
            .await
            .unwrap()
            .into_inner();
        let mut bidi_responses = Vec::new();
        while let Some(item) = bidi_stream.message().await.unwrap() {
            bidi_responses.push(item);
        }
        assert_eq!(bidi_responses.len(), 2);
        assert_eq!(
            bidi_responses[0].results[0]
                .kv
                .get("data")
                .map(String::as_str),
            Some("Hola,Muchas Gracias")
        );
        assert_eq!(
            bidi_responses[1].results[0]
                .kv
                .get("data")
                .map(String::as_str),
            Some("Ciao,Mille Grazie")
        );

        let _ = shutdown_tx.send(());
    }
}
