package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	pb "hello-grpc/hello-grpc-gateway/common/pb"

	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/status"
)

const (
	maxRequestBodyBytes = 1 << 20 // 1 MiB
	defaultCallTimeout  = 30 * time.Second
)

type Gateway struct {
	client pb.LandingServiceClient
}

type TalkRequestJSON struct {
	Data string `json:"data"`
	Meta string `json:"meta"`
}

type TalkResponseJSON struct {
	Status  int32                    `json:"status"`
	Results []map[string]interface{} `json:"results"`
}

func getEnvOrDefault(key, fallback string) string {
	if v := strings.TrimSpace(os.Getenv(key)); v != "" {
		return v
	}
	return fallback
}

func buildDialOptions() ([]grpc.DialOption, error) {
	if strings.EqualFold(os.Getenv("GRPC_HELLO_SECURE"), "Y") {
		certBase := getEnvOrDefault("CERT_BASE_PATH", "/var/hello_grpc/client_certs")
		caFile := filepath.Join(certBase, "myssl_root.cer")
		serverName := getEnvOrDefault("GRPC_HELLO_TLS_SERVER_NAME", "hello.grpc.io")

		creds, err := credentials.NewClientTLSFromFile(caFile, serverName)
		if err != nil {
			if strings.EqualFold(os.Getenv("GRPC_HELLO_INSECURE_FALLBACK"), "Y") {
				log.Printf("⚠️ Failed to load TLS credentials from %s (%v); falling back to insecure because GRPC_HELLO_INSECURE_FALLBACK=Y", caFile, err)
				return []grpc.DialOption{grpc.WithTransportCredentials(insecure.NewCredentials())}, nil
			}
			return nil, fmt.Errorf("failed to load TLS credentials from %s: %w", caFile, err)
		}
		log.Printf("🔒 TLS enabled using CA certificate: %s", caFile)
		return []grpc.DialOption{grpc.WithTransportCredentials(creds)}, nil
	}

	return []grpc.DialOption{grpc.WithTransportCredentials(insecure.NewCredentials())}, nil
}

func newGatewayHandler(gateway *Gateway) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/api/talk", loggingMiddleware("Talk", gateway.handleTalk))
	mux.HandleFunc("/api/talkOneAnswerMore", loggingMiddleware("TalkOneAnswerMore", gateway.handleTalkOneAnswerMore))
	mux.HandleFunc("/api/talkMoreAnswerOne", loggingMiddleware("TalkMoreAnswerOne", gateway.handleTalkMoreAnswerOne))
	mux.HandleFunc("/api/talkBidirectional", loggingMiddleware("TalkBidirectional", gateway.handleTalkBidirectional))
	return corsMiddleware(mux)
}

func main() {
	log.Println("=== Hello gRPC Web Gateway Starting ===")

	grpcHost := getEnvOrDefault("GRPC_SERVER", "localhost")
	grpcPort := getEnvOrDefault("GRPC_SERVER_PORT", "9996")
	grpcTarget := net.JoinHostPort(grpcHost, grpcPort)
	gatewayPort := getEnvOrDefault("GATEWAY_PORT", "9997")

	dialOpts, err := buildDialOptions()
	if err != nil {
		log.Fatalf("❌ TLS configuration error: %v", err)
	}

	log.Printf("Connecting to gRPC server at %s...", grpcTarget)
	conn, err := grpc.NewClient(grpcTarget, dialOpts...)
	if err != nil {
		log.Fatalf("❌ Failed to create gRPC client for %s: %v", grpcTarget, err)
	}
	defer conn.Close()
	log.Println("✅ Successfully initialized gRPC client")

	gateway := &Gateway{
		client: pb.NewLandingServiceClient(conn),
	}

	log.Println("Setting up API endpoints:")
	log.Println("  - /api/talk")
	log.Println("  - /api/talkOneAnswerMore")
	log.Println("  - /api/talkMoreAnswerOne")
	log.Println("  - /api/talkBidirectional")

	srv := &http.Server{
		Addr:              ":" + gatewayPort,
		Handler:           newGatewayHandler(gateway),
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       30 * time.Second,
		WriteTimeout:      60 * time.Second,
		IdleTimeout:       120 * time.Second,
	}

	log.Printf("🚀 Hello gRPC Web Gateway started on :%s", gatewayPort)
	log.Printf("🔗 Gateway: localhost:%s → gRPC Server: %s", gatewayPort, grpcTarget)
	log.Println("📡 Ready to handle requests...")
	log.Fatal(srv.ListenAndServe())
}

func loggingMiddleware(apiName string, next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		log.Printf("📨 [%s] %s %s - Started", apiName, r.Method, r.URL.Path)

		wrapper := &responseWriter{ResponseWriter: w, statusCode: http.StatusOK}
		next.ServeHTTP(wrapper, r)

		duration := time.Since(start)
		statusIcon := "✅"
		if wrapper.statusCode >= 400 {
			statusIcon = "❌"
		}
		log.Printf("%s [%s] %s %s - %d - %v", statusIcon, apiName, r.Method, r.URL.Path, wrapper.statusCode, duration)
	}
}

type responseWriter struct {
	http.ResponseWriter
	statusCode int
}

func (rw *responseWriter) WriteHeader(code int) {
	rw.statusCode = code
	rw.ResponseWriter.WriteHeader(code)
}

func resolveAllowedOrigin(requestOrigin string) string {
	configured := strings.TrimSpace(os.Getenv("CORS_ALLOWED_ORIGIN"))
	if configured != "" {
		if configured == "*" {
			return "*"
		}
		for _, candidate := range strings.Split(configured, ",") {
			trimmed := strings.TrimSpace(candidate)
			if trimmed != "" && trimmed == requestOrigin {
				return trimmed
			}
		}
		return strings.TrimSpace(strings.Split(configured, ",")[0])
	}

	if isLocalOrigin(requestOrigin) {
		return requestOrigin
	}
	return "http://localhost:3000"
}

func isLocalOrigin(origin string) bool {
	return strings.HasPrefix(origin, "http://localhost") ||
		strings.HasPrefix(origin, "http://127.0.0.1") ||
		strings.HasPrefix(origin, "https://localhost") ||
		strings.HasPrefix(origin, "https://127.0.0.1")
}

func corsMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		origin := r.Header.Get("Origin")
		allowed := resolveAllowedOrigin(origin)
		w.Header().Set("Access-Control-Allow-Origin", allowed)
		if allowed != "*" {
			w.Header().Add("Vary", "Origin")
		}
		w.Header().Set("Access-Control-Allow-Methods", "POST, OPTIONS")
		w.Header().Set("Access-Control-Allow-Headers", "Content-Type, Authorization")

		if r.Method == http.MethodOptions {
			log.Printf("🔄 CORS preflight request from %s", origin)
			w.WriteHeader(http.StatusNoContent)
			return
		}

		next.ServeHTTP(w, r)
	})
}

func decodeJSONBody(w http.ResponseWriter, r *http.Request, dst interface{}) error {
	r.Body = http.MaxBytesReader(w, r.Body, maxRequestBodyBytes)
	dec := json.NewDecoder(r.Body)
	if err := dec.Decode(dst); err != nil {
		return err
	}
	return nil
}

func writeDecodeError(w http.ResponseWriter, apiName string, err error) {
	var maxBytesErr *http.MaxBytesError
	if errors.As(err, &maxBytesErr) {
		log.Printf("❌ %s: Request body too large: %v", apiName, err)
		http.Error(w, "Request body too large", http.StatusRequestEntityTooLarge)
		return
	}
	log.Printf("❌ %s: Invalid JSON request: %v", apiName, err)
	http.Error(w, "Invalid JSON", http.StatusBadRequest)
}

func grpcStatusToHTTP(err error) int {
	if errors.Is(err, context.DeadlineExceeded) {
		return http.StatusGatewayTimeout
	}
	if errors.Is(err, context.Canceled) {
		return http.StatusRequestTimeout
	}
	st, ok := status.FromError(err)
	if !ok {
		return http.StatusInternalServerError
	}
	switch st.Code() {
	case codes.InvalidArgument, codes.OutOfRange:
		return http.StatusBadRequest
	case codes.Unauthenticated:
		return http.StatusUnauthorized
	case codes.PermissionDenied:
		return http.StatusForbidden
	case codes.NotFound:
		return http.StatusNotFound
	case codes.AlreadyExists, codes.Aborted:
		return http.StatusConflict
	case codes.FailedPrecondition:
		return http.StatusPreconditionFailed
	case codes.ResourceExhausted:
		return http.StatusTooManyRequests
	case codes.Canceled:
		return http.StatusRequestTimeout
	case codes.DeadlineExceeded:
		return http.StatusGatewayTimeout
	case codes.Unimplemented:
		return http.StatusNotImplemented
	case codes.Unavailable:
		return http.StatusServiceUnavailable
	default:
		return http.StatusInternalServerError
	}
}

func writeJSON(w http.ResponseWriter, statusCode int, payload interface{}) {
	data, err := json.Marshal(payload)
	if err != nil {
		log.Printf("❌ JSON marshaling failed: %v", err)
		http.Error(w, "JSON encoding error", http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(statusCode)
	_, _ = w.Write(data)
}

func convertTalkResponse(resp *pb.TalkResponse) TalkResponseJSON {
	results := make([]map[string]interface{}, len(resp.Results))
	for i, result := range resp.Results {
		results[i] = map[string]interface{}{
			"id":   result.Id,
			"type": result.Type.String(),
			"kv":   result.Kv,
		}
	}
	return TalkResponseJSON{
		Status:  resp.Status,
		Results: results,
	}
}

func (g *Gateway) handleTalk(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}

	var req TalkRequestJSON
	if err := decodeJSONBody(w, r, &req); err != nil {
		writeDecodeError(w, "Talk", err)
		return
	}

	log.Printf("🔄 Talk: Processing request - Data: %s, Meta: %s", req.Data, req.Meta)

	grpcReq := &pb.TalkRequest{
		Data: req.Data,
		Meta: req.Meta,
	}

	ctx, cancel := context.WithTimeout(r.Context(), defaultCallTimeout)
	defer cancel()

	resp, err := g.client.Talk(ctx, grpcReq)
	if err != nil {
		log.Printf("❌ Talk: gRPC call failed: %v", err)
		http.Error(w, fmt.Sprintf("gRPC error: %v", err), grpcStatusToHTTP(err))
		return
	}

	log.Printf("✅ Talk: Received response with %d results", len(resp.Results))
	writeJSON(w, http.StatusOK, convertTalkResponse(resp))
}

func (g *Gateway) handleTalkOneAnswerMore(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}

	var req TalkRequestJSON
	if err := decodeJSONBody(w, r, &req); err != nil {
		writeDecodeError(w, "TalkOneAnswerMore", err)
		return
	}

	log.Printf("🔄 TalkOneAnswerMore: Processing streaming request - Data: %s, Meta: %s", req.Data, req.Meta)

	grpcReq := &pb.TalkRequest{
		Data: req.Data,
		Meta: req.Meta,
	}

	ctx, cancel := context.WithTimeout(r.Context(), defaultCallTimeout)
	defer cancel()

	stream, err := g.client.TalkOneAnswerMore(ctx, grpcReq)
	if err != nil {
		log.Printf("❌ TalkOneAnswerMore: gRPC stream failed: %v", err)
		http.Error(w, fmt.Sprintf("gRPC error: %v", err), grpcStatusToHTTP(err))
		return
	}

	responses := make([]TalkResponseJSON, 0)
	for {
		resp, err := stream.Recv()
		if err == io.EOF {
			log.Printf("✅ TalkOneAnswerMore: Stream completed with %d responses", len(responses))
			break
		}
		if err != nil {
			log.Printf("❌ TalkOneAnswerMore: Stream error: %v", err)
			http.Error(w, fmt.Sprintf("Stream error: %v", err), grpcStatusToHTTP(err))
			return
		}

		responses = append(responses, convertTalkResponse(resp))
		log.Printf("📨 TalkOneAnswerMore: Received stream response %d", len(responses))
	}

	writeJSON(w, http.StatusOK, map[string]interface{}{
		"results": responses,
	})
}

func (g *Gateway) handleTalkMoreAnswerOne(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}

	var reqData struct {
		Requests []TalkRequestJSON `json:"requests"`
	}
	if err := decodeJSONBody(w, r, &reqData); err != nil {
		writeDecodeError(w, "TalkMoreAnswerOne", err)
		return
	}

	log.Printf("🔄 TalkMoreAnswerOne: Processing %d client streaming requests", len(reqData.Requests))

	ctx, cancel := context.WithTimeout(r.Context(), defaultCallTimeout)
	defer cancel()

	stream, err := g.client.TalkMoreAnswerOne(ctx)
	if err != nil {
		log.Printf("❌ TalkMoreAnswerOne: gRPC stream failed: %v", err)
		http.Error(w, fmt.Sprintf("gRPC error: %v", err), grpcStatusToHTTP(err))
		return
	}

	log.Printf("📤 TalkMoreAnswerOne: Sending %d requests to gRPC server", len(reqData.Requests))
	for i, req := range reqData.Requests {
		grpcReq := &pb.TalkRequest{
			Data: req.Data,
			Meta: req.Meta,
		}
		if err := stream.Send(grpcReq); err != nil {
			log.Printf("❌ TalkMoreAnswerOne: Send error at request %d: %v", i+1, err)
			http.Error(w, fmt.Sprintf("Send error: %v", err), grpcStatusToHTTP(err))
			return
		}
		log.Printf("📨 TalkMoreAnswerOne: Sent request %d/%d", i+1, len(reqData.Requests))
	}

	log.Printf("📥 TalkMoreAnswerOne: Closing stream and waiting for response")
	resp, err := stream.CloseAndRecv()
	if err != nil {
		log.Printf("❌ TalkMoreAnswerOne: CloseAndRecv error: %v", err)
		http.Error(w, fmt.Sprintf("Receive error: %v", err), grpcStatusToHTTP(err))
		return
	}

	log.Printf("✅ TalkMoreAnswerOne: Received response with status %d", resp.Status)
	writeJSON(w, http.StatusOK, convertTalkResponse(resp))
	log.Printf("🎉 TalkMoreAnswerOne: Response sent successfully")
}

func (g *Gateway) handleTalkBidirectional(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}

	var reqData struct {
		Requests []TalkRequestJSON `json:"requests"`
	}
	if err := decodeJSONBody(w, r, &reqData); err != nil {
		writeDecodeError(w, "TalkBidirectional", err)
		return
	}

	log.Printf("🔄 TalkBidirectional: Processing %d bidirectional streaming requests", len(reqData.Requests))

	ctx, cancel := context.WithTimeout(r.Context(), defaultCallTimeout)
	defer cancel()

	stream, err := g.client.TalkBidirectional(ctx)
	if err != nil {
		log.Printf("❌ TalkBidirectional: gRPC stream failed: %v", err)
		http.Error(w, fmt.Sprintf("gRPC error: %v", err), grpcStatusToHTTP(err))
		return
	}

	log.Printf("📤 TalkBidirectional: Sending %d requests to gRPC server", len(reqData.Requests))
	for i, req := range reqData.Requests {
		grpcReq := &pb.TalkRequest{
			Data: req.Data,
			Meta: req.Meta,
		}
		if err := stream.Send(grpcReq); err != nil {
			log.Printf("❌ TalkBidirectional: Send error at request %d: %v", i+1, err)
			http.Error(w, fmt.Sprintf("Send error: %v", err), grpcStatusToHTTP(err))
			return
		}
		log.Printf("📨 TalkBidirectional: Sent request %d/%d", i+1, len(reqData.Requests))
	}

	if err := stream.CloseSend(); err != nil {
		log.Printf("❌ TalkBidirectional: CloseSend error: %v", err)
		http.Error(w, fmt.Sprintf("CloseSend error: %v", err), grpcStatusToHTTP(err))
		return
	}

	log.Printf("📥 TalkBidirectional: Receiving responses from gRPC server")
	responses := make([]TalkResponseJSON, 0)
	for {
		resp, err := stream.Recv()
		if err == io.EOF {
			log.Printf("📄 TalkBidirectional: Finished receiving (EOF)")
			break
		}
		if err != nil {
			log.Printf("❌ TalkBidirectional: Receive error: %v", err)
			http.Error(w, fmt.Sprintf("Receive error: %v", err), grpcStatusToHTTP(err))
			return
		}
		responses = append(responses, convertTalkResponse(resp))
		log.Printf("📩 TalkBidirectional: Received response %d with status %d", len(responses), resp.Status)
	}

	log.Printf("✅ TalkBidirectional: Received total %d responses", len(responses))
	writeJSON(w, http.StatusOK, map[string]interface{}{
		"results": responses,
	})
	log.Printf("🎉 TalkBidirectional: Response sent successfully")
}
