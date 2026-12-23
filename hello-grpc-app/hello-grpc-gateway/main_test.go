package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"

	pb "hello-grpc/hello-grpc-gateway/common/pb"

	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
)

type mockLandingClient struct {
	talkFn              func(ctx context.Context, in *pb.TalkRequest, opts ...grpc.CallOption) (*pb.TalkResponse, error)
	talkOneAnswerMoreFn func(ctx context.Context, in *pb.TalkRequest, opts ...grpc.CallOption) (grpc.ServerStreamingClient[pb.TalkResponse], error)
	talkMoreAnswerOneFn func(ctx context.Context, opts ...grpc.CallOption) (grpc.ClientStreamingClient[pb.TalkRequest, pb.TalkResponse], error)
	talkBidirectionalFn func(ctx context.Context, opts ...grpc.CallOption) (grpc.BidiStreamingClient[pb.TalkRequest, pb.TalkResponse], error)
}

func (m *mockLandingClient) Talk(ctx context.Context, in *pb.TalkRequest, opts ...grpc.CallOption) (*pb.TalkResponse, error) {
	return m.talkFn(ctx, in, opts...)
}

func (m *mockLandingClient) TalkOneAnswerMore(ctx context.Context, in *pb.TalkRequest, opts ...grpc.CallOption) (grpc.ServerStreamingClient[pb.TalkResponse], error) {
	return m.talkOneAnswerMoreFn(ctx, in, opts...)
}

func (m *mockLandingClient) TalkMoreAnswerOne(ctx context.Context, opts ...grpc.CallOption) (grpc.ClientStreamingClient[pb.TalkRequest, pb.TalkResponse], error) {
	return m.talkMoreAnswerOneFn(ctx, opts...)
}

func (m *mockLandingClient) TalkBidirectional(ctx context.Context, opts ...grpc.CallOption) (grpc.BidiStreamingClient[pb.TalkRequest, pb.TalkResponse], error) {
	return m.talkBidirectionalFn(ctx, opts...)
}

type fakeClientStream struct {
	ctx context.Context
}

func (f *fakeClientStream) Header() (metadata.MD, error) { return nil, nil }
func (f *fakeClientStream) Trailer() metadata.MD         { return nil }
func (f *fakeClientStream) CloseSend() error             { return nil }
func (f *fakeClientStream) Context() context.Context     { return f.ctx }
func (f *fakeClientStream) SendMsg(any) error            { return nil }
func (f *fakeClientStream) RecvMsg(any) error            { return nil }

type mockServerStream struct {
	fakeClientStream
	responses []*pb.TalkResponse
	err       error
	idx       int
}

func (m *mockServerStream) Recv() (*pb.TalkResponse, error) {
	if m.idx < len(m.responses) {
		r := m.responses[m.idx]
		m.idx++
		return r, nil
	}
	if m.err != nil {
		return nil, m.err
	}
	return nil, io.EOF
}

type mockClientStream struct {
	fakeClientStream
	sent     []*pb.TalkRequest
	response *pb.TalkResponse
	sendErr  error
	recvErr  error
}

func (m *mockClientStream) Send(req *pb.TalkRequest) error {
	if m.sendErr != nil {
		return m.sendErr
	}
	m.sent = append(m.sent, req)
	return nil
}

func (m *mockClientStream) CloseAndRecv() (*pb.TalkResponse, error) {
	if m.recvErr != nil {
		return nil, m.recvErr
	}
	return m.response, nil
}

type mockBidiStream struct {
	fakeClientStream
	sent      []*pb.TalkRequest
	responses []*pb.TalkResponse
	sendErr   error
	recvErr   error
	idx       int
}

func (m *mockBidiStream) Send(req *pb.TalkRequest) error {
	if m.sendErr != nil {
		return m.sendErr
	}
	m.sent = append(m.sent, req)
	return nil
}

func (m *mockBidiStream) Recv() (*pb.TalkResponse, error) {
	if m.idx < len(m.responses) {
		r := m.responses[m.idx]
		m.idx++
		return r, nil
	}
	if m.recvErr != nil {
		return nil, m.recvErr
	}
	return nil, io.EOF
}

func sampleTalkResponse(id int64, hello string) *pb.TalkResponse {
	return &pb.TalkResponse{
		Status: 200,
		Results: []*pb.TalkResult{
			{
				Id:   id,
				Type: pb.ResultType_OK,
				Kv: map[string]string{
					"data": hello,
					"meta": "GO",
				},
			},
		},
	}
}

func TestHandleTalk(t *testing.T) {
	mock := &mockLandingClient{
		talkFn: func(ctx context.Context, in *pb.TalkRequest, opts ...grpc.CallOption) (*pb.TalkResponse, error) {
			if in.Data != "1" || in.Meta != "TEST" {
				return nil, status.Error(codes.InvalidArgument, "unexpected request")
			}
			return sampleTalkResponse(101, "Hello"), nil
		},
	}
	handler := newGatewayHandler(&Gateway{client: mock})

	t.Run("success", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodPost, "/api/talk", bytes.NewBufferString(`{"data":"1","meta":"TEST"}`))
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)

		if rec.Code != http.StatusOK {
			t.Fatalf("expected 200, got %d: %s", rec.Code, rec.Body.String())
		}
		var got TalkResponseJSON
		if err := json.Unmarshal(rec.Body.Bytes(), &got); err != nil {
			t.Fatalf("failed to decode response: %v", err)
		}
		if got.Status != 200 || len(got.Results) != 1 {
			t.Fatalf("unexpected response: %+v", got)
		}
	})

	t.Run("method not allowed", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/api/talk", nil)
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)

		if rec.Code != http.StatusMethodNotAllowed {
			t.Fatalf("expected 405, got %d", rec.Code)
		}
	})

	t.Run("invalid json", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodPost, "/api/talk", bytes.NewBufferString(`{bad`))
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)

		if rec.Code != http.StatusBadRequest {
			t.Fatalf("expected 400, got %d", rec.Code)
		}
	})

	t.Run("grpc error status mapping", func(t *testing.T) {
		errClient := &mockLandingClient{
			talkFn: func(ctx context.Context, in *pb.TalkRequest, opts ...grpc.CallOption) (*pb.TalkResponse, error) {
				return nil, status.Error(codes.Unavailable, "backend down")
			},
		}
		h := newGatewayHandler(&Gateway{client: errClient})
		req := httptest.NewRequest(http.MethodPost, "/api/talk", bytes.NewBufferString(`{"data":"1","meta":"TEST"}`))
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)

		if rec.Code != http.StatusServiceUnavailable {
			t.Fatalf("expected 503, got %d", rec.Code)
		}
	})
}

func TestHandleTalkOneAnswerMore(t *testing.T) {
	mock := &mockLandingClient{
		talkOneAnswerMoreFn: func(ctx context.Context, in *pb.TalkRequest, opts ...grpc.CallOption) (grpc.ServerStreamingClient[pb.TalkResponse], error) {
			return &mockServerStream{
				fakeClientStream: fakeClientStream{ctx: ctx},
				responses: []*pb.TalkResponse{
					sampleTalkResponse(1, "Hello"),
					sampleTalkResponse(2, "Bonjour"),
				},
			}, nil
		},
	}
	handler := newGatewayHandler(&Gateway{client: mock})

	req := httptest.NewRequest(http.MethodPost, "/api/talkOneAnswerMore", bytes.NewBufferString(`{"data":"0,1","meta":"TEST"}`))
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", rec.Code, rec.Body.String())
	}

	var payload struct {
		Results []TalkResponseJSON `json:"results"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &payload); err != nil {
		t.Fatalf("failed to decode response: %v", err)
	}
	if len(payload.Results) != 2 {
		t.Fatalf("expected 2 results, got %d", len(payload.Results))
	}
}

func TestHandleTalkMoreAnswerOne(t *testing.T) {
	stream := &mockClientStream{
		response: sampleTalkResponse(42, "Merged"),
	}
	mock := &mockLandingClient{
		talkMoreAnswerOneFn: func(ctx context.Context, opts ...grpc.CallOption) (grpc.ClientStreamingClient[pb.TalkRequest, pb.TalkResponse], error) {
			stream.ctx = ctx
			return stream, nil
		},
	}
	handler := newGatewayHandler(&Gateway{client: mock})

	req := httptest.NewRequest(http.MethodPost, "/api/talkMoreAnswerOne", bytes.NewBufferString(`{"requests":[{"data":"0","meta":"TEST"},{"data":"1","meta":"TEST"}]}`))
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	if len(stream.sent) != 2 {
		t.Fatalf("expected 2 sent requests, got %d", len(stream.sent))
	}

	var got TalkResponseJSON
	if err := json.Unmarshal(rec.Body.Bytes(), &got); err != nil {
		t.Fatalf("failed to decode response: %v", err)
	}
	if got.Status != 200 || len(got.Results) != 1 {
		t.Fatalf("unexpected response: %+v", got)
	}
}

func TestHandleTalkBidirectional(t *testing.T) {
	stream := &mockBidiStream{
		responses: []*pb.TalkResponse{
			sampleTalkResponse(10, "Hello"),
			sampleTalkResponse(20, "Hola"),
		},
	}
	mock := &mockLandingClient{
		talkBidirectionalFn: func(ctx context.Context, opts ...grpc.CallOption) (grpc.BidiStreamingClient[pb.TalkRequest, pb.TalkResponse], error) {
			stream.ctx = ctx
			return stream, nil
		},
	}
	handler := newGatewayHandler(&Gateway{client: mock})

	req := httptest.NewRequest(http.MethodPost, "/api/talkBidirectional", bytes.NewBufferString(`{"requests":[{"data":"0","meta":"TEST"},{"data":"2","meta":"TEST"}]}`))
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	if len(stream.sent) != 2 {
		t.Fatalf("expected 2 sent requests, got %d", len(stream.sent))
	}

	var raw map[string]json.RawMessage
	if err := json.Unmarshal(rec.Body.Bytes(), &raw); err != nil {
		t.Fatalf("failed to decode response: %v", err)
	}
	if _, ok := raw["results"]; !ok {
		t.Fatalf("expected JSON key 'results', got keys: %v", raw)
	}
	if _, hasOldKey := raw["responses"]; hasOldKey {
		t.Fatalf("unexpected legacy JSON key 'responses'")
	}

	var results []TalkResponseJSON
	if err := json.Unmarshal(raw["results"], &results); err != nil {
		t.Fatalf("failed to decode results array: %v", err)
	}
	if len(results) != 2 {
		t.Fatalf("expected 2 results, got %d", len(results))
	}
}

func TestCORSMiddleware(t *testing.T) {
	handler := newGatewayHandler(&Gateway{client: &mockLandingClient{}})

	t.Run("default allows localhost origin", func(t *testing.T) {
		t.Setenv("CORS_ALLOWED_ORIGIN", "")
		req := httptest.NewRequest(http.MethodOptions, "/api/talk", nil)
		req.Header.Set("Origin", "http://localhost:8080")
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)

		if rec.Code != http.StatusNoContent {
			t.Fatalf("expected 204, got %d", rec.Code)
		}
		if got := rec.Header().Get("Access-Control-Allow-Origin"); got != "http://localhost:8080" {
			t.Fatalf("expected echoed localhost origin, got %q", got)
		}
	})

	t.Run("configured origin", func(t *testing.T) {
		t.Setenv("CORS_ALLOWED_ORIGIN", "https://app.example.com")
		req := httptest.NewRequest(http.MethodOptions, "/api/talk", nil)
		req.Header.Set("Origin", "https://app.example.com")
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)

		if got := rec.Header().Get("Access-Control-Allow-Origin"); got != "https://app.example.com" {
			t.Fatalf("expected configured origin, got %q", got)
		}
	})
}
