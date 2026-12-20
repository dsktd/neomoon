package main

import (
	"bytes"
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"regexp"
	"testing"
)

// What the gateway sends a device, recorded as tests/contract/*.json. A deliberate change:
// CONTRACT_UPDATE=1 go test -run TestContract, then fix whichever side the other test names.

const contractDir = "../../tests/contract"

// fixture compares v, as indented JSON, with tests/contract/name.json (CONTRACT_UPDATE=1 writes it).
func fixture(t *testing.T, name string, v any) {
	t.Helper()
	got, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		t.Fatal(err)
	}
	got = append(got, '\n')
	path := filepath.Join(contractDir, name+".json")
	if os.Getenv("CONTRACT_UPDATE") != "" {
		os.MkdirAll(contractDir, 0o755)
		if err := os.WriteFile(path, got, 0o644); err != nil {
			t.Fatal(err)
		}
		return
	}
	want, err := os.ReadFile(path)
	if err != nil || !bytes.Equal(want, got) {
		t.Fatalf("%s differs from the recorded contract (CONTRACT_UPDATE=1 re-records it):\n%s", path, got)
	}
}

func contractRaw(rec *httptest.ResponseRecorder) map[string]any {
	body := regexp.MustCompile(`"reply":"\d{12,}"`).ReplaceAllString(rec.Body.String(), `"reply":"ID"`)
	return map[string]any{"status": rec.Code, "type": rec.Header().Get("Content-Type"), "body": body}
}

func TestContractApi(t *testing.T) {
	s, key, _ := setup(t)
	// the api entries answer what emacsclient printed: a Lisp string "ok\nBODY" or "err KIND\nMESSAGE"
	body := `{"agent":"abcdef0123456789","known":true,"title":"Fix it","status":"running","model":"m1","elapsed":5}`
	api := func(id, cmd string) map[string]any {
		s.actor.emacs = []string{"sh", "-c", cmd, "sh"}
		return contractRaw(do(t, s, key, "POST", "/act", `{"id":"`+id+`","kind":"api","argv":["agent","info","id","abcdef0123456789"]}`))
	}
	out := map[string]any{}
	out["api_ok"] = api("c1", "printf '%s\\n' '"+body+"'")
	out["api_err"] = api("c2", "echo 'neomoon-api-error: no such agent' >&2; exit 1")
	out["api_denied"] = contractRaw(do(t, s, key, "POST", "/act", `{"id":"c3","kind":"api","argv":["load","file","x"]}`))
	act := `{"id":"c4","kind":"compose","args":{"role":"manager","text":"hello"}}`
	out["compose"] = contractRaw(do(t, s, key, "POST", "/act", act))
	out["compose_again"] = contractRaw(do(t, s, key, "POST", "/act", act))
	fixture(t, "api", out)
}
