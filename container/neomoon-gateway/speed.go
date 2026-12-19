package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"path/filepath"
	"strconv"
	"time"
)

// /speed measures a link for an authenticated device: GET /speed?bytes=N streams N bytes (0 is the
// latency ping), POST /speed reads and discards its body and answers the count, and POST /speed/log
// appends the device's result, one JSON line with the time and the device, to speed.jsonl.

var speedChunk = make([]byte, 64<<10)

// speedCap is the byte cap of one transfer: the download cap.
func (s *Server) speedCap() int64 {
	if s.downloadMax > 0 {
		return s.downloadMax
	}
	return downloadMaxDefault
}

func (s *Server) speed(w http.ResponseWriter, r *http.Request) {
	dev, ok := s.auth(w, r)
	if !ok {
		return
	}
	switch {
	case r.URL.Path == "/speed/log" && r.Method == http.MethodPost:
		var rec map[string]any
		if json.NewDecoder(http.MaxBytesReader(w, r.Body, 4<<10)).Decode(&rec) != nil || rec == nil {
			http.Error(w, "speed: a small JSON object is needed", http.StatusBadRequest)
			return
		}
		rec["ts"], rec["device"] = time.Now().UTC().Format(time.RFC3339), dev.Name
		line, _ := json.Marshal(rec)
		if err := appendLine(filepath.Join(filepath.Dir(s.devices.dir), "speed.jsonl"), line); err != nil {
			http.Error(w, "speed: "+err.Error(), http.StatusInternalServerError)
		}
	case r.URL.Path == "/speed" && r.Method == http.MethodPost:
		n, _ := io.Copy(io.Discard, http.MaxBytesReader(w, r.Body, s.speedCap()))
		fmt.Fprint(w, n)
	case r.URL.Path == "/speed" && r.Method == http.MethodGet:
		n, err := strconv.ParseInt(r.URL.Query().Get("bytes"), 10, 64)
		if err != nil || n < 0 || n > s.speedCap() {
			http.Error(w, "speed: bytes are over the cap", http.StatusBadRequest)
			return
		}
		w.Header().Set("Content-Type", "application/octet-stream")
		w.Header().Set("Content-Length", strconv.FormatInt(n, 10))
		for ; n > 0; n -= int64(len(speedChunk)) {
			if _, err := w.Write(speedChunk[:min(n, int64(len(speedChunk)))]); err != nil {
				return
			}
		}
	default:
		http.Error(w, "speed: GET or POST /speed, POST /speed/log", http.StatusMethodNotAllowed)
	}
}
