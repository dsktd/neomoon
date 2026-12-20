// neomoon-gateway: the remote Neomoon's one door to the host (design 3.6b). It follows the
// records the host Neomoon reads (bus inboxes, approval scenes, any `sources` lines) into one
// numbered journal, which feeds the phone's pushes (push.go), and serves, to devices holding a key:
//
//	POST /act                    one typed action (compose, alarm, approve, api allow-list, signin, haiku, push)
//	POST /voice                  one spoken question for the voice role, answered in the request (voice.go)
//	GET  /state/<doc>?since=     long poll of one document (session/<role>, tasks, inbox) from its owner (relay.go)
//	POST /op                     one input op for a session, the device's right checked per op (relay.go)
//	GET  /mux?caps=mux           one long stream of NDJSON frames for every followed document; POST /mux/up takes the client's frames (mux.go)
//	GET  /p/<id>                the pairing page of a live code, no key (page.go)
//	POST /pair                   a one-time pairing code for a new device key (pair.go)
//	GET  /client/path            how the device reaches the host: direct, relay (with rtt) or lan (path.go)
//	GET  /client/forwards        the services the device may reach over iroh besides the gateway (forwards.go)
//	GET  /client/bundle          the new client as one version with a load order (bundle.go); /manifest, /version, ?files=
//	GET  /client/boot            the new client's init.el block; /client/boot.el the file it loads (bundle.go)
//	GET  /speed?bytes=N, POST /speed, POST /speed/log   link speed test and its log (speed.go)
//	GET  /client/apk/manifest    the phone app's APK: version code, sha256, URL; /client/apk/neomoon.apk the file (apk.go)
//	GET  /client/pair/neomoon.apk?link=  the APK stamped with a live pairing's link, no key (apk.go)
//	GET  /fonts                  Neomoon's font files (NEOMOON_FONTS, colon-separated), framed as the bundle
//	GET  /ca.crt                 the proxy's root certificate, to pin on first use (a live pairing's id too)
//
// It listens on a Unix socket in its service directory, which the proxy in the manager's
// container reaches over the shared ~/claude, so it is only ever behind the proxy's TLS; the
// proxy's login is skipped here (an own-auth marker), because every endpoint checks for itself.
// The key goes in the X-Neomoon-Key header (the old X-Homun-Key is still read, for devices paired
// before the rename). /ca.crt also takes the id of a live pairing (X-Neomoon-Pair, or the old
// X-Homun-Pair), for the phone's first start. A second socket, `tunnel`, takes connections whose
// device a local service has already established (tunnel.go); it asks no key.
//
//	neomoon-gateway serve   (GATEWAY_DIR: the service directory; device keys come from its devices/;
//	                          GATEWAY_LISTEN=127.0.0.1:<port> listens there instead, for tests)
package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

const defaultSources = `bus lines ~/claude/.services/bus/*/inbox.jsonl
scene files ~/claude/.homun/state/stage/*.json
closed files ~/claude/.homun/state/stage/closed/*.json
transcript pinned ~/claude
transcript roles /mnt/*-claude
boxchat lines ~/claude/.services/*-chat/*.jsonl
glance files ~/claude/.homun/state/phone/glance.json
`

type Server struct {
	devices     Devices
	treeFile    string     // device to "dev": which Elisp tree a device's bundle comes from (bundle.go)
	devSrc      string     // the live checkout's Elisp, the "dev" tree; "" serves one tree
	treeMu      sync.Mutex // one writer of treeFile
	irohPaths   string     // neomoon-iroh's paths.json: how each connected device reaches the host (path.go)
	irohAllowed string     // neomoon-iroh's allowed: its devices and their +services (forwards.go)
	journal     *Journal
	actor       *Actor
	beat        time.Duration
	client      Client
	pairs       Pairings
	devlog      *DevLog
	uploads     string        // where /upload saves: <dir>/<device>/<timestamp>-<name>
	uploadMax   int64         // the byte cap of one upload; 0 is 25 MB
	downloads   string        // where /download serves from, read-only
	fileRoot    string        // the tree /file serves from, read-only (files.go): ~/claude
	downloadMax int64         // the byte cap of one download; 0 is 200 MB
	voice       string        // the voice role's directory: enabled, requests/, answers/ (voice.go)
	voiceWait   time.Duration // how long /voice waits for an answer; 0 is 8 s
	services    string        // the owners' sockets live under it (relay.go); empty is ~/claude/.services
	termMirror  string        // the host terminal's mirror (term.go); empty is $NEOMOON_TERM_MIRROR or its default
	muxes       sync.Map      // the live multiplexed channels by id (mux.go)
	apk         *APK          // the phone app's APK for runtime updates (apk.go); nil serves none
}

// The headers a device's key and a pairing's id come in; the old names stay readable for the
// devices paired before the rename (until the phone pairs again).
const (
	keyHeader  = "X-Neomoon-Key"
	pairHeader = "X-Neomoon-Pair"
)

func headerOr(r *http.Request, name, old string) string {
	if v := r.Header.Get(name); v != "" {
		return v
	}
	return r.Header.Get(old)
}

func deviceKey(r *http.Request) string { return headerOr(r, keyHeader, "X-Homun-Key") }

func (s *Server) auth(w http.ResponseWriter, r *http.Request) (Device, bool) {
	dev, ok := tunnelDevice(r)
	if !ok {
		dev, ok = s.devices.Check(deviceKey(r))
	}
	if !ok {
		http.Error(w, "unknown device key", http.StatusUnauthorized)
	} else if s.devlog != nil {
		s.devlog.Seen(dev.Name)
	}
	return dev, ok
}

func (s *Server) ca(w http.ResponseWriter, r *http.Request) {
	if _, ok := tunnelDevice(r); ok {
		s.client.serveCA(w, r)
		return
	}
	if _, ok := s.devices.Check(deviceKey(r)); ok || s.pairs.Live(headerOr(r, pairHeader, "X-Homun-Pair")) {
		s.client.serveCA(w, r)
		return
	}
	http.Error(w, "a device key or pairing code is needed", http.StatusForbidden)
}

func (s *Server) fontsRoute(w http.ResponseWriter, r *http.Request) {
	if _, ok := s.auth(w, r); ok {
		s.client.ServeFonts(w, r)
	}
}

// pair exchanges a pairing code (JSON {"code": ...}) for the device and its new key, once.
func (s *Server) pair(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "POST only", http.StatusMethodNotAllowed)
		return
	}
	var req struct{ Code string }
	if err := json.NewDecoder(io.LimitReader(r.Body, 4<<10)).Decode(&req); err != nil {
		http.Error(w, "bad request: "+err.Error(), http.StatusBadRequest)
		return
	}
	dev, key, err := s.pairs.Redeem(req.Code)
	if errors.Is(err, errPair) {
		time.Sleep(time.Second) // a guess costs a second, on top of the code being used up
		// 403, not 401: url.el answers a 401 by asking for a login, which hangs a first start
		http.Error(w, err.Error(), http.StatusForbidden)
		return
	}
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	log.Printf("neomoon-gateway: paired device %s", dev.Name)
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(map[string]any{"device": dev, "key": key})
}

func (s *Server) act(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "POST only", http.StatusMethodNotAllowed)
		return
	}
	dev, ok := s.auth(w, r)
	if !ok {
		return
	}
	var act Action
	if err := json.NewDecoder(io.LimitReader(r.Body, 128<<10)).Decode(&act); err != nil {
		http.Error(w, "bad action: "+err.Error(), http.StatusBadRequest)
		return
	}
	res := s.actor.Do(dev, act)
	w.Header().Set("Content-Type", "application/json")
	if !res.OK && res.Error == errDenied.Error() {
		w.WriteHeader(http.StatusForbidden)
	}
	json.NewEncoder(w).Encode(res)
}

func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/act", s.act)
	mux.HandleFunc("/upload", s.upload)
	mux.HandleFunc("/download", s.download)
	mux.HandleFunc("/speed", s.speed)
	mux.HandleFunc("/speed/log", s.speed)
	mux.HandleFunc("/file", s.fileRoute)
	mux.HandleFunc("/voice", s.voiceAsk)
	mux.HandleFunc("/state/", s.stateRoute)
	mux.HandleFunc("/roles", s.rolesRoute)
	mux.HandleFunc("/op", s.opRoute)
	mux.HandleFunc("/result", s.resultRoute)
	mux.HandleFunc("/turn", s.turnRoute)
	mux.HandleFunc("/mux", s.muxRoute)
	mux.HandleFunc("/mux/up", s.muxUpRoute)
	mux.HandleFunc("/pair", s.pair)
	mux.HandleFunc("/p/", s.page)
	mux.HandleFunc("/client/bundle", s.bundleRoute)
	mux.HandleFunc("/client/bundle/", s.bundleRoute)
	mux.HandleFunc("/client/path", s.pathRoute)
	mux.HandleFunc("/client/forwards", s.forwardsRoute)
	mux.HandleFunc("/client/boot", s.bootRoute)
	mux.HandleFunc("/client/boot.el", s.bootFileRoute)
	mux.HandleFunc("/client/apk/", s.apkRoute)
	mux.HandleFunc("/client/pair/neomoon.apk", s.pairAPKRoute)
	mux.HandleFunc("/fonts", s.fontsRoute)
	mux.HandleFunc("/ca.crt", s.ca)
	return mux
}

func serve(here, home, bus string) error {
	text := defaultSources
	if body, err := os.ReadFile(filepath.Join(here, "sources")); err == nil {
		text = string(body)
	}
	sources, err := ParseSources(text, home)
	if err != nil {
		return err
	}
	j := NewJournal(time.Now().Unix())
	j.Scan(sources)
	// set after the first scan, so the backlog read at start pushes nothing
	devices := Devices{dir: filepath.Join(here, "devices")}
	pusher := newPusher(devices, filepath.Join(home, "claude/.services/approve"), filepath.Join(home, "claude/.services/busy"))
	j.notify = pusher.Record
	widgets := filepath.Join(home, "claude/.homun/state/widgets")
	go func() {
		for range time.Tick(time.Second) {
			j.Scan(sources)
		}
	}()
	emacs := strings.Fields(envOr("NEOMOON_EMACS", ""))
	if len(emacs) == 0 {
		// Neomoon's API as words, never evaluated: the bus to the primary daemon, whose one
		// fallback is in neomoond
		emacs = []string{"neomoond", "rpc", "call"}
	}
	devlog := &DevLog{dir: devices.dir, now: time.Now}
	go func() {
		status := filepath.Join(filepath.Dir(here), "status", "status.json")
		for range time.Tick(time.Minute) {
			devlog.WatchLink(status, func(text string) error {
				return busMsg(bus, []string{"NEOMOON_ROLE=" + gatewayName}, "manager", "device-unreachable", text)
			})
		}
	}()
	s := &Server{
		devlog:      devlog,
		devices:     devices,
		pairs:       Pairings{dir: filepath.Join(here, "pair"), devices: devices, now: time.Now},
		journal:     j,
		uploads:     filepath.Join(home, "claude/.services/uploads"),
		uploadMax:   int64(envInt("NEOMOON_UPLOAD_MAX_MB", 25)) << 20,
		downloads:   filepath.Join(home, "claude/.services/downloads/files"),
		fileRoot:    filepath.Join(home, "claude"),
		downloadMax: int64(envInt("NEOMOON_DOWNLOAD_MAX_MB", 200)) << 20,
		voice:       filepath.Join(home, "claude/.services/voice"),
		voiceWait:   time.Duration(envInt("NEOMOON_VOICE_WAIT_S", 8)) * time.Second,
		beat:        25 * time.Second,
		apk:         &APK{path: envOr("NEOMOON_APK", filepath.Join(here, "apk", apkName))},
		treeFile:    filepath.Join(here, "tree.json"),
		irohPaths:   envOr("NEOMOON_IROH_PATHS", filepath.Join(filepath.Dir(here), "neomoon-iroh/paths.json")),
		irohAllowed: envOr("NEOMOON_IROH_ALLOWED", filepath.Join(filepath.Dir(here), "neomoon-iroh/allowed")),
		devSrc:      envOr("NEOMOON_ELISP_DEV", filepath.Join(home, "claude/_tools/neomoon/container/emacs-next")),
		client: Client{libs: bundleLibs, src: envOr("NEOMOON_ELISP", "/opt/homun/emacs-next"), ca: filepath.Join(home, "claude/.services/proxy/root.crt"),
			fonts: filepath.SplitList(envOr("NEOMOON_FONTS", ""))},
		actor: &Actor{
			bus: bus, approve: filepath.Join(home, "claude/.services/approve"), widgets: widgets,
			records: filepath.Join(home, "claude/.services/tasks/records"),
			spool:   filepath.Join(home, "claude/.services/host/requests/cockpit"),
			emacs:   emacs, logFile: filepath.Join(here, "actions.jsonl"), now: time.Now,
			done: map[string]Result{}, sendHook: busSend(bus), devlog: devlog, pusher: pusher,
			signin: &Signin{sock: envOr("NEOMOON_SIGNIN_SOCK", filepath.Join(home, "claude/.services/signin/sock"))},
			haiku:  &Haiku{sock: envOr("NEOMOON_HAIKU_SOCK", filepath.Join(home, "claude/.services/haiku/sock")), now: time.Now},
		},
	}
	go s.client.warm() // the first phone check must not pay for the Nix store glob
	sock := filepath.Join(here, "sock")
	var ln net.Listener
	if addr := os.Getenv("GATEWAY_LISTEN"); addr != "" {
		// a test gateway on 127.0.0.1:<port> (the emulator test), never the proxy's
		sock = addr
		ln, err = net.Listen("tcp", addr)
	} else {
		os.Remove(sock)
		ln, err = net.Listen("unix", sock)
		os.Chmod(sock, 0o600)
	}
	if err != nil {
		return err
	}
	tunnel, err := listenTunnel(filepath.Join(here, "tunnel"))
	if err != nil {
		return err
	}
	go func() { log.Fatalf("neomoon-gateway: tunnel door: %v", s.serveTunnel(tunnel)) }()
	log.Printf("neomoon-gateway: on %s, %d sources", sock, len(sources))
	return http.Serve(ln, s.Handler())
}

func envOr(name, fallback string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return fallback
}

func main() {
	home, _ := os.UserHomeDir()
	here := os.Getenv("GATEWAY_DIR")
	if here == "" {
		here = filepath.Join(home, "claude/.services/neomoon-gateway")
	}
	if len(os.Args) != 2 || os.Args[1] != "serve" {
		fmt.Fprintln(os.Stderr, "usage: neomoon-gateway serve (device keys: neom device on the host)")
		os.Exit(2)
	}
	// the one bus setting: GATEWAY_BUS, else under GATEWAY_DIR when that is set, else the live bus
	bus := os.Getenv("GATEWAY_BUS")
	if bus == "" && os.Getenv("GATEWAY_DIR") != "" {
		bus = filepath.Join(here, "bus")
	} else if bus == "" {
		bus = filepath.Join(home, "claude/.services/bus")
	}
	if err := serve(here, home, bus); err != nil {
		fmt.Fprintln(os.Stderr, "neomoon-gateway:", err)
		os.Exit(1)
	}
}

func envInt(name string, fallback int) int {
	if n, err := strconv.Atoi(os.Getenv(name)); err == nil && n > 0 {
		return n
	}
	return fallback
}
