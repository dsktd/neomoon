package main

import (
	"encoding/json"
	"net/http"
	"os"
)

// GET /client/path answers how the device reaches the host: its entry of the iroh service's
// paths.json ({"path":"direct"|"relay","addr","rtt_ms","time"}, written by neomoon-iroh while the
// device is connected), or {"path":"lan"} for a request that did not come through the tunnel door
// or whose device has no entry.
func (s *Server) pathRoute(w http.ResponseWriter, r *http.Request) {
	dev, ok := s.auth(w, r)
	if !ok {
		return
	}
	out := json.RawMessage(`{"path":"lan"}`)
	if _, tunnel := tunnelDevice(r); tunnel {
		var m map[string]json.RawMessage
		if b, err := os.ReadFile(s.irohPaths); err == nil && json.Unmarshal(b, &m) == nil && m[dev.Name] != nil {
			out = m[dev.Name]
		}
	}
	writeBlob(w, out)
}
