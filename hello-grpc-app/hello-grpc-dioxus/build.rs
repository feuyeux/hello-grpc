fn main() -> Result<(), Box<dyn std::error::Error>> {
    println!("cargo:rerun-if-changed=../../proto/landing.proto");
    tonic_prost_build::configure()
        .compile_protos(&["../../proto/landing.proto"], &["../../proto"])?;
    Ok(())
}
