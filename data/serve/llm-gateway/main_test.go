package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"log/slog"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

var testClient = &http.Client{Timeout: 5 * time.Second}

func checkStatus(t *testing.T, resp *http.Response, err error, want int) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != want {
		resp.Body.Close()
		t.Fatalf("%s %s: status %d, want %d", resp.Request.Method, resp.Request.URL.Path, resp.StatusCode, want)
	}
}

func discardLogger() *slog.Logger {
	return slog.New(slog.NewJSONHandler(io.Discard, nil))
}

func sha256Hex(s string) string {
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

func TestParseKeysValidation(t *testing.T) {
	validToken := "sk-live-0123456789abcdef0123456789abcdef"
	validHash := sha256Hex(validToken)

	cases := []struct {
		name    string
		input   string
		wantErr bool
	}{
		{
			name:  "valid hashed key with defaults",
			input: `{"keys":[{"name":"alice","tokenSha256":"` + validHash + `","models":["*"]}]}`,
		},
		{
			name:  "valid raw token with explicit limits",
			input: `{"keys":[{"name":"bob","token":"` + validToken + `","models":["qwen4-*"],"backends":["armatus"],"maxConcurrent":3,"rpm":12}]}`,
		},
		{
			name:    "empty keys array rejected",
			input:   `{"keys":[]}`,
			wantErr: true,
		},
		{
			name:    "unknown field rejected",
			input:   `{"keys":[{"name":"alice","tokenSha256":"` + validHash + `","model":["*"]}]}`,
			wantErr: true,
		},
		{
			name:    "short raw token rejected",
			input:   `{"keys":[{"name":"alice","token":"too-short","models":["*"]}]}`,
			wantErr: true,
		},
		{
			name:    "both token and tokenSha256 rejected",
			input:   `{"keys":[{"name":"alice","token":"` + validToken + `","tokenSha256":"` + validHash + `","models":["*"]}]}`,
			wantErr: true,
		},
		{
			name:    "neither token nor tokenSha256 rejected",
			input:   `{"keys":[{"name":"alice","models":["*"]}]}`,
			wantErr: true,
		},
		{
			name:    "bad hash length rejected",
			input:   `{"keys":[{"name":"alice","tokenSha256":"deadbeef","models":["*"]}]}`,
			wantErr: true,
		},
		{
			name:    "empty models rejected",
			input:   `{"keys":[{"name":"alice","tokenSha256":"` + validHash + `","models":[]}]}`,
			wantErr: true,
		},
		{
			name:    "explicit empty backends rejected",
			input:   `{"keys":[{"name":"alice","tokenSha256":"` + validHash + `","models":["*"],"backends":[]}]}`,
			wantErr: true,
		},
		{
			name:    "non-positive maxConcurrent rejected",
			input:   `{"keys":[{"name":"alice","tokenSha256":"` + validHash + `","models":["*"],"maxConcurrent":0}]}`,
			wantErr: true,
		},
		{
			name:    "non-positive rpm rejected",
			input:   `{"keys":[{"name":"alice","tokenSha256":"` + validHash + `","models":["*"],"rpm":-5}]}`,
			wantErr: true,
		},
		{
			name: "duplicate token rejected",
			input: `{"keys":[` +
				`{"name":"alice","token":"` + validToken + `","models":["*"]},` +
				`{"name":"bob","tokenSha256":"` + validHash + `","models":["*"]}` +
				`]}`,
			wantErr: true,
		},
		{
			name: "duplicate name rejected",
			input: `{"keys":[` +
				`{"name":"alice","tokenSha256":"` + validHash + `","models":["*"]},` +
				`{"name":"alice","tokenSha256":"` + sha256Hex("another-long-secret-token-0123456789") + `","models":["*"]}` +
				`]}`,
			wantErr: true,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			keys, err := ParseKeys([]byte(tc.input))
			if tc.wantErr {
				if err == nil {
					t.Fatalf("expected error, got %d keys", len(keys))
				}
				return
			}
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			if len(keys) == 0 {
				t.Fatalf("expected parsed keys")
			}
		})
	}
}

func TestGatewayRoutingAuthFilteringAndStreaming(t *testing.T) {
	var (
		mu               sync.Mutex
		armatusAuth      string
		armatusHost      string
		armatusModel     string
		apcBody, apcAuth string
		apcHost          string
		armatusOnline    atomic.Bool
		streamReleaseCh  = make(chan struct{})
	)
	armatusOnline.Store(true)

	armatus := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !armatusOnline.Load() {
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		switch r.URL.Path {
		case "/v1/models":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"object":"list","data":[{"id":"qwen4-35b-a3b-q6kxl","object":"model"},{"id":"shared-model","object":"model"}]}`))
		case "/v1/chat/completions":
			body, _ := io.ReadAll(r.Body)
			var req struct {
				Model  string `json:"model"`
				Stream bool   `json:"stream"`
			}
			_ = json.Unmarshal(body, &req)
			mu.Lock()
			armatusAuth = r.Header.Get("Authorization")
			armatusHost = r.Host
			armatusModel = req.Model
			mu.Unlock()

			if req.Stream {
				w.Header().Set("Content-Type", "text/event-stream")
				flusher := w.(http.Flusher)
				_, _ = w.Write([]byte("data: {\"choices\":[{\"delta\":{\"content\":\"hel\"}}]}\n\n"))
				flusher.Flush()
				select {
				case <-streamReleaseCh:
				case <-r.Context().Done():
					return
				}
				_, _ = w.Write([]byte("data: {\"choices\":[{\"delta\":{\"content\":\"lo\"}}]}\n\n"))
				_, _ = w.Write([]byte("data: [DONE]\n\n"))
				flusher.Flush()
				return
			}

			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"id":"chatcmpl-armatus","model":"` + req.Model + `","backend":"armatus"}`))
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer armatus.Close()

	apc := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/v1/models":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"object":"list","data":[{"id":"qwen3-coder-q4km","object":"model"},{"id":"shared-model","object":"model"}]}`))
		case "/v1/chat/completions":
			body, _ := io.ReadAll(r.Body)
			var req struct {
				Model string `json:"model"`
			}
			_ = json.Unmarshal(body, &req)
			mu.Lock()
			apcBody = string(body)
			apcAuth = r.Header.Get("Authorization")
			apcHost = r.Host
			mu.Unlock()
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"id":"chatcmpl-apc","model":"` + req.Model + `","backend":"apc"}`))
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer apc.Close()

	// Offline backend to verify graceful hiding.
	deadServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	deadURL := deadServer.URL
	deadServer.Close()

	cfgJSON := `{
		"listen": "127.0.0.1:0",
		"pollInterval": "1h",
		"probeTimeout": "500ms",
		"upstreamTimeout": "5s",
		"maxRequestBytes": 512,
		"backends": [
			{"name": "armatus", "url": "` + armatus.URL + `", "hostHeader": "armatus.tailnet.0x04.cc", "priority": 100, "maxConcurrent": 2},
			{"name": "apc", "url": "` + apc.URL + `", "priority": 200, "maxConcurrent": 2},
			{"name": "offline", "url": "` + deadURL + `", "priority": 300}
		]
	}`
	cfg, err := ParseConfig([]byte(cfgJSON))
	if err != nil {
		t.Fatalf("ParseConfig: %v", err)
	}
	cfg.RefreshCooldown = 0 // allow immediate on-demand refresh in test

	adminToken := "sk-admin-0123456789abcdef0123456789abcdef"
	friendToken := "sk-friend-0123456789abcdef0123456789abcde"
	keysJSON := `{
		"keys": [
			{"name": "admin", "tokenSha256": "` + sha256Hex(adminToken) + `", "models": ["*"], "backends": ["*"], "maxConcurrent": 2, "rpm": 20},
			{"name": "friend", "token": "` + friendToken + `", "models": ["qwen4-*"], "backends": ["armatus"], "maxConcurrent": 1, "rpm": 10}
		]
	}`
	keys, err := ParseKeys([]byte(keysJSON))
	if err != nil {
		t.Fatalf("ParseKeys: %v", err)
	}

	gw := NewGateway(context.Background(), cfg, keys, discardLogger())
	gw.refresh(context.Background(), true)
	srv := httptest.NewServer(gw.Handler())
	defer srv.Close()

	// 1. Healthz is unauthenticated and returns 200.
	resp, err := testClient.Get(srv.URL + "/healthz")
	checkStatus(t, resp, err, http.StatusOK)
	resp.Body.Close()

	// 2. Unauthenticated /v1/models rejected with 401.
	resp, err = testClient.Get(srv.URL + "/v1/models")
	checkStatus(t, resp, err, http.StatusUnauthorized)
	resp.Body.Close()

	// 3. Admin sees deduplicated union of online backends (3 models, offline hidden).
	req, _ := http.NewRequest(http.MethodGet, srv.URL+"/v1/models", nil)
	req.Header.Set("Authorization", "Bearer "+adminToken)
	resp, err = testClient.Do(req)
	checkStatus(t, resp, err, http.StatusOK)
	var listResp struct {
		Object string `json:"object"`
		Data   []struct {
			ID string `json:"id"`
		} `json:"data"`
	}
	_ = json.NewDecoder(resp.Body).Decode(&listResp)
	resp.Body.Close()
	if listResp.Object != "list" || len(listResp.Data) != 3 {
		t.Fatalf("expected 3 deduplicated models for admin, got %+v", listResp)
	}

	// 4. Friend sees only qwen4-35b-a3b-q6kxl.
	req, _ = http.NewRequest(http.MethodGet, srv.URL+"/v1/models", nil)
	req.Header.Set("Authorization", "Bearer "+friendToken)
	resp, err = testClient.Do(req)
	checkStatus(t, resp, err, http.StatusOK)
	listResp.Data = nil
	_ = json.NewDecoder(resp.Body).Decode(&listResp)
	resp.Body.Close()
	if len(listResp.Data) != 1 || listResp.Data[0].ID != "qwen4-35b-a3b-q6kxl" {
		t.Fatalf("expected only qwen4-35b-a3b-q6kxl for friend, got %+v", listResp.Data)
	}

	// 5. Friend forbidden from apc model.
	req, _ = http.NewRequest(http.MethodPost, srv.URL+"/v1/chat/completions", strings.NewReader(`{"model":"qwen3-coder-q4km","messages":[]}`))
	req.Header.Set("Authorization", "Bearer "+friendToken)
	resp, err = testClient.Do(req)
	checkStatus(t, resp, err, http.StatusForbidden)
	resp.Body.Close()

	// 6. Routing to armatus strips Authorization and rewrites Host to configured hostHeader.
	req, _ = http.NewRequest(http.MethodPost, srv.URL+"/v1/chat/completions", strings.NewReader(`{"model":"qwen4-35b-a3b-q6kxl","messages":[]}`))
	req.Header.Set("Authorization", "Bearer "+friendToken)
	resp, err = testClient.Do(req)
	checkStatus(t, resp, err, http.StatusOK)
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if !strings.Contains(string(body), `"backend":"armatus"`) {
		t.Fatalf("unexpected armatus body: %s", body)
	}
	mu.Lock()
	if armatusAuth != "" {
		t.Fatalf("Authorization header leaked upstream: %q", armatusAuth)
	}
	if armatusHost != "armatus.tailnet.0x04.cc" {
		t.Fatalf("expected rewritten Host header, got %q", armatusHost)
	}
	mu.Unlock()

	// 7. Priority tie-breaking routes shared-model to armatus (priority 100), while explicit apc/shared-model routes to apc and strips prefix!
	req, _ = http.NewRequest(http.MethodPost, srv.URL+"/v1/chat/completions", strings.NewReader(`{"model":"shared-model","messages":[]}`))
	req.Header.Set("Authorization", "Bearer "+adminToken)
	resp, err = testClient.Do(req)
	checkStatus(t, resp, err, http.StatusOK)
	body, _ = io.ReadAll(resp.Body)
	resp.Body.Close()
	if !strings.Contains(string(body), `"backend":"armatus"`) {
		t.Fatalf("expected priority tie-breaker to pick armatus, got: %s", body)
	}

	req, _ = http.NewRequest(http.MethodPost, srv.URL+"/v1/chat/completions", strings.NewReader(`{"model":"apc/shared-model","messages":[]}`))
	req.Header.Set("Authorization", "Bearer "+adminToken)
	resp, err = testClient.Do(req)
	checkStatus(t, resp, err, http.StatusOK)
	body, _ = io.ReadAll(resp.Body)
	resp.Body.Close()
	if !strings.Contains(string(body), `"backend":"apc"`) || !strings.Contains(string(body), `"model":"shared-model"`) {
		t.Fatalf("expected explicit backend routing with rewritten model, got: %s", body)
	}
	mu.Lock()
	if apcAuth != "" || apcHost == "" {
		t.Fatalf("apc upstream headers unexpected: auth=%q host=%q", apcAuth, apcHost)
	}
	mu.Unlock()

	for _, format := range []string{`{"type":"json_object"}`, `{"type":"json_schema","json_schema":{"name":"item","schema":{"type":"object"}}}`} {
		req, _ := http.NewRequest(http.MethodPost, srv.URL+"/v1/chat/completions", strings.NewReader(`{"model":"apc/shared-model","response_format":`+format+`}`))
		req.Header.Set("Authorization", "Bearer "+adminToken)
		resp, err := testClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		mu.Lock()
		got := apcBody
		mu.Unlock()
		if resp.StatusCode != 200 || !strings.Contains(got, format) {
			t.Fatalf("structured chat: %d %s", resp.StatusCode, got)
		}
	}

	// 8. SSE streaming flushes chunk 1 immediately AND enforces per-key concurrency cap while stream is open.
	streamReq, _ := http.NewRequest(http.MethodPost, srv.URL+"/v1/chat/completions", strings.NewReader(`{"model":"qwen4-35b-a3b-q6kxl","stream":true}`))
	streamReq.Header.Set("Authorization", "Bearer "+friendToken)
	streamResp, err := testClient.Do(streamReq)
	checkStatus(t, streamResp, err, http.StatusOK)
	defer streamResp.Body.Close()
	reader := bufio.NewReader(streamResp.Body)
	firstLine, err := reader.ReadString('\n')
	if err != nil || !strings.Contains(firstLine, `"hel"`) {
		t.Fatalf("expected immediate first SSE chunk, got %q err=%v", firstLine, err)
	}

	// While friend's single slot (maxConcurrent=1) is held, a second request must return 429.
	req2, _ := http.NewRequest(http.MethodPost, srv.URL+"/v1/chat/completions", strings.NewReader(`{"model":"qwen4-35b-a3b-q6kxl"}`))
	req2.Header.Set("Authorization", "Bearer "+friendToken)
	resp2, err := testClient.Do(req2)
	checkStatus(t, resp2, err, http.StatusTooManyRequests)
	resp2.Body.Close()

	// Release stream and read completion.
	close(streamReleaseCh)
	rest, _ := io.ReadAll(reader)
	streamResp.Body.Close()
	if !strings.Contains(string(rest), "[DONE]") {
		t.Fatalf("expected [DONE] in stream tail, got %q", string(rest))
	}

	// 9. Oversized body rejected with 413.
	bigPayload := `{"model":"qwen4-35b-a3b-q6kxl","padding":"` + strings.Repeat("a", 600) + `"}`
	req, _ = http.NewRequest(http.MethodPost, srv.URL+"/v1/chat/completions", strings.NewReader(bigPayload))
	req.Header.Set("Authorization", "Bearer "+adminToken)
	resp, err = testClient.Do(req)
	checkStatus(t, resp, err, http.StatusRequestEntityTooLarge)
	resp.Body.Close()

	// 10. Unknown endpoint returns 404.
	req, _ = http.NewRequest(http.MethodGet, srv.URL+"/v1/internal/admin", nil)
	req.Header.Set("Authorization", "Bearer "+adminToken)
	resp, err = testClient.Do(req)
	checkStatus(t, resp, err, http.StatusNotFound)
	resp.Body.Close()

	// 11. Backend going offline removes its models on refresh.
	armatusOnline.Store(false)
	req, _ = http.NewRequest(http.MethodGet, srv.URL+"/v1/models", nil)
	req.Header.Set("Authorization", "Bearer "+friendToken)
	resp, err = testClient.Do(req)
	checkStatus(t, resp, err, http.StatusOK)
	listResp.Data = nil
	_ = json.NewDecoder(resp.Body).Decode(&listResp)
	resp.Body.Close()
	if len(listResp.Data) != 0 {
		t.Fatalf("expected 0 models after armatus went offline, got %+v", listResp.Data)
	}
	mu.Lock()
	if armatusModel != "qwen4-35b-a3b-q6kxl" {
		t.Fatalf("expected last armatus model qwen4-35b-a3b-q6kxl, got %q", armatusModel)
	}
	mu.Unlock()
}

func TestGatewayRPMRateLimiting(t *testing.T) {
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/v1/models":
			_, _ = w.Write([]byte(`{"object":"list","data":[{"id":"test-model","object":"model"}]}`))
		case "/v1/chat/completions":
			_, _ = w.Write([]byte(`{"ok":true}`))
		}
	}))
	defer backend.Close()

	cfg, err := ParseConfig([]byte(`{"backends":[{"name":"b","url":"` + backend.URL + `"}]}`))
	if err != nil {
		t.Fatalf("ParseConfig: %v", err)
	}
	token := "sk-rpm-0123456789abcdef0123456789abcdef"
	keys, err := ParseKeys([]byte(`{"keys":[{"name":"limited","token":"` + token + `","models":["*"],"rpm":2,"maxConcurrent":4}]}`))
	if err != nil {
		t.Fatalf("ParseKeys: %v", err)
	}

	gw := NewGateway(context.Background(), cfg, keys, discardLogger())
	now := time.Date(2026, 12, 11, 12, 0, 0, 0, time.UTC)
	var elapsed atomic.Int64
	gw.nowFunc = func() time.Time { return now.Add(time.Duration(elapsed.Load())) }
	gw.refresh(context.Background(), true)

	srv := httptest.NewServer(gw.Handler())
	defer srv.Close()

	post := func() int {
		req, _ := http.NewRequest(http.MethodPost, srv.URL+"/v1/chat/completions", bytes.NewBufferString(`{"model":"test-model"}`))
		req.Header.Set("Authorization", "Bearer "+token)
		resp, err := testClient.Do(req)
		if err != nil {
			t.Fatalf("request failed: %v", err)
		}
		resp.Body.Close()
		return resp.StatusCode
	}

	if got := post(); got != http.StatusOK {
		t.Fatalf("req 1: expected 200, got %d", got)
	}
	if got := post(); got != http.StatusOK {
		t.Fatalf("req 2: expected 200, got %d", got)
	}
	if got := post(); got != http.StatusTooManyRequests {
		t.Fatalf("req 3: expected 429, got %d", got)
	}

	// Advance past the 60s sliding window; requests succeed again.
	elapsed.Store(int64(61 * time.Second))
	if got := post(); got != http.StatusOK {
		t.Fatalf("req 4 after window: expected 200, got %d", got)
	}
}

func TestGatewayImageGenerations(t *testing.T) {
	var (
		mu          sync.Mutex
		gotPath     string
		gotHost     string
		gotAuth     string
		gotModel    string
		backendHits int
	)

	armatus := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/v1/models":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"object":"list","data":[{"id":"qwen4-35b-a3b-iq3s","object":"model"},{"id":"qwen-image-2.1-turbo","object":"model"}]}`))
		case "/v1/images/generations":
			body, _ := io.ReadAll(r.Body)
			var req struct {
				Model string `json:"model"`
			}
			_ = json.Unmarshal(body, &req)
			mu.Lock()
			gotPath = r.URL.Path
			gotHost = r.Host
			gotAuth = r.Header.Get("Authorization")
			gotModel = req.Model
			backendHits++
			mu.Unlock()
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"created":1,"data":[{"b64_json":"iVBORw0KGgo="}]}`))
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer armatus.Close()

	cfgJSON := `{
		"listen": "127.0.0.1:0",
		"pollInterval": "1h",
		"probeTimeout": "500ms",
		"upstreamTimeout": "5s",
		"backends": [
			{"name": "armatus", "url": "` + armatus.URL + `", "hostHeader": "armatus.tailnet.0x04.cc", "priority": 100}
		]
	}`
	cfg, err := ParseConfig([]byte(cfgJSON))
	if err != nil {
		t.Fatalf("ParseConfig: %v", err)
	}

	imgToken := "sk-img-0123456789abcdef0123456789abcdef"
	chatOnlyToken := "sk-chat-0123456789abcdef0123456789abcde"
	keysJSON := `{
		"keys": [
			{"name": "img-user", "token": "` + imgToken + `", "models": ["qwen-image-*"], "backends": ["armatus"]},
			{"name": "chat-only", "token": "` + chatOnlyToken + `", "models": ["qwen4-*"], "backends": ["armatus"]}
		]
	}`
	keys, err := ParseKeys([]byte(keysJSON))
	if err != nil {
		t.Fatalf("ParseKeys: %v", err)
	}

	gw := NewGateway(context.Background(), cfg, keys, discardLogger())
	gw.refresh(context.Background(), true)
	srv := httptest.NewServer(gw.Handler())
	defer srv.Close()

	// 1. Default response_format (omitted) routes and strips Authorization + rewrites Host.
	req, _ := http.NewRequest(http.MethodPost, srv.URL+"/v1/images/generations",
		strings.NewReader(`{"model":"qwen-image-2.1-turbo","prompt":"a red apple"}`))
	req.Header.Set("Authorization", "Bearer "+imgToken)
	resp, err := testClient.Do(req)
	checkStatus(t, resp, err, http.StatusOK)
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if !strings.Contains(string(body), `"b64_json"`) {
		t.Fatalf("unexpected image response body: %s", body)
	}
	mu.Lock()
	if gotPath != "/v1/images/generations" || gotHost != "armatus.tailnet.0x04.cc" || gotAuth != "" || gotModel != "qwen-image-2.1-turbo" {
		t.Fatalf("unexpected upstream request: path=%q host=%q auth=%q model=%q", gotPath, gotHost, gotAuth, gotModel)
	}
	mu.Unlock()

	// 2. Explicit backend prefix + b64_json rewrites model field.
	req, _ = http.NewRequest(http.MethodPost, srv.URL+"/v1/images/generations",
		strings.NewReader(`{"model":"armatus/qwen-image-2.1-turbo","prompt":"a blue cup","response_format":"b64_json"}`))
	req.Header.Set("Authorization", "Bearer "+imgToken)
	resp, err = testClient.Do(req)
	checkStatus(t, resp, err, http.StatusOK)
	resp.Body.Close()
	mu.Lock()
	if gotModel != "qwen-image-2.1-turbo" || backendHits != 2 {
		t.Fatalf("expected rewritten model and 2 hits, got model=%q hits=%d", gotModel, backendHits)
	}
	mu.Unlock()

	// 3. response_format=url is rejected with 400 before hitting the backend.
	req, _ = http.NewRequest(http.MethodPost, srv.URL+"/v1/images/generations",
		strings.NewReader(`{"model":"qwen-image-2.1-turbo","prompt":"a red apple","response_format":"url"}`))
	req.Header.Set("Authorization", "Bearer "+imgToken)
	resp, err = testClient.Do(req)
	checkStatus(t, resp, err, http.StatusBadRequest)
	resp.Body.Close()
	mu.Lock()
	if backendHits != 2 {
		t.Fatalf("response_format=url should not reach backend, hits=%d", backendHits)
	}
	mu.Unlock()

	// 4. Key without image model allowlist gets 403.
	req, _ = http.NewRequest(http.MethodPost, srv.URL+"/v1/images/generations",
		strings.NewReader(`{"model":"qwen-image-2.1-turbo","prompt":"a red apple"}`))
	req.Header.Set("Authorization", "Bearer "+chatOnlyToken)
	resp, err = testClient.Do(req)
	checkStatus(t, resp, err, http.StatusForbidden)
	resp.Body.Close()

	// 5. GET /v1/images/generations returns 405.
	req, _ = http.NewRequest(http.MethodGet, srv.URL+"/v1/images/generations", nil)
	req.Header.Set("Authorization", "Bearer "+imgToken)
	resp, err = testClient.Do(req)
	checkStatus(t, resp, err, http.StatusMethodNotAllowed)
	resp.Body.Close()
}

func makeEditMultipart(t *testing.T, fields map[string]string, imageBytes []byte) (*bytes.Buffer, string) {
	t.Helper()
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	for k, v := range fields {
		if err := mw.WriteField(k, v); err != nil {
			t.Fatalf("WriteField %s: %v", k, err)
		}
	}
	if imageBytes != nil {
		fw, err := mw.CreateFormFile("image", "input.png")
		if err != nil {
			t.Fatalf("CreateFormFile: %v", err)
		}
		if _, err := fw.Write(imageBytes); err != nil {
			t.Fatalf("Write image: %v", err)
		}
	}
	if err := mw.Close(); err != nil {
		t.Fatalf("Close multipart: %v", err)
	}
	return &buf, mw.FormDataContentType()
}

func TestJSONInferenceFields(t *testing.T) {
	for _, tc := range []struct {
		body  string
		image bool
		want  string // empty means reject
	}{
		{`{"model":"m","response_format":{"type":"text"}}`, false, "m"},
		{`{"metadata":{"model":"nested"},"model":"east/m"}`, true, "east/m"},
		{`{"response_format":"b64_json","model":"m"}`, true, "m"},
		{`{"model":"m","model":"m"}`, false, ""},
		{`{"Model":"m"}`, false, ""},
		{`{"model":"m","messages":[],"messages":[]}`, false, ""},
		{`{"model":"b/m","prompt":"a","pro\u006dpt":"b"}`, true, ""},
		{`{"model":"m","a":{"x":1},"b":{"x":2}}`, false, "m"},
		{`{"model":"m","Response_Format":"b64_json"}`, true, ""},
		{`{"model":"m","response_format":"b64_json","response_format":"b64_json"}`, true, ""},
		{`{"model":"m","response_format":null}`, true, ""},
		{`{"model":"m","response_format":{}}`, true, ""},
		{`{"model":"m"} {}`, false, ""},
		{`{"model":"m"`, false, ""},
		{`{}`, true, ""},
	} {
		got, err := parseJSONModel([]byte(tc.body), tc.image)
		if got != tc.want || (err != nil) != (tc.want == "") {
			t.Errorf("%s: model=%q err=%v, want %q", tc.body, got, err, tc.want)
		}
	}
}

func TestEditFieldCardinality(t *testing.T) {
	for _, duplicate := range []string{"", "model", "response_format"} {
		var body bytes.Buffer
		w := multipart.NewWriter(&body)
		for _, name := range []string{"model", "response_format"} {
			value := "m"
			if name == "response_format" {
				value = "b64_json"
			}
			if err := w.WriteField(name, value); err != nil {
				t.Fatal(err)
			}
			if name == duplicate {
				if err := w.WriteField(name, value); err != nil {
					t.Fatal(err)
				}
			}
		}
		for _, file := range []string{"a.png", "b.png"} {
			if _, err := w.CreateFormFile("image", file); err != nil {
				t.Fatal(err)
			}
		}
		if err := w.Close(); err != nil {
			t.Fatal(err)
		}
		got, err := parseMultipartImageEditModel(w.FormDataContentType(), body.Bytes())
		if (err != nil) != (duplicate != "") || (err == nil && got != "m") {
			t.Errorf("duplicate=%q: model=%q err=%v", duplicate, got, err)
		}
	}
}

func TestRewriteEditModelPartLength(t *testing.T) {
	body := "--edit\r\nContent-Disposition: form-data; name=\"model\"\r\n" +
		"Content-Length: 10\r\n\r\neast/org/m\r\n--edit--\r\n"
	out, contentType, err := rewriteEditModel([]byte(body), "multipart/form-data; boundary=edit", "org/m")
	if err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest(http.MethodPost, "/v1/images/edits", bytes.NewReader(out))
	req.Header.Set("Content-Type", contentType)
	reader, err := req.MultipartReader()
	if err != nil {
		t.Fatal(err)
	}
	part, err := reader.NextRawPart()
	if err != nil {
		t.Fatal(err)
	}
	model, err := io.ReadAll(part)
	if err != nil {
		t.Fatal(err)
	}
	if length := part.Header.Get("Content-Length"); string(model) != "org/m" || (length != "" && length != "5") {
		t.Fatalf("rewritten model = %q, part Content-Length = %q", model, length)
	}
}

func TestImageEditsRoutingAndValidation(t *testing.T) {
	var (
		mu          sync.Mutex
		gotPath     string
		gotHost     string
		gotAuth     string
		gotPrompt   string
		gotImgBytes []byte
		backendHits int
	)

	armatus := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/v1/models":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"object":"list","data":[{"id":"qwen-image-2.1-turbo","object":"model"}]}`))
		case "/v1/images/edits":
			if err := r.ParseMultipartForm(4 << 20); err != nil {
				w.WriteHeader(http.StatusBadRequest)
				return
			}
			var imgData []byte
			if f, _, err := r.FormFile("image"); err == nil {
				imgData, _ = io.ReadAll(f)
				f.Close()
			}
			mu.Lock()
			gotPath = r.URL.Path
			gotHost = r.Host
			gotAuth = r.Header.Get("Authorization")
			if got := r.FormValue("model"); got != "qwen-image-2.1-turbo" {
				t.Errorf("upstream edit model = %q", got)
			}
			gotPrompt = r.FormValue("prompt")
			gotImgBytes = imgData
			backendHits++
			mu.Unlock()
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"created":1,"data":[{"b64_json":"iVBORw0KGgo="}]}`))
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer armatus.Close()

	cfgJSON := `{
		"listen": "127.0.0.1:0",
		"pollInterval": "1h",
		"probeTimeout": "500ms",
		"upstreamTimeout": "5s",
		"backends": [
			{"name": "armatus", "url": "` + armatus.URL + `", "hostHeader": "armatus.tailnet.0x04.cc", "priority": 100}
		]
	}`
	cfg, err := ParseConfig([]byte(cfgJSON))
	if err != nil {
		t.Fatalf("ParseConfig: %v", err)
	}

	imgToken := "sk-edit-0123456789abcdef0123456789abcdef"
	chatOnlyToken := "sk-chat-0123456789abcdef0123456789abcde"
	keysJSON := `{
		"keys": [
			{"name": "img-user", "token": "` + imgToken + `", "models": ["qwen-image-*"], "backends": ["armatus"]},
			{"name": "chat-only", "token": "` + chatOnlyToken + `", "models": ["qwen4-*"], "backends": ["armatus"]}
		]
	}`
	keys, err := ParseKeys([]byte(keysJSON))
	if err != nil {
		t.Fatalf("ParseKeys: %v", err)
	}

	gw := NewGateway(context.Background(), cfg, keys, discardLogger())
	gw.refresh(context.Background(), true)
	srv := httptest.NewServer(gw.Handler())
	defer srv.Close()

	// 1. Valid multipart edit routes cleanly and preserves binary payload.
	buf, ct := makeEditMultipart(t, map[string]string{
		"model":  "qwen-image-2.1-turbo",
		"prompt": "make the lantern blue",
	}, []byte("PNGDATA"))
	req, _ := http.NewRequest(http.MethodPost, srv.URL+"/v1/images/edits", buf)
	req.Header.Set("Authorization", "Bearer "+imgToken)
	req.Header.Set("Content-Type", ct)
	resp, err := testClient.Do(req)
	checkStatus(t, resp, err, http.StatusOK)
	resp.Body.Close()
	mu.Lock()
	if gotPath != "/v1/images/edits" || gotHost != "armatus.tailnet.0x04.cc" || gotAuth != "" || gotPrompt != "make the lantern blue" || string(gotImgBytes) != "PNGDATA" {
		t.Fatalf("unexpected upstream edit request: path=%q host=%q auth=%q prompt=%q img=%q", gotPath, gotHost, gotAuth, gotPrompt, string(gotImgBytes))
	}
	mu.Unlock()

	// 2. Explicit backend prefix routes cleanly with b64_json.
	buf, ct = makeEditMultipart(t, map[string]string{
		"model":           "armatus/qwen-image-2.1-turbo",
		"prompt":          "add snow",
		"response_format": "b64_json",
	}, []byte("P\x00NG2"))
	req, _ = http.NewRequest(http.MethodPost, srv.URL+"/v1/images/edits", buf)
	req.Header.Set("Authorization", "Bearer "+imgToken)
	req.Header.Set("Content-Type", ct)
	resp, err = testClient.Do(req)
	checkStatus(t, resp, err, http.StatusOK)
	resp.Body.Close()

	mu.Lock()
	if backendHits != 2 || string(gotImgBytes) != "P\x00NG2" || gotPrompt != "add snow" {
		t.Errorf("rewritten edit: hits=%d image=%q prompt=%q", backendHits, gotImgBytes, gotPrompt)
	}
	mu.Unlock()

	// 3. response_format=url is rejected with 400 before hitting backend.
	buf, ct = makeEditMultipart(t, map[string]string{
		"model":           "qwen-image-2.1-turbo",
		"prompt":          "add snow",
		"response_format": "url",
	}, []byte("PNG2"))
	req, _ = http.NewRequest(http.MethodPost, srv.URL+"/v1/images/edits", buf)
	req.Header.Set("Authorization", "Bearer "+imgToken)
	req.Header.Set("Content-Type", ct)
	resp, err = testClient.Do(req)
	checkStatus(t, resp, err, http.StatusBadRequest)
	resp.Body.Close()

	// 4. Non-multipart JSON body or missing model field is rejected with 400.
	req, _ = http.NewRequest(http.MethodPost, srv.URL+"/v1/images/edits",
		strings.NewReader(`{"model":"qwen-image-2.1-turbo","prompt":"x"}`))
	req.Header.Set("Authorization", "Bearer "+imgToken)
	req.Header.Set("Content-Type", "application/json")
	resp, err = testClient.Do(req)
	checkStatus(t, resp, err, http.StatusBadRequest)
	resp.Body.Close()

	// 5. Key without image model allowlist gets 403.
	buf, ct = makeEditMultipart(t, map[string]string{
		"model":  "qwen-image-2.1-turbo",
		"prompt": "add snow",
	}, []byte("PNG2"))
	req, _ = http.NewRequest(http.MethodPost, srv.URL+"/v1/images/edits", buf)
	req.Header.Set("Authorization", "Bearer "+chatOnlyToken)
	req.Header.Set("Content-Type", ct)
	resp, err = testClient.Do(req)
	checkStatus(t, resp, err, http.StatusForbidden)
	resp.Body.Close()

	// 6. GET /v1/images/edits returns 405.
	req, _ = http.NewRequest(http.MethodGet, srv.URL+"/v1/images/edits", nil)
	req.Header.Set("Authorization", "Bearer "+imgToken)
	resp, err = testClient.Do(req)
	checkStatus(t, resp, err, http.StatusMethodNotAllowed)
	resp.Body.Close()
}

func TestSharedDiscovery(t *testing.T) {
	started := make(chan struct{}, 1)
	release := make(chan struct{})
	var calls atomic.Int32
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if calls.Add(1) == 1 {
			started <- struct{}{}
			select {
			case <-release:
			case <-r.Context().Done():
				return
			}
		}
		io.WriteString(w, `{"data":[{"id":"m"}]}`)
	}))
	defer backend.Close()
	cfg, err := ParseConfig([]byte(`{"backends":[{"name":"b","url":"` + backend.URL + `"}]}`))
	if err != nil {
		t.Fatal(err)
	}
	life, stop := context.WithTimeout(context.Background(), 5*time.Second)
	defer stop()
	g := NewGateway(life, cfg, nil, discardLogger())
	caller, cancel := context.WithCancel(life)
	defer cancel()
	returned := make(chan struct{})
	go func() { g.refresh(caller, false); close(returned) }()
	select {
	case <-started:
	case <-life.Done():
		t.Fatal("probe did not start")
	}
	cancel()
	select {
	case <-returned:
	case <-life.Done():
		t.Fatal("canceled waiter did not return")
	}
	var wg sync.WaitGroup
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func() { defer wg.Done(); g.refresh(life, false) }()
	}
	close(release)
	wg.Wait()
	g.refresh(life, false)
	key := &APIKey{Models: []string{"*"}, Backends: []string{"*"}}
	if calls.Load() != 1 || len(g.listVisibleModels(key)) != 1 {
		t.Fatalf("expected one shared successful probe, got %d calls", calls.Load())
	}
}

func TestDiscoveryEnvelopes(t *testing.T) {
	catalog := func(n int) string {
		return `{"data":[` + strings.Repeat(`{"id":"m"},`, n-1) + `{"id":"m"}]}`
	}
	for _, tc := range []struct {
		body   string
		online bool
		count  int
	}{
		{`{}`, false, 0}, {`{"data":null}`, false, 0}, {`{"data":[]}`, true, 0},
		{catalog(32), true, 1}, {catalog(33), false, 0},
		{`{"data":[{}]}`, false, 0}, {`{"data":[{},{"id":"m"},{"id":"m"}]}`, true, 1},
	} {
		t.Run(tc.body, func(t *testing.T) {
			b := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { io.WriteString(w, tc.body) }))
			defer b.Close()
			cfg, err := ParseConfig([]byte(`{"backends":[{"name":"b","url":"` + b.URL + `"}]}`))
			if err != nil {
				t.Fatal(err)
			}
			g := NewGateway(context.Background(), cfg, nil, discardLogger())
			state := g.probeBackend(context.Background(), cfg.Backends[0])
			if state.Online != tc.online || len(state.Models) != tc.count {
				t.Fatalf("unexpected state: %+v", state)
			}
		})
	}
}

func TestListenPort(t *testing.T) {
	for _, tc := range []struct {
		addr  string
		valid bool
	}{
		{"localhost:70000", false}, {"localhost:", false}, {"hostname:http", false},
		{"localhost:0", true}, {"[::1]:8088", true},
	} {
		_, err := ParseConfig([]byte(`{"listen":"` + tc.addr + `","backends":[{"name":"b","url":"http://localhost"}]}`))
		if (err == nil) != tc.valid {
			t.Errorf("listen %s: %v", tc.addr, err)
		}
	}
}

func TestRetryAfterBoundary(t *testing.T) {
	k := APIKey{RPM: 1}
	start := time.Now()
	k.AllowRPM(start)
	for _, tc := range []struct {
		elapsed time.Duration
		want    int
	}{
		{0, 60}, {time.Millisecond, 60}, {59 * time.Second, 1}, {time.Minute, 0},
	} {
		ok, wait := k.AllowRPM(start.Add(tc.elapsed))
		if wait != tc.want || ok != (tc.want == 0) {
			t.Errorf("after %s: allowed=%v wait=%d", tc.elapsed, ok, wait)
		}
	}
}

func TestRetryAfterOutOfOrder(t *testing.T) {
	k := APIKey{RPM: 2}
	start := time.Now()
	// Concurrent callers can acquire the lock in reverse timestamp order.
	k.AllowRPM(start.Add(time.Second))
	k.AllowRPM(start)
	if ok, wait := k.AllowRPM(start.Add(2 * time.Second)); ok || wait != 58 {
		t.Fatalf("allowed=%v wait=%d, want rejection until first expiry in 58s", ok, wait)
	}
	if ok, _ := k.AllowRPM(start.Add(time.Minute)); !ok {
		t.Fatal("request rejected at first expiry")
	}
}

func TestFinalProxyStatus(t *testing.T) {
	w := &statusRecorder{ResponseWriter: httptest.NewRecorder()}
	w.WriteHeader(http.StatusEarlyHints)
	w.WriteHeader(http.StatusServiceUnavailable)
	if w.status != http.StatusServiceUnavailable {
		t.Fatalf("recorded %d", w.status)
	}
}

func TestPollerStartup(t *testing.T) {
	started := make(chan struct{})
	release := make(chan struct{})
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/prefix/v1/models":
			close(started)
			select {
			case <-release:
				io.WriteString(w, `{"data":[{"id":"m"}]}`)
			case <-r.Context().Done():
			}
		case "/prefix/v1/responses":
			io.WriteString(w, "ok")
		default:
			t.Errorf("unexpected upstream path %s", r.URL.Path)
		}
	}))
	defer backend.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	cfg, err := ParseConfig([]byte(`{"maxInferenceDuration":"2s","maxResponseBytes":2,"backends":[{"name":"b","url":"` + backend.URL + `/prefix/"}]}`))
	if err != nil {
		t.Fatal(err)
	}
	if cfg.MaxInferenceDuration != 2*time.Second || cfg.MaxResponseBytes != 2 {
		t.Fatal("unexpected inference budgets")
	}
	keys, err := ParseKeys([]byte(`{"keys":[{"name":"test","token":"` + fixtureToken + `","models":["*"]}]}`))
	if err != nil {
		t.Fatal(err)
	}
	g := NewGateway(ctx, cfg, keys, discardLogger())
	g.StartPoller()
	select {
	case <-started:
	case <-ctx.Done():
		t.Fatal("initial discovery did not start")
	}
	w := httptest.NewRecorder()
	g.Handler().ServeHTTP(w, httptest.NewRequest("GET", "/healthz", nil))
	if w.Code != 200 {
		t.Fatalf("health check: %d", w.Code)
	}
	close(release)
	w = httptest.NewRecorder()
	g.Handler().ServeHTTP(w, fixturePost("/v1/responses", strings.NewReader(`{"model":"m"}`)))
	if w.Code != 200 || w.Body.String() != "ok" {
		t.Fatalf("first request: %d %s", w.Code, w.Body.String())
	}
}
