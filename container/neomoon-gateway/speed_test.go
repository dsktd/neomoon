package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestSpeed(t *testing.T) {
	s, key, home := setup(t)
	if rec := do(t, s, "nope", "GET", "/speed?bytes=0", ""); rec.Code != 401 {
		t.Fatalf("no key: %d", rec.Code)
	}
	if rec := do(t, s, key, "GET", "/speed?bytes=100000", ""); rec.Code != 200 || rec.Body.Len() != 100000 || rec.Header().Get("Content-Length") != "100000" {
		t.Fatalf("get: %d %d", rec.Code, rec.Body.Len())
	}
	if rec := do(t, s, key, "GET", "/speed?bytes=0", ""); rec.Code != 200 || rec.Body.Len() != 0 {
		t.Fatalf("ping: %d", rec.Code)
	}
	if rec := do(t, s, key, "GET", "/speed?bytes=999999999", ""); rec.Code != 400 {
		t.Fatalf("cap: %d", rec.Code)
	}
	if rec := do(t, s, key, "POST", "/speed", strings.Repeat("x", 70000)); rec.Code != 200 || rec.Body.String() != "70000" {
		t.Fatalf("post: %d %q", rec.Code, rec.Body)
	}
	if rec := do(t, s, key, "POST", "/speed/log", `{"label":"lan","down_mbps":9.5}`); rec.Code != 200 {
		t.Fatalf("log: %d", rec.Code)
	}
	if rec := do(t, s, key, "POST", "/speed/log", "not json"); rec.Code != 400 {
		t.Fatalf("bad log: %d", rec.Code)
	}
	body, _ := os.ReadFile(filepath.Join(home, "gw", "speed.jsonl"))
	var got map[string]any
	if err := json.Unmarshal(body, &got); err != nil || got["label"] != "lan" || got["device"] != "neomoon-phone" || got["ts"] == nil || strings.Count(string(body), "\n") != 1 {
		t.Fatalf("line %q: %v", body, err)
	}
}
