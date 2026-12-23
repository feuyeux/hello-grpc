import * as fs from 'fs';
import * as path from 'path';
import * as os from 'os';
import * as grpc from '@grpc/grpc-js';
import { logger, RESILIENCE_OPTIONS } from './conn';

/**
 * Gets the certificate base path for server or client certificates
 * @param isServer Whether to get server or client certificate path
 * @returns The path to the certificate directory
 */
export function getCertBasePath(isServer: boolean = false): string {
    const certType = isServer ? 'server_certs' : 'client_certs';
    
    // First try environment variable
    if (process.env.CERT_BASE_PATH) {
        return process.env.CERT_BASE_PATH;
    }
    
    // Then try relative path in project
    const localCertPath = path.join(__dirname, '..', 'certs', certType);
    if (fs.existsSync(localCertPath)) {
        return localCertPath;
    }
    
    // Finally use default system path
    const platform = os.platform();
    if (platform === 'win32') {
        // Windows path
        return `d:\\garden\\var\\hello_grpc\\${certType}`;
    } else if (platform === 'darwin') {
        // macOS path
        return `/var/hello_grpc/${certType}`;
    } else {
        // Linux/Unix path
        return `/var/hello_grpc/${certType}`;
    }
}

/**
 * Gets the paths to the certificate files
 * @param isServer Whether to get server or client certificate paths
 * @returns An object containing the certificate file paths
 */
export function getCertificatePaths(isServer: boolean = false): {
    certPath: string;
    keyPath: string;
    chainPath: string;
    rootCertPath: string;
} {
    const basePath = getCertBasePath(isServer);
    return {
        certPath: path.join(basePath, "cert.pem"),
        keyPath: path.join(basePath, "private.key"),
        chainPath: path.join(basePath, "full_chain.pem"),
        rootCertPath: path.join(basePath, "myssl_root.cer")
    };
}

/**
 * Loads certificate files from the specified paths
 * @param certPaths The paths to the certificate files
 * @returns An object containing the loaded certificate contents or null if file doesn't exist
 */
export function loadCertificates(certPaths: ReturnType<typeof getCertificatePaths>): {
    cert: Buffer | null;
    key: Buffer | null;
    chain: Buffer | null;
    rootCert: Buffer | null;
} {
    // Check and log certificate existence
    logger.info("Loading certificates from paths: cert=%s, key=%s, chain=%s, root=%s", 
               certPaths.certPath, certPaths.keyPath, certPaths.chainPath, certPaths.rootCertPath);
    
    // Helper function to safely read a file
    const safeReadFile = (filePath: string): Buffer | null => {
        try {
            if (fs.existsSync(filePath)) {
                const content = fs.readFileSync(filePath);
                fs.accessSync(filePath, fs.constants.R_OK);
                return content;
            }
        } catch (err) {
            logger.warn("Could not read certificate file %s: %s", 
                      filePath, err instanceof Error ? err.message : String(err));
        }
        return null;
    };
    
    // Load all certificate files
    const cert = safeReadFile(certPaths.certPath);
    let key = safeReadFile(certPaths.keyPath);
    
    // Try PKCS8 format if regular key not found
    if (!key) {
        const pkcs8KeyPath = certPaths.keyPath.replace('private.key', 'private.pkcs8.key');
        key = safeReadFile(pkcs8KeyPath);
        if (key) {
            logger.info("Using PKCS8 key format: %s", pkcs8KeyPath);
        }
    }
    
    const chain = safeReadFile(certPaths.chainPath);
    const rootCert = safeReadFile(certPaths.rootCertPath);
    
    // Log result of certificate loading
    logger.info("Certificate loading results: cert=%s, key=%s, chain=%s, root=%s",
               cert ? "loaded" : "missing", 
               key ? "loaded" : "missing",
               chain ? "loaded" : "missing",
               rootCert ? "loaded" : "missing");
    
    return { cert, key, chain, rootCert };
}

/**
 * Creates gRPC server credentials for secure communication
 * @returns The server credentials object
 */
export function createServerCredentials(): grpc.ServerCredentials {
    const certPaths = getCertificatePaths(true);
    const certs = loadCertificates(certPaths);
    
    if (!certs.rootCert) {
        throw new Error(`Root certificate file not found: ${certPaths.rootCertPath}`);
    }
    
    if (!certs.chain) {
        throw new Error(`Certificate chain file not found: ${certPaths.chainPath}`);
    }
    
    if (!certs.key) {
        throw new Error(`Neither private.key nor private.pkcs8.key found in ${getCertBasePath(true)}`);
    }
    
    logger.info("Creating server TLS credentials");
    
    // Respect GRPC_HELLO_REQUIRE_CLIENT_CERT=Y for mutual TLS
    const checkClientCertificate = process.env.GRPC_HELLO_REQUIRE_CLIENT_CERT === "Y";
    
    // Create key cert pairs in the format required by gRPC
    const keyCertPairs = [{
        private_key: certs.key,
        cert_chain: certs.cert || certs.chain // Use cert if available, otherwise chain
    }];
    
    return grpc.ServerCredentials.createSsl(
        certs.rootCert,
        keyCertPairs,
        checkClientCertificate
    );
}

/**
 * Creates gRPC client credentials for secure communication
 * @param serverName The server name to use for verification (defaults to TLS_SERVER_NAME or hello.grpc.io)
 * @returns The client credentials object
 */
export function createClientCredentials(serverName?: string): {
    credentials: grpc.ChannelCredentials;
    options: Record<string, any>;
} {
    const resolvedServerName = serverName || process.env.TLS_SERVER_NAME || "hello.grpc.io";
    const certPaths = getCertificatePaths(false);
    const certs = loadCertificates(certPaths);
    
    if (!certs.rootCert) {
        throw new Error(`Root certificate file not found: ${certPaths.rootCertPath}`);
    }
    
    logger.info("Creating client TLS credentials");
    
    // Use full chain if available, otherwise use root cert
    // This fixes the "unable to verify the first certificate" error
    const rootCertToUse = certs.chain || certs.rootCert;
    
    if (certs.chain) {
        logger.info("Using full certificate chain for client TLS");
    } else {
        logger.info("Using root certificate only for client TLS");
    }
    
    const requireClientCert = process.env.GRPC_HELLO_REQUIRE_CLIENT_CERT === "Y";
    let credentials: grpc.ChannelCredentials;
    if (requireClientCert) {
        const clientCert = certs.cert || certs.chain;
        if (!certs.key || !clientCert) {
            throw new Error(`Client certificate material missing for mTLS in ${getCertBasePath(false)}`);
        }
        logger.info("Using mTLS (client certificate supplied)");
        credentials = grpc.credentials.createSsl(rootCertToUse, certs.key, clientCert);
    } else {
        credentials = grpc.credentials.createSsl(rootCertToUse);
    }
    
    // Channel options for the client
    const options = {
        "grpc.ssl_target_name_override": resolvedServerName,
        "grpc.default_authority": resolvedServerName,
        ...RESILIENCE_OPTIONS
    };
    
    return { credentials, options };
}

/**
 * Simple test function to check if TLS certificates are loaded correctly
 * @param isServer Whether to test server or client certificates
 * @returns true if all required certificates are found, false otherwise
 */
export function testTlsCertificates(isServer: boolean = false): boolean {
    try {
        const certPaths = getCertificatePaths(isServer);
        const certs = loadCertificates(certPaths);
        
        const requiredCerts = isServer 
            ? ['rootCert', 'key', 'chain'] 
            : ['rootCert'];
            
        for (const cert of requiredCerts) {
            if (!certs[cert as keyof typeof certs]) {
                logger.error(`Required certificate missing: ${cert}`);
                return false;
            }
        }
        
        logger.info("TLS certificate test passed for %s certificates", 
                 isServer ? "server" : "client");
        return true;
    } catch (error) {
        logger.error("TLS certificate test failed: %s", 
                   error instanceof Error ? error.message : String(error));
        return false;
    }
}