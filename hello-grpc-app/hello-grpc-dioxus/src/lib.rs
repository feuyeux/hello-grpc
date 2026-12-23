pub mod proto {
    pub mod hello {
        tonic::include_proto!("hello");
    }
}

pub mod grpc_client;
