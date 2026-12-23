package main

import (
	"errors"
	"io"
	"net/http"
	"time"
)

const (
	maxModelBytes = 1024
	maxFields     = 256
	// Reserve a whole request even for chunked uploads. Rewrites and JSON
	// decoding need additional workspace; these are not heap size estimates.
	maxUploads         = 4
	maxCatalogRequests = 8
)

type slots chan struct{}

func (s slots) acquire() bool {
	select {
	case s <- struct{}{}:
		return true
	default:
		return false
	}
}

// Hold both reservations until the handler returns, including while the
// proxy still owns the body. Never queue callers or charge inference RPM here.
func admit(w http.ResponseWriter, global, local slots, serve func()) {
	if local.acquire() {
		defer func() { <-local }()
		if global.acquire() {
			defer func() { <-global }()
			serve()
			return
		}
	}
	w.Header().Set("Retry-After", "1")
	writeOpenAIError(w, http.StatusTooManyRequests, "rate_limit_error", "gateway_busy", "Gateway request limit reached")
}

func readRequest(w http.ResponseWriter, r *http.Request, limit int64) ([]byte, bool) {
	if r.ContentLength <= limit {
		body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, limit))
		if err == nil {
			return body, true
		}
		var tooLarge *http.MaxBytesError
		if !errors.As(err, &tooLarge) {
			writeOpenAIError(w, http.StatusBadRequest, "invalid_request_error", "invalid_body", "Failed to read request body")
			return nil, false
		}
	}
	writeOpenAIError(w, http.StatusRequestEntityTooLarge, "invalid_request_error", "request_too_large", "Request body exceeds configured limit")
	return nil, false
}

// Collapse repeated authentication failures without retaining client data.
func (g *Gateway) noteUnauthorized() {
	g.rejected.Add(1)
	now := time.Now().Unix()
	if next := g.nextReport.Load(); now >= next && g.nextReport.CompareAndSwap(next, now+30) {
		g.logger.Warn("unauthorized requests", "count", g.rejected.Swap(0))
	}
}
