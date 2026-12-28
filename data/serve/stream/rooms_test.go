package main

import (
	"crypto/sha512"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

const token = "0123456789abcdef0123456789abcdef"

func digest(token string) string { return fmt.Sprintf("%x", sha512.Sum512([]byte(token))) }

func TestKeys(t *testing.T) {
	for _, bad := range []string{
		`{"keys":{}}`, `{"keys":[]}`, `{"keys":{"test":"` + token + `"}}`,
		`{"keys":{"test":"` + strings.Repeat("z", 128) + `"}}`,
		`{"keys":{"":"` + digest(token) + `"}}`,
		`{"keys":{"a":"` + digest(token) + `","a":"` + digest(token+"2") + `"}}`,
		`{"keys":{"a":"` + digest(token) + `","b":"` + digest(token) + `"}}`,
		`{"keys":{"a":"` + digest(token) + `"},"extra":1}`,
	} {
		if _, err := loadKeys([]byte(bad)); err == nil {
			t.Errorf("accepted invalid keys: %s", bad)
		}
	}
}

func request(a *app, method, path, body string, c *http.Cookie, auth string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, "/stream/"+path, strings.NewReader(body))
	req.Header.Set("X-Stream", "1")
	if c != nil {
		req.AddCookie(c)
	}
	if auth != "" {
		req.Header.Set("Authorization", "Bearer "+auth)
	}
	w := httptest.NewRecorder()
	a.ServeHTTP(w, req)
	return w
}

func fixture(t *testing.T, handler http.HandlerFunc) *app {
	t.Helper()
	keys, err := loadKeys([]byte(`{"keys":{"fixture":"` + digest(token) + `","other":"` + digest(token+"2") + `"}}`))
	if err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if user, pass, ok := r.BasicAuth(); !ok || user != "stream" || pass != "internal" || r.Header.Get("Cookie") != "" {
			t.Error("bad relay credentials")
		}
		if strings.HasPrefix(r.URL.Path, "/v3/config/paths/add/") {
			return
		}
		if handler == nil {
			t.Errorf("unexpected upstream request: %s", r.URL.Path)
			return
		}
		handler(w, r)
	}))
	t.Cleanup(server.Close)
	return newApp(keys, &media{server.URL, server.URL, "internal"}, 10*time.Minute)
}

func create(t *testing.T, a *app, password string) (string, *http.Cookie) {
	t.Helper()
	res := request(a, "POST", "", `{"token":"`+token+`","password":"`+password+`"}`, nil, "")
	var out struct{ ID string }
	if res.Code != 200 || json.Unmarshal(res.Body.Bytes(), &out) != nil || out.ID == "" {
		t.Fatal("create failed", res.Code)
	}
	c := res.Result().Cookies()[0]
	if !c.HttpOnly || !c.Secure || c.SameSite != http.SameSiteStrictMode || c.Path != "/stream/"+out.ID {
		t.Fatal("unsafe cookie")
	}
	return out.ID, c
}

func TestPrivacyAndRoles(t *testing.T) {
	a := fixture(t, nil)
	if request(a, "POST", "", `{"token":"invalid"}`, nil, "").Code != 401 {
		t.Fatal("invalid key accepted")
	}
	if request(a, "POST", "", `{"token":"`+digest(token)+`"}`, nil, "").Code != 401 {
		t.Fatal("stored digest accepted as host token")
	}
	id, manager := create(t, a, "long password")
	if request(a, "GET", id, "", nil, "").Body.String() != request(a, "GET", "missing", "", nil, "").Body.String() {
		t.Fatal("room-specific unauthenticated HTML")
	}
	for _, path := range []string{"/join", "/status", "/invite", "/end", "/whip", "/whep"} {
		for _, room := range []string{id, "missing"} {
			w := request(a, "POST", room+path, "{}", nil, "")
			if w.Code != 401 || w.Body.Len() != 0 {
				t.Fatalf("exposed %s", path)
			}
		}
	}
	for range 2 {
		w := request(a, "POST", id+"/join", `{"password":"long password"}`, nil, "")
		if w.Code != 200 {
			t.Fatal("shared password refused")
		}
		viewer := w.Result().Cookies()[0]
		if got := request(a, "POST", id+"/status", "{}", viewer, "").Body.String(); strings.TrimSpace(got) != `{"live":false}` {
			t.Fatalf("viewer saw %s", got)
		}
		for _, path := range []string{"/end", "/invite", "/whip"} {
			if request(a, "POST", id+path, "{}", viewer, token).Code != 401 {
				t.Fatal("viewer elevated", path)
			}
		}
		if request(a, "POST", "other/status", "{}", viewer, "").Code != 401 {
			t.Fatal("cross-room session")
		}
	}
	if request(a, "POST", id+"/whep", "", manager, "").Code != 401 {
		t.Fatal("manager bypassed viewer login")
	}
}

func TestPasswordLength(t *testing.T) {
	for _, char := range []string{"猫", "😀"} {
		for _, n := range []int{4, 11, 12, 86, 256, 257} {
			a := fixture(t, nil)
			password := strings.Repeat(char, n)
			if n < 12 || n > 256 {
				body := fmt.Sprintf(`{"token":%q,"password":%q}`, token, password)
				if request(a, "POST", "", body, nil, "").Code != 400 {
					t.Fatalf("accepted %d copies of %s", n, char)
				}
				continue
			}
			id, _ := create(t, a, password)
			if request(a, "POST", id+"/join", fmt.Sprintf(`{"password":%q}`, password), nil, "").Code != 200 {
				t.Fatalf("cannot join with %d copies of %s", n, char)
			}
		}
	}
}

func TestClientIP(t *testing.T) {
	r := httptest.NewRequest("POST", "/", nil)
	r.RemoteAddr = "192.0.2.1:1234"
	for header, want := range map[string]string{
		"": "192.0.2.1", "::ffff:192.0.2.2": "192.0.2.2",
		"2001:db8::1": "2001:db8::/64", "2001:db8::abcd": "2001:db8::/64",
		"2001:db8:0:1::1": "2001:db8:0:1::/64",
	} {
		r.Header.Set("X-Real-IP", header)
		if got := clientIP(r); got != want {
			t.Errorf("%q: got %s, want %s", header, got, want)
		}
	}
}

func TestResume(t *testing.T) {
	a := fixture(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "DELETE" {
			t.Errorf("unexpected request: %s", r.Method)
		}
	})
	id, manager := create(t, a, "long password")
	request(a, "POST", id+"/invite", "{}", manager, "")
	before := request(a, "POST", id+"/status", "{}", manager, "").Body.String()
	if !strings.Contains(before, `"hasPassword":true`) {
		t.Fatal("manager cannot identify password-protected room")
	}
	resumed, fresh := create(t, a, "replacement password")
	after := request(a, "POST", id+"/status", "{}", fresh, "")
	if id != resumed || after.Code != 200 || after.Body.String() != before {
		t.Fatal("resume changed room, grants or expiry")
	}
	if request(a, "POST", id+"/join", `{"password":"long password"}`, nil, "").Code != 200 {
		t.Fatal("lost shared password")
	}
	other := request(a, "POST", "", `{"token":"`+token+`2"}`, nil, "")
	if other.Code != 200 || request(a, "POST", id+"/status", "{}", other.Result().Cookies()[0], "").Code != 401 {
		t.Fatal("tokens must manage separate rooms")
	}
	if request(a, "POST", id+"/end", "{}", fresh, "").Code != 200 {
		t.Fatal("recovered manager cannot end room")
	}
	if next, _ := create(t, a, ""); next == id {
		t.Fatal("reused ended room")
	}
}

func TestSingleRedemption(t *testing.T) {
	a := fixture(t, nil)
	id, m := create(t, a, "")
	if !strings.Contains(request(a, "POST", id+"/status", "{}", m, "").Body.String(), `"hasPassword":false`) {
		t.Fatal("manager cannot identify invite-only room")
	}
	if request(a, "POST", id+"/join", "{}", nil, "").Code != 401 {
		t.Fatal("invite-only room accepted empty password")
	}
	w := request(a, "POST", id+"/invite", "{}", m, "")
	if w.Code != 200 {
		t.Fatal(w.Code)
	}
	body := `{"password":` + w.Body.String() + "}"
	results := make(chan *httptest.ResponseRecorder, 2)
	for range 2 {
		go func() { results <- request(a, "POST", id+"/join", body, nil, "") }()
	}
	first, second := <-results, <-results
	if first.Code != 200 {
		first, second = second, first
	}
	if first.Code != 200 || second.Code != 401 {
		t.Fatal("expected exactly one redemption")
	}
	viewer := first.Result().Cookies()[0]
	for range 2 {
		if request(a, "POST", id+"/status", "{}", viewer, "").Code != 200 {
			t.Fatal("session not reusable")
		}
	}
}

func TestPublisherGrace(t *testing.T) {
	states := make(chan pathState, 1)
	deleted := make(chan string, 1)
	a := fixture(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.Method {
		case "GET":
			json.NewEncoder(w).Encode(map[string]any{"items": []pathState{<-states}})
		case "DELETE":
			deleted <- r.URL.Path
		}
	})
	id, m := create(t, a, "")
	now := time.Now()
	for _, step := range []struct {
		minute int
		online bool
	}{{1, true}, {30, true}, {31, false}, {40, true}, {41, false}, {50, false}, {51, false}} {
		states <- pathState{Name: id, Online: step.online}
		if err := a.refresh(now.Add(time.Duration(step.minute) * time.Minute)); err != nil {
			t.Fatal(err)
		}
		if ok := request(a, "POST", id+"/status", "{}", m, "").Code == 200; ok != (step.minute < 51) {
			t.Fatal(step)
		}
	}
	select {
	case path := <-deleted:
		if path != "/v3/config/paths/delete/"+id {
			t.Fatal(path)
		}
	default:
		t.Fatal("relay not torn down")
	}
}

func TestSnapshotRecovery(t *testing.T) {
	snapshots := make(chan string, 1)
	a := fixture(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "DELETE" {
			w.WriteHeader(503)
			return
		}
		if body := <-snapshots; body != "" {
			fmt.Fprint(w, body)
		} else {
			w.WriteHeader(503)
		}
	})
	id, manager := create(t, a, "")
	live := fmt.Sprintf(`{"items":[{"name":%q,"online":true}]}`, id)
	for i, body := range []string{live, "", live, "", `{"items":[]}`, ""} {
		snapshots <- body
		err := a.refresh(time.Now())
		if (err != nil) != (i == 5) {
			t.Fatalf("poll %d: %v", i, err)
		}
		state := request(a, "POST", id+"/status", "{}", manager, "")
		if state.Code != 200 || !strings.Contains(state.Body.String(), `"live":true`) {
			t.Fatal("snapshot failure changed live state or manager access")
		}
	}
}

func TestFailedExpiryIsFatal(t *testing.T) {
	snapshot := make(chan pathState, 1)
	a := fixture(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "DELETE" {
			w.WriteHeader(503)
			return
		}
		json.NewEncoder(w).Encode(map[string]any{"items": []pathState{<-snapshot}})
	})
	id, _ := create(t, a, "")
	snapshot <- pathState{Name: id}
	if err := a.refresh(time.Now().Add(a.idle)); err == nil {
		t.Fatal("failed revocation treated as a transient snapshot failure")
	}
}

func TestSignal(t *testing.T) {
	a := fixture(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "POST" {
			w.Header().Set("Location", r.URL.Path+"/session")
			w.WriteHeader(201)
			return
		}
		w.WriteHeader(204)
	})
	id, m := create(t, a, "")
	var state struct{ Publisher string }
	json.Unmarshal(request(a, "POST", id+"/status", "{}", m, "").Body.Bytes(), &state)
	w := request(a, "POST", id+"/whip", "offer", nil, state.Publisher)
	location := strings.TrimPrefix(w.Header().Get("Location"), "/stream/")
	if w.Code != 201 || !strings.HasPrefix(location, id+"/whip/session.") {
		t.Fatal("bad session URL")
	}
	if request(a, "DELETE", location+"x", "", nil, state.Publisher).Code != 401 {
		t.Fatal("accepted modified session URL")
	}
	for _, method := range []string{"PATCH", "DELETE"} {
		for _, auth := range []string{"", state.Publisher} {
			w = request(a, method, location, "", nil, auth)
			if auth == "" && w.Code != 401 || auth != "" && w.Code != 204 {
				t.Fatal(method, w.Code)
			}
		}
	}
}
