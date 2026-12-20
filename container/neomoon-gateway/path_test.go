package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestPathIsLanOrTheTunnelDevicesEntry(t *testing.T) {
	s, path := tunnelSetup(t)
	s.irohPaths = filepath.Join(t.TempDir(), "paths.json")
	os.WriteFile(s.irohPaths, []byte(`{"laptop":{"path":"relay","addr":"r.example","rtt_ms":39},"other":{"path":"direct"}}`), 0o600)
	if _, body := tunnelGet(t, path, "neomoon-tunnel 1 laptop -\n", "GET", "/client/path"); !strings.Contains(body, `"relay"`) || !strings.Contains(body, "39") || strings.Contains(body, "direct") {
		t.Fatalf("tunnel entry: %q", body)
	}
	if _, body := tunnelGet(t, path, "neomoon-tunnel 1 nobody -\n", "GET", "/client/path"); body != `{"path":"lan"}` {
		t.Fatalf("no entry: %q", body)
	}
	if rec := do(t, s, "k3y", "GET", "/client/path", ""); rec.Body.String() != `{"path":"lan"}` {
		t.Fatalf("not through the tunnel: %q", rec.Body.String())
	}
}
