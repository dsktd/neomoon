package main

import (
	"bufio"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// tunnelSetup serves the test server on a tunnel door and returns the socket's path.
func tunnelSetup(t *testing.T) (*Server, string) {
	t.Helper()
	s, _, _ := setup(t)
	dir, err := os.MkdirTemp("", "tun") // a short path: a Unix socket's is limited
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	path := filepath.Join(dir, "tunnel")
	ln, err := listenTunnel(path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	go s.serveTunnel(ln)
	return s, path
}

// tunnelGet sends FIRST (the service's line) and one request over a new connection.
func tunnelGet(t *testing.T, path, first, method, target string, headers ...string) (*http.Response, string) {
	t.Helper()
	c, err := net.Dial("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	req := first + method + " " + target + " HTTP/1.1\r\nHost: 127.0.0.1:18443\r\nConnection: close\r\nContent-Length: 2\r\n"
	for _, h := range headers {
		req += h + "\r\n"
	}
	io.WriteString(c, req+"\r\n{}")
	res, err := http.ReadResponse(bufio.NewReader(c), nil)
	if err != nil {
		return nil, ""
	}
	body, _ := io.ReadAll(res.Body)
	return res, string(body)
}

func TestTunnelLineNamesTheDevice(t *testing.T) {
	_, path := tunnelSetup(t)
	st, err := os.Stat(path)
	if err != nil || st.Mode().Perm() != 0o600 {
		t.Fatalf("tunnel socket mode: %v %v", st.Mode(), err)
	}
	res, body := tunnelGet(t, path, "neomoon-tunnel 1 laptop -\n", "GET", "/roles")
	if res == nil || res.StatusCode != 200 {
		t.Fatalf("a tunnel device needs no key: %v %s", res, body)
	}
	// a key the client sends changes nothing, not even a real device's: the line says read-only
	res, _ = tunnelGet(t, path, "neomoon-tunnel 1 laptop readonly\n", "POST", "/upload?name=a.txt", keyHeader+": k3y")
	if res == nil || res.StatusCode != http.StatusForbidden {
		t.Fatalf("a read-only tunnel device uploaded: %v", res)
	}
}

func TestTunnelRefusesABadLine(t *testing.T) {
	_, path := tunnelSetup(t)
	for _, first := range []string{
		"", // the remote client's bytes first: no line from the service
		"neomoon-tunnel 2 laptop -\n",
		"neomoon-tunnel 1 Laptop -\n",
		"neomoon-tunnel 1 neomoon-desktop -\n",
		"neomoon-tunnel 1 neomoon-desktop -\n",
		"neomoon-tunnel 1 laptop root\n",
		"neomoon-tunnel 1 laptop\n",
		"neomoon-tunnel 1 " + strings.Repeat("a", 200) + " -\n",
	} {
		if res, body := tunnelGet(t, path, first, "GET", "/roles"); res != nil {
			t.Errorf("line %q was served: %d %s", first, res.StatusCode, body)
		}
	}
}

func TestProxySocketCannotClaimATunnelDevice(t *testing.T) {
	s, _, _ := setup(t)
	if rec := do(t, s, "tunnel", "GET", "/roles", ""); rec.Code != http.StatusUnauthorized {
		t.Fatalf("the placeholder key was accepted: %d", rec.Code)
	}
}

func TestTunnelDeviceReadsTheCertificate(t *testing.T) {
	s, path := tunnelSetup(t)
	os.WriteFile(s.client.ca, []byte("-----BEGIN CERTIFICATE-----\nAAEC\n-----END CERTIFICATE-----\n"), 0o600)
	if res, _ := tunnelGet(t, path, "neomoon-tunnel 1 laptop -\n", "GET", "/ca.crt"); res == nil || res.StatusCode != 200 {
		t.Fatalf("the certificate is the tunnel device's to read: %v", res)
	}
}
