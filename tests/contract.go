// Run a client against a loopback-only, strict copy of the wire contract.
package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"reflect"
	"strings"
	"sync"
)

func main() {
	for _, prefix := range []string{"kp_secret_", "kp_secret_test_"} {
		checkClient(prefix + strings.Repeat("0", 64))
	}
}

func checkClient(key string) {
	fixture, err := os.ReadFile("tests/config.json")
	if err != nil {
		panic(err)
	}
	steps := []struct {
		action, body string
		status       int
		response     string
	}{
		{"config", "{}", 200, string(fixture)},
		{"identify", `{"visitor_id":"a","anonymous_id":"user_123"}`, 202, `{"accepted":1,"rejected":0}`},
		{"config", "{}", 200, string(fixture)},
		{"config", "{}", 503, `{"error":"unavailable"}`},
		{"config", "{}", 403, `{"error":"disabled"}`},
		{"config", "{}", 200, string(fixture)},
		{"decide", `{"experiment":"checkout","visitor_id":"visitor","path":"/checkout"}`, 200, `{"variant":"A","decision_id":"web","visual_changes":true}`},
		{"decide", `{"experiment":"signup","visitor_id":"visitor","path":"/start","variant":"B","context":{"language":"en"}}`, 200, `{"variant":"B","decision_id":"signed"}`},
		{"exposure", `{"decision_id":"signed"}`, 202, `{"accepted":2,"rejected":0}`},
		{"track", `{"visitor_id":"visitor","event":"purchase","experiment":"signup"}`, 202, `{"accepted":1,"rejected":0}`},
		{"decide", `{"experiment":"signup","visitor_id":"other","path":"/start"}`, 200, `{"variant":null,"decision_id":null}`},
		{"identify", `{"visitor_id":"visitor","anonymous_id":"anon"}`, 202, `{"accepted":1,"rejected":0}`},
		{"track", `{"visitor_id":"visitor","event":"signup","session_id":"s1","event_id":"e1","anonymous_id":"anon"}`, 202, `{"accepted":1,"rejected":0,"conversions":0}`},
		{"identify", `{"visitor_id":"other","anonymous_id":"anon"}`, 409, `{"error":"already_identified"}`},
		{"track", `{"visitor_id":"user_123","event":"purchase"}`, 202, `{"accepted":1,"rejected":0}`},
	}
	var mu sync.Mutex
	i := 0
	unexpected := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		if i >= len(steps) {
			unexpected++
			http.Error(w, "extra request", 400)
			return
		}
		expected := steps[i]
		var got, want any
		if json.NewDecoder(r.Body).Decode(&got) != nil || json.Unmarshal([]byte(expected.body), &want) != nil || !reflect.DeepEqual(got, want) ||
			r.Method != "POST" || r.URL.RequestURI() != "/api/v1/"+expected.action || r.Header.Get("Content-Type") != "application/json" || r.Header.Get("Authorization") != "Bearer "+key {
			unexpected++
			http.Error(w, "unexpected request", 400)
			return
		}
		i++
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(expected.status)
		fmt.Fprint(w, expected.response)
	}))
	defer server.Close()
	cmd := exec.Command(os.Args[1], os.Args[2:]...)
	cmd.Env = append(os.Environ(), "TEST_URL="+server.URL+"/api/v1", "TEST_KEY="+key, "PYTHONPATH=python")
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	if err := cmd.Run(); err != nil {
		panic(err)
	}
	mu.Lock()
	defer mu.Unlock()
	if i != len(steps) || unexpected != 0 {
		panic("incomplete client test")
	}
	fmt.Println("PASS", os.Args[1])
}
