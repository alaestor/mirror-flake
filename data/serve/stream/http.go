package main

import (
	"crypto/subtle"
	"embed"
	"net/http"
	"strings"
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
	if r.Method == "GET" {
		file := "index.html"
		switch path {
		case "app.js", "style.css":
			file = path
		case "":
		default:
			if !sessionID.MatchString(path) {
				w.WriteHeader(404)
				return
			}
		}
		http.ServeFileFS(w, r, web, "web/"+file)
		return
	}
	if path == "" {
		a.action(w, r, "", "create")
		return
	}
	parts := strings.Split(path, "/")
	if len(parts) < 2 || len(parts) > 3 || !sessionID.MatchString(parts[0]) {
		w.WriteHeader(404)
		return
	}
	id, op := parts[0], parts[1]
	if op != "whip" && op != "whep" {
		if len(parts) != 2 {
			w.WriteHeader(404)
			return
		}
		a.action(w, r, id, op)
		return
	}
	sid := ""
	if len(parts) == 3 {
		sid = parts[2]
		if sid == "" || (r.Method != "PATCH" && r.Method != "DELETE") {
			w.WriteHeader(404)
			return
		}
	} else if r.Method != "POST" && r.Method != "OPTIONS" {
		w.WriteHeader(405)
		return
	}
	a.mu.Lock()
	room := a.rooms[id]
	participant := ""
	if room != nil {
		if op == "whip" {
			if subtle.ConstantTimeCompare([]byte(r.Header.Get("Authorization")), []byte("Bearer "+room.publisher)) == 1 {
				participant = room.publisher
			}
		} else {
			if viewer := credential(r, "viewer"); r.Header.Get("X-Stream") == "1" && room.viewers[viewer] {
				participant = viewer
			}
		}
	}
	a.mu.Unlock()
	if participant == "" {
		w.WriteHeader(401)
		return
	}
	a.relay.proxy(w, r, id, op, sid, participant)
}
