package main

import (
	"crypto/subtle"
	"embed"
	"net/http"
	"path/filepath"
	"strings"
	"time"
)

//go:embed web/*
var web embed.FS

func (a *app) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	h := w.Header()
	h.Set("Cache-Control", "no-store")
	h.Set("Referrer-Policy", "no-referrer")
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("Content-Security-Policy", "default-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'; object-src 'none'")
	w.Header().Set("X-Frame-Options", "DENY")
	r.Body = http.MaxBytesReader(w, r.Body, 128<<10)
	path, ok := strings.CutPrefix(r.URL.Path, "/stream/")
	if !ok || r.URL.RawPath != "" || r.URL.RawQuery != "" {
		w.WriteHeader(404)
		return
	}
	if r.Method == "GET" || r.Method == "HEAD" {
		file := "index.html"
		switch path {
		case "app.js", "style.css":
			file = path
		case "":
		default:
			id, rest, hasSlash := strings.Cut(path, "/")
			if !sessionID.MatchString(id) || (hasSlash && rest != "metrics") {
				w.WriteHeader(404)
				return
			}
		}
		if a.webDir != "" {
			http.ServeFile(w, r, filepath.Join(a.webDir, file))
		} else {
			http.ServeFileFS(w, r, web, "web/"+file)
		}
		return
	}
	if path == "" {
		a.action(w, r, "", "login")
		return
	}
	parts := strings.Split(path, "/")
	if !sessionID.MatchString(parts[0]) {
		w.WriteHeader(404)
		return
	}
	id, op := parts[0], "whip"
	rest := parts[1:]
	if id != "whip" {
		if len(rest) == 0 {
			w.WriteHeader(404)
			return
		}
		op, rest = rest[0], rest[1:]
		if op != "whep" {
			if len(rest) != 0 {
				w.WriteHeader(404)
				return
			}
			a.action(w, r, id, op)
			return
		}
	}
	sid := ""
	if len(rest) != 0 {
		if len(rest) != 1 || rest[0] == "" || (r.Method != "PATCH" && r.Method != "DELETE") {
			w.WriteHeader(404)
			return
		}
		sid = rest[0]
	} else if r.Method != "POST" && r.Method != "OPTIONS" {
		w.WriteHeader(405)
		return
	}
	a.mu.Lock()
	active := a.rooms[id]
	participant := ""
	var playback *grant
	if op == "whip" {
		auth := r.Header.Get("Authorization")
		for _, candidate := range a.rooms {
			if subtle.ConstantTimeCompare([]byte(auth), []byte("Bearer "+candidate.host.publisher)) == 1 {
				active = candidate
				participant = candidate.host.publisher
				break
			}
		}
	} else if active != nil && r.Header.Get("X-Stream") == "1" {
		viewer := credential(r, "viewer")
		playback = active.viewers[viewer]
		if playback != nil {
			participant = viewer
			playback.lastSeen = time.Now()
			if r.Method == "POST" {
				if playback.pending || playback.reader != "" {
					a.mu.Unlock()
					w.WriteHeader(429)
					return
				}
				playback.pending = true
			}
		}
	}
	a.mu.Unlock()
	if participant == "" {
		w.WriteHeader(401)
		return
	}
	var readerID string
	if r.Method == "POST" {
		if playback != nil {
			defer func() {
				a.mu.Lock()
				playback.pending = false
				playback.reader = readerID
				playback.started = time.Now()
				a.mu.Unlock()
			}()
		}
		// PATCH and DELETE must still work when all offer slots are busy.
		select {
		case a.offers <- struct{}{}:
			defer func() { <-a.offers }()
		default:
			w.WriteHeader(429)
			return
		}
	}
	readerID = a.relay.proxy(w, r, active.relayPath, op, sid, participant)
}
