package main

import (
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestForwardsAreTheDevicesPlusWords(t *testing.T) {
	s, path := tunnelSetup(t)
	s.irohAllowed = filepath.Join(t.TempDir(), "allowed")
	id := strings.Repeat("a", 64)
	os.WriteFile(s.irohAllowed, []byte("# c\n"+id+" laptop readonly +graphs +design # x\n"+id+" tab +other\n"+id+" bad +nope junk\nshort laptop +no\n"), 0o600)
	if _, body := tunnelGet(t, path, "neomoon-tunnel 1 laptop readonly\n", "GET", "/client/forwards"); body != `{"forwards":["graphs","design"]}` {
		t.Fatalf("laptop: %q", body)
	}
	if _, body := tunnelGet(t, path, "neomoon-tunnel 1 bad -\n", "GET", "/client/forwards"); body != `{"forwards":[]}` {
		t.Fatalf("a line the node ignores: %q", body)
	}
	if _, body := tunnelGet(t, path, "neomoon-tunnel 1 nobody -\n", "GET", "/client/forwards"); body != `{"forwards":[]}` {
		t.Fatalf("no line: %q", body)
	}
	if rec := do(t, s, "", "GET", "/client/forwards", ""); rec.Code != 401 {
		t.Fatalf("no key: %d", rec.Code)
	}
}

func TestForwardsNameWhatIsForEveryPairedDeviceOnce(t *testing.T) {
	s, path := tunnelSetup(t)
	dir := t.TempDir()
	s.irohAllowed, s.irohAll = filepath.Join(dir, "allowed"), dir
	id := strings.Repeat("a", 64)
	os.WriteFile(s.irohAllowed, []byte(id+" laptop +graphs +board\n"+id+" phone readonly\n"+id+" bad junk\n"), 0o600)
	os.WriteFile(filepath.Join(dir, "file.sock"), nil, 0o600)
	for _, name := range []string{"board.sock", "about.sock", "gateway.sock", "Bad.sock", "other"} {
		l, err := net.Listen("unix", filepath.Join(dir, name))
		if err != nil {
			t.Fatal(err)
		}
		defer l.Close()
	}
	os.Symlink("board.sock", filepath.Join(dir, "link.sock"))
	for hello, want := range map[string]string{
		"phone readonly": `["about","board"]`, "laptop -": `["graphs","board","about"]`, "bad -": `[]`, "nobody -": `[]`,
	} {
		if _, body := tunnelGet(t, path, "neomoon-tunnel 1 "+hello+"\n", "GET", "/client/forwards"); body != `{"forwards":`+want+`}` {
			t.Errorf("%s: %q", hello, body)
		}
	}
}

func TestForwardsCarryTheDeviceLinkWithAHost(t *testing.T) {
	s, path := tunnelSetup(t)
	s.irohAllowed = filepath.Join(t.TempDir(), "allowed")
	os.WriteFile(s.irohAllowed, nil, 0o600)
	get := func() string {
		_, body := tunnelGet(t, path, "neomoon-tunnel 1 nobody -\n", "GET", "/client/forwards")
		return body
	}
	t.Setenv("NEOMOON_DEVICE_LINK_HOST", "")
	if body := get(); body != `{"forwards":[]}` {
		t.Fatalf("no host: %q", body)
	}
	t.Setenv("NEOMOON_DEVICE_LINK_HOST", "dsktd.lol")
	if body := get(); body != `{"forwards":[],"link":"https://dsktd.lol/d/"}` {
		t.Fatalf("host: %q", body)
	}
	t.Setenv("NEOMOON_DEVICE_LINK_HOST", "bad host/x")
	if body := get(); body != `{"forwards":[]}` {
		t.Fatalf("bad host: %q", body)
	}
}
