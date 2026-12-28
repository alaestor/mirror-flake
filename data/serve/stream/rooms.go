package main

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/sha512"
	"crypto/subtle"
	"encoding/base32"
	"encoding/json"
	"errors"
	"log"
	"net"
	"net/http"
	"net/netip"
	"regexp"
	"sync"
	"time"
	"unicode/utf8"
)

type room struct {
	owner, manager, publisher string
	password                  *[sha256.Size]byte
	invites                   map[string]bool
	viewers                   map[string]bool
	offlineSince              time.Time
	readers                   int
}

type app struct {
	mu          sync.Mutex
	keys        hostKeys
	rooms       map[string]*room
	relay       *media
	idle        time.Duration
	failedPolls int
	attempts    map[string]int
	reset       time.Time
}

func newApp(keys hostKeys, m *media, idle time.Duration) *app {
	return &app{keys: keys, rooms: map[string]*room{}, relay: m, idle: idle, attempts: map[string]int{}}
}

// Serialize path mutations with snapshots. A failed deletion must not leave
// participants connected to an orphan path; systemd tears down both processes.
func (a *app) remove(id string) error {
	delete(a.rooms, id)
	return a.relay.control("DELETE", "config/paths/delete/"+id, nil)
}

func (a *app) refresh(now time.Time) error {
	a.mu.Lock()
	defer a.mu.Unlock()
	if len(a.rooms) == 0 {
		a.failedPolls = 0
		return nil
	}
	paths, err := a.relay.paths()
	// Never apply a partial snapshot or infer a disconnect from an API outage.
	snapshot := make(map[string]pathState, len(paths))
	for _, p := range paths {
		if a.rooms[p.Name] != nil {
			snapshot[p.Name] = p
		}
	}
	if err == nil && len(snapshot) != len(a.rooms) {
		err = errors.New("missing room in MediaMTX path list")
	}
	if err != nil {
		a.failedPolls++
		if a.failedPolls < 3 {
			log.Printf("MediaMTX snapshot unavailable, retrying: %v", err)
			return nil
		}
		return err
	}
	a.failedPolls = 0
	for _, p := range snapshot {
		room := a.rooms[p.Name]
		room.readers = len(p.Readers)
		switch {
		case p.Online:
			room.offlineSince = time.Time{}
		case room.offlineSince.IsZero():
			room.offlineSince = now
		case now.Sub(room.offlineSince) >= a.idle:
			if err := a.remove(p.Name); err != nil {
				return err
			}
		}
	}
	return nil
}

func cookie(w http.ResponseWriter, id, name, value string) {
	http.SetCookie(w, &http.Cookie{Name: "__Secure-stream-" + name, Value: value, Path: "/stream/" + id, Secure: true, HttpOnly: true, SameSite: http.SameSiteStrictMode})
}

func credential(r *http.Request, name string) string {
	c, err := r.Cookie("__Secure-stream-" + name)
	if err != nil {
		return ""
	}
	return c.Value
}

func reply(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(v)
}

// Caddy overwrites X-Real-IP. Group temporary IPv6 addresses by network.
func clientIP(r *http.Request) string {
	ip, err := netip.ParseAddr(r.Header.Get("X-Real-IP"))
	if err != nil {
		host, _, _ := net.SplitHostPort(r.RemoteAddr)
		ip, _ = netip.ParseAddr(host)
	}
	ip = ip.Unmap()
	if ip.Is6() {
		return netip.PrefixFrom(ip, 64).Masked().String()
	}
	return ip.String()
}

// Count attempts before room lookup, including nonexistent IDs, so
// throttling doesn't reveal room existence.
func (a *app) limited(ip string) bool {
	if now := time.Now(); now.After(a.reset) {
		clear(a.attempts)
		a.reset = now.Add(time.Minute)
	}
	if a.attempts[ip] >= 20 || (a.attempts[ip] == 0 && len(a.attempts) >= 10000) {
		return true
	}
	a.attempts[ip]++
	return false
}

var validHostToken = regexp.MustCompile("^[!-~]{32,256}$")

func (a *app) create(w http.ResponseWriter, token, password string) {
	owner, ok := a.keys[sha512.Sum512([]byte(token))]
	if !ok || !validHostToken.MatchString(token) {
		w.WriteHeader(401)
		return
	}
	for id, room := range a.rooms {
		if room.owner == owner {
			cookie(w, id, "manager", room.manager)
			reply(w, map[string]string{"id": id})
			return
		}
	}
	if n := utf8.RuneCountInString(password); n != 0 && (n < 12 || n > 256) {
		w.WriteHeader(400)
		return
	}
	if len(a.rooms) >= 100 {
		w.WriteHeader(429)
		return
	}
	id := rand.Text()
	room := &room{
		owner: owner, manager: rand.Text(), publisher: rand.Text(),
		offlineSince: time.Now(), invites: map[string]bool{}, viewers: map[string]bool{},
	}
	if password != "" {
		digest := sha256.Sum256([]byte(password))
		room.password = &digest
	}
	if err := a.relay.control("POST", "config/paths/add/"+id, nil); err != nil {
		w.WriteHeader(503)
		return
	}
	a.rooms[id] = room
	cookie(w, id, "manager", room.manager)
	reply(w, map[string]string{"id": id})
}

func (a *app) action(w http.ResponseWriter, r *http.Request, id, op string) {
	if r.Method != "POST" || r.Header.Get("X-Stream") != "1" {
		w.WriteHeader(403)
		return
	}
	var input struct{ Token, Password string }
	if json.NewDecoder(r.Body).Decode(&input) != nil {
		w.WriteHeader(400)
		return
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	if op == "create" || op == "join" {
		if a.limited(clientIP(r)) {
			w.WriteHeader(429)
			return
		}
	}
	if op == "create" && id == "" {
		a.create(w, input.Token, input.Password)
		return
	}
	room := a.rooms[id]
	if room == nil {
		w.WriteHeader(401)
		return
	}
	if op == "join" {
		digest := sha256.Sum256([]byte(input.Password))
		if !room.invites[input.Password] && (room.password == nil || subtle.ConstantTimeCompare(room.password[:], digest[:]) != 1) {
			w.WriteHeader(401)
			return
		}
		if len(room.viewers) >= 1000 {
			w.WriteHeader(429)
			return
		}
		delete(room.invites, input.Password)
		session := rand.Text()
		room.viewers[session] = true
		cookie(w, id, "viewer", session)
		reply(w, true)
		return
	}
	manager := subtle.ConstantTimeCompare([]byte(credential(r, "manager")), []byte(room.manager)) == 1
	if op == "status" && (manager || room.viewers[credential(r, "viewer")]) {
		state := map[string]any{"live": room.offlineSince.IsZero()}
		if manager {
			state["publisher"] = room.publisher
			state["hasPassword"] = room.password != nil
			state["viewers"] = room.readers
			state["invites"] = room.invites
			if !room.offlineSince.IsZero() {
				state["expires"] = room.offlineSince.Add(a.idle)
			}
		}
		reply(w, state)
		return
	}
	if !manager {
		w.WriteHeader(401)
		return
	}
	switch op {
	case "invite":
		if len(room.invites) >= 100 {
			w.WriteHeader(429)
			return
		}
		var b [10]byte
		rand.Read(b[:])
		code := base32.StdEncoding.EncodeToString(b[:])
		room.invites[code] = true
		reply(w, code)
	case "end":
		if err := a.remove(id); err != nil {
			log.Fatalf("could not terminate room: %v", err)
		}
		reply(w, true)
	default:
		w.WriteHeader(404)
	}
}
