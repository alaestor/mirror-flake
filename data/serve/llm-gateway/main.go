package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log/slog"
	"mime"
	"mime/multipart"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

const (
	defaultListen           = "127.0.0.1:8088"
	defaultPollInterval     = 10 * time.Second
	defaultProbeTimeout     = 2 * time.Second
	defaultUpstreamTimeout  = 10 * time.Minute
	defaultRefreshCooldown  = 2 * time.Second
	defaultMaxRequestBytes  = 32 << 20 // 32 MiB
	defaultMaxResponseBytes = 64 << 20
	maxCatalogEntries       = 32
	defaultKeyConcurrent    = 2
	defaultKeyRPM           = 60
	minRawTokenLength       = 24
	maxProbeBodyBytes       = 4 << 20 // 4 MiB
)

var namePattern = regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$`)

type Config struct {
	Listen               string          `json:"listen"`
	PollInterval         string          `json:"pollInterval"`
	ProbeTimeout         string          `json:"probeTimeout"`
	UpstreamTimeout      string          `json:"upstreamTimeout"`
	MaxRequestBytes      int64           `json:"maxRequestBytes"`
	MaxResponseBytes     *int64          `json:"maxResponseBytes"`
	MaxInferenceDuration string          `json:"maxInferenceDuration"`
	Backends             []BackendConfig `json:"backends"`
}

type BackendConfig struct {
	Name          string `json:"name"`
	URL           string `json:"url"`
	HostHeader    string `json:"hostHeader"`
	Priority      int    `json:"priority"`
	MaxConcurrent int    `json:"maxConcurrent"`
}

type ParsedConfig struct {
	Listen               string
	PollInterval         time.Duration
	ProbeTimeout         time.Duration
	UpstreamTimeout      time.Duration
	RefreshCooldown      time.Duration
	MaxRequestBytes      int64
	MaxResponseBytes     int64
	MaxInferenceDuration time.Duration
	Backends             []*Backend
}

type Backend struct {
	Name          string
	URL           *url.URL
	HostHeader    string
	Priority      int
	MaxConcurrent int
	sem           chan struct{}
}

type KeysFile struct {
	Keys []KeyConfig `json:"keys"`
}

type KeyConfig struct {
	Name          string   `json:"name"`
	Token         string   `json:"token"`
	TokenSHA256   string   `json:"tokenSha256"`
	Models        []string `json:"models"`
	Backends      []string `json:"backends"`
	MaxConcurrent *int     `json:"maxConcurrent"`
	RPM           *int     `json:"rpm"`
}

type APIKey struct {
	Name          string
	Digest        [sha256.Size]byte
	Models        []string
	Backends      []string
	MaxConcurrent int
	RPM           int

	sem              chan struct{}
	uploads, catalog slots

	rpmMu      sync.Mutex
	timestamps []time.Time
}

func (k *APIKey) AllowModel(model string) bool {
	return matchAny(k.Models, model)
}

func (k *APIKey) AllowBackend(backend string) bool {
	return matchAny(k.Backends, backend)
}

func (k *APIKey) TryAcquireConcurrency() bool {
	select {
	case k.sem <- struct{}{}:
		return true
	default:
		return false
	}
}

func (k *APIKey) ReleaseConcurrency() {
	<-k.sem
}

func (k *APIKey) InFlight() int {
	return len(k.sem)
}

// AllowRPM checks and records a request against the 60-second sliding window.
// Returns (allowed, retryAfterSeconds).
func (k *APIKey) AllowRPM(now time.Time) (bool, int) {
	k.rpmMu.Lock()
	defer k.rpmMu.Unlock()

	cutoff := now.Add(-time.Minute)
	keep := 0
	for _, ts := range k.timestamps {
		if ts.After(cutoff) {
			k.timestamps[keep] = ts
			keep++
		}
	}
	k.timestamps = k.timestamps[:keep]

	if len(k.timestamps) >= k.RPM {
		// Callers sample time before locking, so insertion order can differ.
		oldest := slices.MinFunc(k.timestamps, time.Time.Compare)
		wait := oldest.Add(time.Minute).Sub(now)
		secs := int((wait + time.Second - 1) / time.Second)
		if secs < 1 {
			secs = 1
		}
		return false, secs
	}
	k.timestamps = append(k.timestamps, now)
	return true, 0
}

type ModelEntry struct {
	ID      string `json:"id"`
	Object  string `json:"object"`
	Created int64  `json:"created"`
	OwnedBy string `json:"owned_by"`
}

type BackendState struct {
	Online    bool
	Models    []ModelEntry
	ModelMap  map[string]ModelEntry
	LastError string
}

type Gateway struct {
	rejected, nextReport atomic.Int64
	uploads, catalog     slots
	cfg                  *ParsedConfig
	keys                 []*APIKey
	backends             map[string]*Backend
	ordered              []*Backend
	logger               *slog.Logger
	nowFunc              func() time.Time

	probeClient *http.Client
	proxyTrans  *http.Transport

	stateMu     sync.RWMutex
	states      map[string]BackendState
	lastRefresh time.Time

	lifetime   context.Context
	refreshing chan struct{} // protected by stateMu
}

func parseStrictJSON(data []byte, dst any) error {
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	if err := dec.Decode(dst); err != nil {
		return err
	}
	var trailing any
	if err := dec.Decode(&trailing); err != io.EOF {
		return errors.New("unexpected trailing JSON data")
	}
	return checkConfigFields(data)
}

func LoadConfig(path string) (*ParsedConfig, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("read config %q: %w", path, err)
	}
	return ParseConfig(data)
}

func ParseConfig(data []byte) (*ParsedConfig, error) {
	var raw Config
	if err := parseStrictJSON(data, &raw); err != nil {
		return nil, fmt.Errorf("parse config: %w", err)
	}

	out := &ParsedConfig{
		Listen:               defaultListen,
		PollInterval:         defaultPollInterval,
		ProbeTimeout:         defaultProbeTimeout,
		UpstreamTimeout:      defaultUpstreamTimeout,
		RefreshCooldown:      defaultRefreshCooldown,
		MaxRequestBytes:      defaultMaxRequestBytes,
		MaxResponseBytes:     defaultMaxResponseBytes,
		MaxInferenceDuration: time.Hour,
	}

	if raw.Listen != "" {
		host, port, err := net.SplitHostPort(raw.Listen)
		if err != nil {
			return nil, fmt.Errorf("invalid listen address %q: %w", raw.Listen, err)
		}
		if _, err := strconv.ParseUint(port, 10, 16); err != nil {
			return nil, fmt.Errorf("invalid listen address %q: %w", raw.Listen, err)
		}
		if host == "localhost" {
			host = "127.0.0.1"
		}
		if !net.ParseIP(host).IsLoopback() {
			return nil, errors.New("listen must use a loopback address")
		}
		out.Listen = net.JoinHostPort(host, port)
	}
	if raw.PollInterval != "" {
		d, err := time.ParseDuration(raw.PollInterval)
		if err != nil || d < time.Second || d > 24*time.Hour {
			return nil, fmt.Errorf("invalid pollInterval %q", raw.PollInterval)
		}
		out.PollInterval = d
	}
	if raw.ProbeTimeout != "" {
		d, err := time.ParseDuration(raw.ProbeTimeout)
		if err != nil || d <= 0 || d > time.Hour {
			return nil, fmt.Errorf("invalid probeTimeout %q", raw.ProbeTimeout)
		}
		out.ProbeTimeout = d
	}
	if raw.UpstreamTimeout != "" {
		d, err := time.ParseDuration(raw.UpstreamTimeout)
		if err != nil || d <= 0 || d > time.Hour {
			return nil, fmt.Errorf("invalid upstreamTimeout %q", raw.UpstreamTimeout)
		}
		out.UpstreamTimeout = d
	}
	if raw.MaxInferenceDuration != "" {
		d, err := time.ParseDuration(raw.MaxInferenceDuration)
		if err != nil || d <= 0 {
			return nil, fmt.Errorf("invalid maxInferenceDuration %q", raw.MaxInferenceDuration)
		}
		out.MaxInferenceDuration = d
	}
	if raw.MaxResponseBytes != nil {
		if *raw.MaxResponseBytes <= 0 {
			return nil, errors.New("maxResponseBytes must be positive")
		}
		out.MaxResponseBytes = *raw.MaxResponseBytes
	}
	if raw.MaxRequestBytes < 0 || raw.MaxRequestBytes > defaultMaxRequestBytes {
		return nil, fmt.Errorf("invalid maxRequestBytes %d", raw.MaxRequestBytes)
	}
	if raw.MaxRequestBytes > 0 {
		out.MaxRequestBytes = raw.MaxRequestBytes
	}
	if len(raw.Backends) == 0 {
		return nil, errors.New("config must declare at least one backend")
	}

	seen := make(map[string]struct{}, len(raw.Backends))
	for _, b := range raw.Backends {
		if !namePattern.MatchString(b.Name) {
			return nil, fmt.Errorf("invalid backend name %q", b.Name)
		}
		if _, dup := seen[b.Name]; dup {
			return nil, fmt.Errorf("duplicate backend name %q", b.Name)
		}
		seen[b.Name] = struct{}{}

		u, err := url.Parse(strings.TrimRight(b.URL, "/"))
		if err != nil || (u.Scheme != "http" && u.Scheme != "https") || !validAuthority(u.Host) ||
			u.User != nil || u.RawPath != "" || strings.ContainsAny(b.URL, "?#") {
			return nil, fmt.Errorf("backend %q has invalid base URL", b.Name)
		}
		for _, segment := range strings.Split(u.Path, "/") {
			if segment == "." || segment == ".." {
				return nil, fmt.Errorf("backend %q has a dot segment in its base URL", b.Name)
			}
		}
		if b.MaxConcurrent < 0 {
			return nil, fmt.Errorf("backend %q has negative maxConcurrent %d", b.Name, b.MaxConcurrent)
		}
		hostHeader := strings.TrimSpace(b.HostHeader)
		if hostHeader == "" {
			hostHeader = u.Host
		}
		if !validAuthority(hostHeader) {
			return nil, fmt.Errorf("backend %q has invalid Host header", b.Name)
		}
		var sem chan struct{}
		if b.MaxConcurrent > 0 {
			sem = make(chan struct{}, b.MaxConcurrent)
		}
		out.Backends = append(out.Backends, &Backend{
			Name:          b.Name,
			URL:           u,
			HostHeader:    hostHeader,
			Priority:      b.Priority,
			MaxConcurrent: b.MaxConcurrent,
			sem:           sem,
		})
	}

	sort.Slice(out.Backends, func(i, j int) bool {
		if out.Backends[i].Priority != out.Backends[j].Priority {
			return out.Backends[i].Priority < out.Backends[j].Priority
		}
		return out.Backends[i].Name < out.Backends[j].Name
	})

	return out, nil
}

func LoadKeys(path string) ([]*APIKey, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("read keys file %q: %w", path, err)
	}
	return ParseKeys(data)
}

func ParseKeys(data []byte) ([]*APIKey, error) {
	var raw KeysFile
	if err := parseStrictJSON(data, &raw); err != nil {
		return nil, errors.New("invalid keys document: check schema, duplicates, nulls and trailing data")
	}
	if len(raw.Keys) == 0 {
		return nil, errors.New("keys file must define at least one API key")
	}

	seenNames := make(map[string]struct{}, len(raw.Keys))
	seenDigests := make(map[[sha256.Size]byte]struct{}, len(raw.Keys))
	keys := make([]*APIKey, 0, len(raw.Keys))

	for i, entry := range raw.Keys {
		if !namePattern.MatchString(entry.Name) {
			return nil, fmt.Errorf("key[%d]: invalid name %q", i, entry.Name)
		}
		if _, dup := seenNames[entry.Name]; dup {
			return nil, fmt.Errorf("key %q: duplicate key name", entry.Name)
		}
		seenNames[entry.Name] = struct{}{}

		hasRaw := entry.Token != ""
		hasHash := entry.TokenSHA256 != ""
		if hasRaw == hasHash {
			return nil, fmt.Errorf("key %q: must specify exactly one of token or tokenSha256", entry.Name)
		}

		var digest [sha256.Size]byte
		if hasHash {
			if len(entry.TokenSHA256) != 64 {
				return nil, fmt.Errorf("key %q: tokenSha256 must be 64 hex characters", entry.Name)
			}
			decoded, err := hex.DecodeString(entry.TokenSHA256)
			if err != nil || len(decoded) != sha256.Size {
				return nil, fmt.Errorf("key %q: tokenSha256 is not valid hex", entry.Name)
			}
			copy(digest[:], decoded)
		} else {
			if len(entry.Token) < minRawTokenLength {
				return nil, fmt.Errorf("key %q: token must be at least %d characters", entry.Name, minRawTokenLength)
			}
			if strings.TrimSpace(entry.Token) != entry.Token {
				return nil, fmt.Errorf("key %q: token must not have leading or trailing whitespace", entry.Name)
			}
			for _, r := range entry.Token {
				if r < 0x21 || r > 0x7e {
					return nil, fmt.Errorf("key %q: token must contain only printable non-space ASCII", entry.Name)
				}
			}
			digest = sha256.Sum256([]byte(entry.Token))
		}

		if _, dup := seenDigests[digest]; dup {
			return nil, fmt.Errorf("key %q: duplicate token", entry.Name)
		}
		seenDigests[digest] = struct{}{}

		if len(entry.Models) == 0 {
			return nil, fmt.Errorf("key %q: models allowlist must be non-empty", entry.Name)
		}
		for _, pattern := range entry.Models {
			if strings.TrimSpace(pattern) == "" {
				return nil, fmt.Errorf("key %q: models contains empty pattern", entry.Name)
			}
		}

		backends := entry.Backends
		if backends == nil {
			backends = []string{"*"}
		} else if len(backends) == 0 {
			return nil, fmt.Errorf("key %q: backends allowlist must not be empty when specified", entry.Name)
		}
		for _, pattern := range backends {
			if strings.TrimSpace(pattern) == "" {
				return nil, fmt.Errorf("key %q: backends contains empty pattern", entry.Name)
			}
		}

		maxConcurrent := defaultKeyConcurrent
		if entry.MaxConcurrent != nil {
			if *entry.MaxConcurrent <= 0 {
				return nil, fmt.Errorf("key %q: maxConcurrent must be positive", entry.Name)
			}
			maxConcurrent = *entry.MaxConcurrent
		}

		rpm := defaultKeyRPM
		if entry.RPM != nil {
			if *entry.RPM <= 0 || *entry.RPM > 60000 {
				return nil, fmt.Errorf("key %q: rpm must be between 1 and 60000", entry.Name)
			}
			rpm = *entry.RPM
		}

		keys = append(keys, &APIKey{
			Name:          entry.Name,
			Digest:        digest,
			Models:        append([]string(nil), entry.Models...),
			Backends:      append([]string(nil), backends...),
			MaxConcurrent: maxConcurrent,
			RPM:           rpm,
			sem:           make(chan struct{}, maxConcurrent),
			uploads:       make(slots, min(maxConcurrent, maxUploads-1)+1),
			catalog:       make(slots, 2),
		})
	}

	return keys, nil
}

func NewGateway(lifetime context.Context, cfg *ParsedConfig, keys []*APIKey, logger *slog.Logger) *Gateway {
	if logger == nil {
		logger = slog.New(slog.NewJSONHandler(os.Stdout, nil))
	}
	backendsByName := make(map[string]*Backend, len(cfg.Backends))
	states := make(map[string]BackendState, len(cfg.Backends))
	for _, b := range cfg.Backends {
		backendsByName[b.Name] = b
		states[b.Name] = BackendState{ModelMap: make(map[string]ModelEntry)}
	}

	dialer := &net.Dialer{
		Timeout:   5 * time.Second,
		KeepAlive: 30 * time.Second,
	}

	return &Gateway{
		lifetime: lifetime,
		uploads:  make(slots, maxUploads),
		catalog:  make(slots, maxCatalogRequests),
		cfg:      cfg,
		keys:     keys,
		backends: backendsByName,
		ordered:  cfg.Backends,
		logger:   logger,
		nowFunc:  time.Now,
		probeClient: &http.Client{
			Timeout:       cfg.ProbeTimeout,
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
			Transport: &http.Transport{
				DialContext:         dialer.DialContext,
				MaxIdleConns:        16,
				IdleConnTimeout:     30 * time.Second,
				DisableKeepAlives:   false,
				ForceAttemptHTTP2:   false,
				TLSHandshakeTimeout: 5 * time.Second,
			},
		},
		proxyTrans: &http.Transport{
			DisableCompression: true,
			DialContext: func(ctx context.Context, network, address string) (net.Conn, error) {
				conn, err := dialer.DialContext(ctx, network, address)
				if err != nil {
					return nil, err
				}
				return writeConn{conn, socketWriteTimeout}, nil
			},
			MaxIdleConns:          64,
			MaxIdleConnsPerHost:   16,
			IdleConnTimeout:       90 * time.Second,
			TLSHandshakeTimeout:   10 * time.Second,
			ExpectContinueTimeout: 1 * time.Second,
			ResponseHeaderTimeout: cfg.UpstreamTimeout,
			ForceAttemptHTTP2:     false,
		},
		states: states,
	}
}

func (g *Gateway) Authenticate(authHeader string) *APIKey {
	parts := strings.SplitN(authHeader, " ", 2)
	if len(parts) != 2 || !strings.EqualFold(parts[0], "Bearer") || parts[1] == "" {
		return nil
	}
	digest := sha256.Sum256([]byte(parts[1]))
	var matched *APIKey
	for _, key := range g.keys {
		if subtle.ConstantTimeCompare(digest[:], key.Digest[:]) == 1 {
			matched = key
		}
	}
	return matched
}

// The service owns the probes. A caller can abandon its wait without
// canceling discovery for the poller or other requests.
func (g *Gateway) refresh(ctx context.Context, force bool) {
	g.stateMu.Lock()
	if ctx.Err() != nil || g.lifetime.Err() != nil ||
		(!force && !g.lastRefresh.IsZero() && g.nowFunc().Sub(g.lastRefresh) < g.cfg.RefreshCooldown) {
		g.stateMu.Unlock()
		return
	}
	done := g.refreshing
	if done == nil {
		done = make(chan struct{})
		g.refreshing = done
		go g.probeAll()
	}
	g.stateMu.Unlock()
	select {
	case <-done:
	case <-ctx.Done():
	}
}

func (g *Gateway) probeAll() {
	type result struct {
		name  string
		state BackendState
	}

	results := make(chan result, len(g.ordered))
	var wg sync.WaitGroup
	for _, backend := range g.ordered {
		wg.Add(1)
		go func(b *Backend) {
			defer wg.Done()
			results <- result{name: b.Name, state: g.probeBackend(g.lifetime, b)}
		}(backend)
	}
	wg.Wait()
	close(results)

	var changed []result
	g.stateMu.Lock()
	if g.lifetime.Err() == nil {
		for res := range results {
			prev := g.states[res.name]
			if prev.Online != res.state.Online || prev.LastError != res.state.LastError || !sameModelIDs(prev, res.state) {
				changed = append(changed, res)
			}
			g.states[res.name] = res.state
		}
		g.lastRefresh = g.nowFunc()
	}
	close(g.refreshing)
	g.refreshing = nil
	g.stateMu.Unlock()

	for _, res := range changed {
		g.logger.Info("backend state updated",
			"backend", res.name,
			"online", res.state.Online,
			"model_count", len(res.state.Models),
			"error", res.state.LastError,
		)
	}
}

func sameModelIDs(a, b BackendState) bool {
	if len(a.ModelMap) != len(b.ModelMap) {
		return false
	}
	for id := range a.ModelMap {
		if _, ok := b.ModelMap[id]; !ok {
			return false
		}
	}
	return true
}

func (g *Gateway) StartPoller() {
	ctx := g.lifetime
	go func() {
		g.refresh(ctx, false)
		ticker := time.NewTicker(g.cfg.PollInterval)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				g.refresh(ctx, true)
			}
		}
	}()
}

// Count advertised entries before validation or deduplication. The outer
// json.Unmarshal validates the entire array, including its closing delimiter.
type catalogEntries []json.RawMessage

func (entries *catalogEntries) UnmarshalJSON(raw []byte) error {
	dec := json.NewDecoder(bytes.NewReader(raw))
	if start, err := dec.Token(); err != nil || start != json.Delim('[') {
		return errors.New("expected model array")
	}
	*entries = make(catalogEntries, 0, maxCatalogEntries)
	for dec.More() {
		if len(*entries) == maxCatalogEntries {
			return errors.New("too many advertised models")
		}
		var item json.RawMessage
		if err := dec.Decode(&item); err != nil {
			return err
		}
		*entries = append(*entries, item)
	}
	return nil
}

func (g *Gateway) probeBackend(ctx context.Context, b *Backend) BackendState {
	probeCtx, cancel := context.WithTimeout(ctx, g.cfg.ProbeTimeout)
	defer cancel()

	endpoint := b.URL.String() + "/v1/models"
	req, err := http.NewRequestWithContext(probeCtx, http.MethodGet, endpoint, nil)
	if err != nil {
		return BackendState{Online: false, ModelMap: map[string]ModelEntry{}, LastError: err.Error()}
	}
	req.Host = b.HostHeader
	req.Header.Set("Accept", "application/json")

	resp, err := g.probeClient.Do(req)
	if err != nil {
		return BackendState{Online: false, ModelMap: map[string]ModelEntry{}, LastError: err.Error()}
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return BackendState{
			Online:    false,
			ModelMap:  map[string]ModelEntry{},
			LastError: fmt.Sprintf("HTTP %d", resp.StatusCode),
		}
	}

	body, err := io.ReadAll(io.LimitReader(resp.Body, maxProbeBodyBytes+1))
	if err != nil || int64(len(body)) > maxProbeBodyBytes {
		return BackendState{Online: false, ModelMap: map[string]ModelEntry{}, LastError: "failed to read /v1/models response"}
	}

	var payload struct {
		Data catalogEntries `json:"data"`
	}
	if err := json.Unmarshal(body, &payload); err != nil || payload.Data == nil {
		return BackendState{Online: false, ModelMap: map[string]ModelEntry{}, LastError: "invalid /v1/models JSON"}
	}

	invalid := 0
	models := make([]ModelEntry, 0, len(payload.Data))
	modelMap := make(map[string]ModelEntry, len(payload.Data))
	for _, rawItem := range payload.Data {
		var meta struct {
			ID      string          `json:"id"`
			Created json.RawMessage `json:"created"`
		}
		if err := json.Unmarshal(rawItem, &meta); err != nil || meta.ID == "" || len(meta.ID) > maxModelBytes || strings.TrimSpace(meta.ID) != meta.ID {
			invalid++
			continue
		}
		if _, exists := modelMap[meta.ID]; exists {
			continue
		}
		entry := ModelEntry{ID: meta.ID, Object: "model", OwnedBy: "gateway"}
		// Optional backend metadata must not hide an otherwise usable ID.
		if created, err := strconv.ParseInt(string(meta.Created), 10, 64); err == nil {
			entry.Created = created
		}
		models = append(models, entry)
		modelMap[meta.ID] = entry
	}

	if invalid > 0 && len(models) == 0 {
		return BackendState{LastError: "no valid entries in /v1/models"}
	}
	return BackendState{
		Online:   true,
		Models:   models,
		ModelMap: modelMap,
	}
}

func (g *Gateway) Handler() http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Cache-Control", "no-store")

		if r.URL.Path == "/healthz" {
			if r.Method != http.MethodGet && r.Method != http.MethodHead {
				writeOpenAIError(w, http.StatusMethodNotAllowed, "invalid_request_error", "method_not_allowed", "Method not allowed")
				return
			}
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(http.StatusOK)
			if r.Method == http.MethodGet {
				_, _ = w.Write([]byte(`{"status":"ok"}` + "\n"))
			}
			return
		}

		key := g.Authenticate(r.Header.Get("Authorization"))
		if key == nil {
			w.Header().Set("WWW-Authenticate", `Bearer realm="llm-gateway"`)
			writeOpenAIError(w, http.StatusUnauthorized, "authentication_error", "invalid_api_key", "Missing or invalid API key")
			g.noteUnauthorized()
			return
		}

		switch {
		case r.URL.Path == "/v1/models" || strings.HasPrefix(r.URL.Path, "/v1/models/"):
			if r.Method != http.MethodGet {
				writeOpenAIError(w, http.StatusMethodNotAllowed, "invalid_request_error", "method_not_allowed", "Method not allowed")
				return
			}
			admit(w, g.catalog, key.catalog, func() {
				if r.URL.Path == "/v1/models" {
					g.handleListModels(w, r, key)
				} else {
					g.handleGetModel(w, r, key, strings.TrimPrefix(r.URL.Path, "/v1/models/"))
				}
			})
		case r.URL.Path == "/v1/chat/completions" || r.URL.Path == "/v1/completions" || r.URL.Path == "/v1/responses" || r.URL.Path == "/v1/images/generations" || r.URL.Path == "/v1/images/edits":
			if r.Method != http.MethodPost {
				writeOpenAIError(w, http.StatusMethodNotAllowed, "invalid_request_error", "method_not_allowed", "Method not allowed")
				return
			}
			admit(w, g.uploads, key.uploads, func() { g.handleInference(w, r, key) })
		default:
			writeOpenAIError(w, http.StatusNotFound, "invalid_request_error", "not_found", "Unknown endpoint")
		}
	})
}

func (g *Gateway) listVisibleModels(key *APIKey) []ModelEntry {
	g.stateMu.RLock()
	defer g.stateMu.RUnlock()

	seen := make(map[string]struct{})
	visible := make([]ModelEntry, 0)
	for _, b := range g.ordered {
		if !key.AllowBackend(b.Name) {
			continue
		}
		state := g.states[b.Name]
		if !state.Online {
			continue
		}
		for _, model := range state.Models {
			if !key.AllowModel(model.ID) {
				continue
			}
			if _, dup := seen[model.ID]; dup {
				continue
			}
			seen[model.ID] = struct{}{}
			visible = append(visible, model)
		}
	}
	return visible
}

func (g *Gateway) handleListModels(w http.ResponseWriter, r *http.Request, key *APIKey) {
	start := g.nowFunc()
	g.refresh(r.Context(), false)

	models := g.listVisibleModels(key)
	resp := struct {
		Object string       `json:"object"`
		Data   []ModelEntry `json:"data"`
	}{Object: "list", Data: models}

	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(http.StatusOK)
	_ = json.NewEncoder(w).Encode(resp)

	g.logger.Info("request handled",
		"key", key.Name,
		"method", r.Method,
		"path", r.URL.Path,
		"status", http.StatusOK,
		"models", len(models),
		"duration_ms", g.nowFunc().Sub(start).Milliseconds(),
	)
}

func (g *Gateway) handleGetModel(w http.ResponseWriter, r *http.Request, key *APIKey, modelID string) {
	start := g.nowFunc()
	if modelID == "" || len(modelID) > maxModelBytes {
		writeOpenAIError(w, http.StatusNotFound, "invalid_request_error", "model_not_found", "Model not found")
		return
	}
	g.refresh(r.Context(), false)

	for _, m := range g.listVisibleModels(key) {
		if m.ID == modelID {
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(http.StatusOK)
			_ = json.NewEncoder(w).Encode(m)
			g.logger.Info("request handled",
				"key", key.Name,
				"method", r.Method,
				"path", r.URL.Path,
				"model", modelID,
				"status", http.StatusOK,
				"duration_ms", g.nowFunc().Sub(start).Milliseconds(),
			)
			return
		}
	}

	writeOpenAIError(w, http.StatusNotFound, "invalid_request_error", "model_not_found", fmt.Sprintf("Model %q is not available", modelID))
	g.logger.Info("request handled",
		"key", key.Name,
		"method", r.Method,
		"path", r.URL.Path,
		"model", modelID,
		"status", http.StatusNotFound,
		"duration_ms", g.nowFunc().Sub(start).Milliseconds(),
	)
}

type routeResolution struct {
	backend       *Backend
	upstreamModel string
	rewriteModel  bool
}

func (g *Gateway) resolveRoute(key *APIKey, requestedModel string) routeResolution {
	g.stateMu.RLock()
	defer g.stateMu.RUnlock()

	// 1. Direct match by advertised model ID across online backends in priority order.
	var foundOnline bool
	for _, b := range g.ordered {
		state := g.states[b.Name]
		if !state.Online {
			continue
		}
		if _, ok := state.ModelMap[requestedModel]; !ok {
			continue
		}
		foundOnline = true
		if key.AllowModel(requestedModel) && key.AllowBackend(b.Name) {
			return routeResolution{
				backend:       b,
				upstreamModel: requestedModel,
				rewriteModel:  false,
			}
		}
	}
	if foundOnline {
		return routeResolution{}
	}

	// 2. Explicit backend disambiguation: "<backend>/<model>".
	if slash := strings.IndexByte(requestedModel, '/'); slash > 0 && slash < len(requestedModel)-1 {
		backendName := requestedModel[:slash]
		upstreamModel := requestedModel[slash+1:]
		if b, ok := g.backends[backendName]; ok {
			state := g.states[b.Name]
			if state.Online {
				if _, hasModel := state.ModelMap[upstreamModel]; hasModel {
					modelAllowed := key.AllowModel(requestedModel) || key.AllowModel(upstreamModel)
					if modelAllowed && key.AllowBackend(b.Name) {
						return routeResolution{
							backend:       b,
							upstreamModel: upstreamModel,
							rewriteModel:  true,
						}
					}
					return routeResolution{}
				}
			}
		}
	}

	return routeResolution{}
}

func (g *Gateway) keyCouldPossiblyAccess(key *APIKey, requestedModel string) bool {
	if key.AllowModel(requestedModel) {
		return true
	}
	if slash := strings.IndexByte(requestedModel, '/'); slash > 0 && slash < len(requestedModel)-1 {
		backendName := requestedModel[:slash]
		upstreamModel := requestedModel[slash+1:]
		if _, ok := g.backends[backendName]; ok {
			return key.AllowBackend(backendName) && key.AllowModel(upstreamModel)
		}
	}
	return false
}

var errDuplicateField = errors.New("duplicate top-level JSON field")
var errImageFormat = errors.New("expected at most one response_format with value b64_json")

type inferenceFields struct {
	model      string
	seenFormat bool
}

func isPolicyField(name string, image bool) bool {
	return strings.EqualFold(name, "model") || (image && strings.EqualFold(name, "response_format"))
}

func (f *inferenceFields) add(name, value string) error {
	switch name {
	case "model":
		if f.model != "" || len(value) > maxModelBytes || value == "" || strings.TrimSpace(value) != value {
			return errors.New("expected one non-empty model without surrounding whitespace")
		}
		f.model = value
	case "response_format":
		if f.seenFormat || value != "b64_json" {
			return errImageFormat
		}
		f.seenFormat = true
	default:
		return errors.New("expected lowercase field name")
	}
	return nil
}

// Ignore backend-specific values without copying them into a second payload.
type ignoredValue struct{}

func (*ignoredValue) UnmarshalJSON([]byte) error { return nil }

// Read top-level names before decoding their values: struct and map decoding
// both discard information about repeated fields.
func parseJSONModel(body []byte, image bool) (string, error) {
	dec := json.NewDecoder(bytes.NewReader(body))
	start, err := dec.Token()
	if err != nil || start != json.Delim('{') {
		return "", errors.New("expected a JSON object")
	}
	var fields inferenceFields
	seen := make(map[string]bool)
	for n := 0; dec.More(); n++ {
		if n >= maxFields {
			return "", errors.New("too many JSON fields")
		}
		key, err := dec.Token()
		if err != nil {
			return "", err
		}
		name, ok := key.(string)
		if !ok {
			return "", errors.New("expected a field name")
		}
		if !isPolicyField(name, image) {
			if seen[name] {
				return "", errDuplicateField
			}
			seen[name] = true
			if err := dec.Decode(&ignoredValue{}); err != nil {
				return "", err
			}
			continue
		}
		var value string
		if err := dec.Decode(&value); err != nil {
			if name == "response_format" {
				return "", errImageFormat
			}
			return "", err
		}
		if err := fields.add(name, value); err != nil {
			return "", err
		}
	}
	if end, err := dec.Token(); err != nil || end != json.Delim('}') || dec.Decode(&ignoredValue{}) != io.EOF {
		return "", errors.New("expected one complete JSON object")
	}
	if fields.model == "" {
		return "", errors.New("missing model")
	}
	return fields.model, nil
}

func rewriteModelField(body []byte, newModel string, image bool) ([]byte, error) {
	var payload map[string]json.RawMessage
	if err := json.Unmarshal(body, &payload); err != nil {
		return nil, err
	}
	encodedModel, err := json.Marshal(newModel)
	if err != nil {
		return nil, err
	}
	payload["model"] = encodedModel
	if image {
		payload["response_format"] = json.RawMessage(`"b64_json"`)
	}
	return json.Marshal(payload)
}

type statusRecorder struct {
	http.ResponseWriter
	status int
}

func (sr *statusRecorder) WriteHeader(code int) {
	if sr.status == 0 && code >= 200 {
		sr.status = code
	}
	sr.ResponseWriter.WriteHeader(code)
}

func (sr *statusRecorder) Flush() {
	if flusher, ok := sr.ResponseWriter.(http.Flusher); ok {
		flusher.Flush()
	}
}

func (sr *statusRecorder) Unwrap() http.ResponseWriter {
	return sr.ResponseWriter
}

func (g *Gateway) handleInference(w http.ResponseWriter, r *http.Request, key *APIKey) {
	start := g.nowFunc()

	isMultipartEdit := r.URL.Path == "/v1/images/edits"
	image := isMultipartEdit || r.URL.Path == "/v1/images/generations"
	if !validRequest(r, isMultipartEdit) {
		writeOpenAIError(w, http.StatusBadRequest, "invalid_request_error", "invalid_request", "Unsupported request encoding, query or protocol")
		return
	}
	body, ok := readRequest(w, r, g.cfg.MaxRequestBytes)
	if !ok || r.Context().Err() != nil {
		return
	}

	var requestedModel string
	var err error
	if isMultipartEdit {
		requestedModel, err = parseMultipartImageEditModel(r.Header.Get("Content-Type"), body)
	} else {
		requestedModel, err = parseJSONModel(body, image)
	}
	if errors.Is(err, errDuplicateField) {
		writeOpenAIError(w, http.StatusBadRequest, "invalid_request_error", "duplicate_field", err.Error())
		return
	}
	if errors.Is(err, errImageFormat) {
		writeOpenAIError(w, http.StatusBadRequest, "invalid_request_error", "unsupported_response_format", errImageFormat.Error())
		return
	}
	if err != nil {
		writeOpenAIError(w, http.StatusBadRequest, "invalid_request_error", "invalid_model", "Expected a valid request with one non-empty model field")
		return
	}

	// Reject disallowed model patterns early before probing backends.
	if !g.keyCouldPossiblyAccess(key, requestedModel) {
		writeOpenAIError(w, http.StatusForbidden, "permission_error", "model_not_allowed", fmt.Sprintf("API key is not permitted to access model %q", requestedModel))
		g.logger.Warn("request forbidden",
			"key", key.Name,
			"path", r.URL.Path,
			"model", requestedModel,
			"status", http.StatusForbidden,
		)
		return
	}

	res := g.resolveRoute(key, requestedModel)
	if res.backend == nil {
		g.refresh(r.Context(), false)
		res = g.resolveRoute(key, requestedModel)
	}
	if res.backend == nil {
		writeOpenAIError(w, http.StatusNotFound, "invalid_request_error", "model_not_found", fmt.Sprintf("Model %q is not currently available", requestedModel))
		g.logger.Info("model not found",
			"key", key.Name,
			"path", r.URL.Path,
			"model", requestedModel,
			"status", http.StatusNotFound,
		)
		return
	}

	if r.Context().Err() != nil {
		return
	}

	// Enforce per-key rate limit and concurrency limits.
	if allowed, retryAfter := key.AllowRPM(g.nowFunc()); !allowed {
		w.Header().Set("Retry-After", strconv.Itoa(retryAfter))
		writeOpenAIError(w, http.StatusTooManyRequests, "rate_limit_error", "rate_limit_exceeded", "Requests-per-minute limit exceeded")
		g.logger.Warn("rate limit exceeded",
			"key", key.Name,
			"path", r.URL.Path,
			"model", requestedModel,
			"backend", res.backend.Name,
			"status", http.StatusTooManyRequests,
		)
		return
	}

	if !key.TryAcquireConcurrency() {
		w.Header().Set("Retry-After", "1")
		writeOpenAIError(w, http.StatusTooManyRequests, "rate_limit_error", "concurrency_limit_exceeded", "Concurrent request limit exceeded for API key")
		g.logger.Warn("key concurrency limit exceeded",
			"key", key.Name,
			"path", r.URL.Path,
			"model", requestedModel,
			"backend", res.backend.Name,
			"status", http.StatusTooManyRequests,
		)
		return
	}
	defer key.ReleaseConcurrency()

	if res.backend.sem != nil {
		select {
		case res.backend.sem <- struct{}{}:
			defer func() { <-res.backend.sem }()
		default:
			w.Header().Set("Retry-After", "1")
			writeOpenAIError(w, http.StatusTooManyRequests, "rate_limit_error", "backend_busy", "Backend is currently at maximum concurrency")
			g.logger.Warn("backend concurrency limit exceeded",
				"key", key.Name,
				"path", r.URL.Path,
				"model", requestedModel,
				"backend", res.backend.Name,
				"status", http.StatusTooManyRequests,
			)
			return
		}
	}

	forwardBody := body
	contentType := "application/json"
	if res.rewriteModel || image {
		if isMultipartEdit {
			forwardBody, contentType, err = rewriteEditModel(body, r.Header.Get("Content-Type"), res.upstreamModel)
		} else {
			forwardBody, err = rewriteModelField(body, res.upstreamModel, image)
		}
		if err != nil {
			writeOpenAIError(w, http.StatusBadRequest, "invalid_request_error", "invalid_body", "Failed to rewrite model field")
			return
		}
	}

	upstream, cancel := context.WithTimeout(r.Context(), g.cfg.MaxInferenceDuration)
	defer cancel()
	recorder := &statusRecorder{ResponseWriter: w}
	proxy := &httputil.ReverseProxy{
		Transport:     g.proxyTrans,
		FlushInterval: -1,
		Rewrite: func(pr *httputil.ProxyRequest) {
			setUpstream(pr, res.backend, forwardBody, contentType)
		},
		ModifyResponse: func(resp *http.Response) error {
			resp.Body = idleBody{resp.Body, g.cfg.UpstreamTimeout, cancel}
			return filterResponse(resp, image, g.cfg.MaxResponseBytes)
		},
		ErrorHandler: func(rw http.ResponseWriter, req *http.Request, proxyErr error) {
			if r.Context().Err() != nil {
				recorder.status = 499
				return
			}
			var netErr net.Error
			if upstream.Err() != nil || (errors.As(proxyErr, &netErr) && netErr.Timeout()) {
				writeOpenAIError(rw, http.StatusGatewayTimeout, "server_error", "upstream_timeout", "Inference backend timed out")
				return
			}
			writeOpenAIError(rw, http.StatusBadGateway, "server_error", "upstream_unavailable", "Inference backend is unavailable")
		},
	}

	// ReverseProxy aborts an interrupted response by unwinding the handler.
	// Log the committed status independently; let net/http handle the abort.
	returned := false
	defer func() {
		reason := ""
		switch {
		case r.Context().Err() != nil:
			reason = "client_disconnected"
		case upstream.Err() == context.DeadlineExceeded:
			reason = "inference_deadline"
		case upstream.Err() == context.Canceled:
			reason = "idle_timeout"
		}
		g.logger.Info("request handled",
			"key", key.Name,
			"method", r.Method,
			"path", r.URL.Path,
			"model", requestedModel,
			"upstream_model", res.upstreamModel,
			"backend", res.backend.Name,
			"status", recorder.status,
			"completed", returned && r.Context().Err() == nil,
			"cancellation", reason,
			"in_flight", key.InFlight(),
			"duration_ms", g.nowFunc().Sub(start).Milliseconds(),
		)
	}()
	proxy.ServeHTTP(recorder, r.WithContext(upstream))
	returned = true
}

// The edit was already validated. Copy raw parts so file encodings and
// repeated fields survive the translation from a qualified model ID.
func rewriteEditModel(body []byte, contentType, model string) ([]byte, string, error) {
	_, params, err := mime.ParseMediaType(contentType)
	if err != nil {
		return nil, "", err
	}
	mr := multipart.NewReader(bytes.NewReader(body), params["boundary"])
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	for {
		part, err := mr.NextRawPart()
		if err == io.EOF {
			break
		}
		if err != nil {
			return nil, "", err
		}
		if part.FormName() == "response_format" {
			continue
		}
		var src io.Reader = part
		if part.FormName() == "model" {
			part.Header.Del("Content-Length")
			part.Header.Del("Content-Transfer-Encoding")
			src = strings.NewReader(model)
		}
		dst, err := mw.CreatePart(part.Header)
		if err != nil {
			return nil, "", err
		}
		if _, err := io.Copy(dst, src); err != nil {
			return nil, "", err
		}
	}
	if err := mw.WriteField("response_format", "b64_json"); err != nil {
		return nil, "", err
	}
	if err := mw.Close(); err != nil {
		return nil, "", err
	}
	return buf.Bytes(), mw.FormDataContentType(), nil
}

func parseMultipartImageEditModel(contentType string, body []byte) (string, error) {
	mediaType, params, err := mime.ParseMediaType(contentType)
	if err != nil || mediaType != "multipart/form-data" {
		return "", errors.New("expected multipart/form-data")
	}
	boundary := params["boundary"]
	if boundary == "" {
		return "", errors.New("missing multipart boundary")
	}
	mr := multipart.NewReader(bytes.NewReader(body), boundary)
	var fields inferenceFields
	for n := 0; ; n++ {
		part, err := mr.NextRawPart()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return "", err
		}
		if n >= maxFields {
			return "", errors.New("too many multipart fields")
		}
		name := part.FormName()
		if !isPolicyField(name, true) {
			continue
		}
		if part.FileName() != "" || part.Header.Get("Content-Transfer-Encoding") != "" {
			return "", errors.New("expected plain text form fields")
		}
		val, err := io.ReadAll(io.LimitReader(part, maxModelBytes+1))
		if err != nil {
			return "", err
		}
		if len(val) > maxModelBytes {
			return "", fmt.Errorf("%s too long", name)
		}
		if err := fields.add(name, string(val)); err != nil {
			return "", err
		}
	}
	if fields.model == "" {
		return "", errors.New("missing model")
	}
	return fields.model, nil
}

func writeOpenAIError(w http.ResponseWriter, status int, errType, code, message string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]any{
		"error": map[string]string{
			"message": message,
			"type":    errType,
			"code":    code,
		},
	})
}

func matchAny(patterns []string, value string) bool {
	for _, p := range patterns {
		if matchGlob(p, value) {
			return true
		}
	}
	return false
}

// matchGlob matches '*' against any sequence of characters (including '/').
func matchGlob(pattern, value string) bool {
	if pattern == "*" {
		return true
	}
	if !strings.ContainsRune(pattern, '*') {
		return pattern == value
	}
	parts := strings.Split(pattern, "*")
	if !strings.HasPrefix(value, parts[0]) {
		return false
	}
	rest := value[len(parts[0]):]
	for i := 1; i < len(parts)-1; i++ {
		idx := strings.Index(rest, parts[i])
		if idx < 0 {
			return false
		}
		rest = rest[idx+len(parts[i]):]
	}
	last := parts[len(parts)-1]
	return strings.HasSuffix(rest, last)
}

func main() {
	var (
		configPath   string
		keysPath     string
		validateOnly bool
	)
	flag.StringVar(&configPath, "config", "", "Path to gateway JSON configuration file")
	flag.StringVar(&keysPath, "keys", "", "Path to runtime API keys JSON file (defaults to $CREDENTIALS_DIRECTORY/keys)")
	flag.BoolVar(&validateOnly, "validate-only", false, "Validate config and keys files and exit")
	flag.Parse()

	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))

	if configPath == "" {
		logger.Error("missing required --config flag")
		os.Exit(2)
	}
	if keysPath == "" {
		if credDir := os.Getenv("CREDENTIALS_DIRECTORY"); credDir != "" {
			keysPath = filepath.Join(credDir, "keys")
		}
	}
	if keysPath == "" {
		logger.Error("missing required --keys flag or CREDENTIALS_DIRECTORY")
		os.Exit(2)
	}

	cfg, err := LoadConfig(configPath)
	if err != nil {
		logger.Error("configuration error", "error", err.Error())
		os.Exit(1)
	}
	keys, err := LoadKeys(keysPath)
	if err != nil {
		logger.Error("keys validation error", "error", err.Error())
		os.Exit(1)
	}

	if validateOnly {
		logger.Info("configuration validated", "backends", len(cfg.Backends), "keys", len(keys))
		return
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	gw := NewGateway(ctx, cfg, keys, logger)
	server := gw.server()
	listener, err := net.Listen("tcp", cfg.Listen)
	if err != nil {
		logger.Error("listen failed", "error", err.Error())
		os.Exit(1)
	}
	gw.StartPoller()
	errCh := make(chan error, 1)
	go func() {
		logger.Info("llm-gateway listening", "listen", listener.Addr().String(), "backends", len(cfg.Backends), "keys", len(keys))
		if err := server.Serve(gatewayListener{listener}); err != nil && !errors.Is(err, http.ErrServerClosed) {
			errCh <- err
		}
		close(errCh)
	}()

	select {
	case err := <-errCh:
		if err != nil {
			logger.Error("server exited with error", "error", err.Error())
			os.Exit(1)
		}
	case <-ctx.Done():
		logger.Info("shutting down llm-gateway")
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		if err := server.Shutdown(shutdownCtx); err != nil {
			logger.Error("graceful shutdown error", "error", err.Error())
			_ = server.Close()
		}
	}
}
