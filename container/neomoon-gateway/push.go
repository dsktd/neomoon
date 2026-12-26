package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"syscall"
	"time"
)

// Push: a paired phone registers the UnifiedPush endpoint its app got (the /act kind push, args
// endpoint; an empty one unregisters), kept as devices/<name>/push-endpoint. The journal hands
// every new record to Pusher.Record, and the phone-worthy ones (a bus message to the user, a new
// pending approval) go to every registered endpoint as JSON {title, message, target[, deny]}, where
// target is the query neomoon-phone-intent opens on a tap and deny is an approval's request id, which
// the phone's notification answers with a Deny button (neomoon-iroh act). Only a device that may answer
// (not read-only) gets it. There is no Approve button: an allow from a phone is the terminal's, never a
// container's (docs/ask-sign.md). Status adds a silent {kind:"status", roles, waiting} for the
// home-screen widget. Only endpoints a device registered are posted to,
// only while the device exists; the payload carries no key, nonce or request content. A failed
// post is logged and never reaches the event.

const (
	pushEndpointMax = 1024
	pushMaxAge      = 5 * time.Minute
)

type Push struct {
	Title   string `json:"title"`
	Message string `json:"message"`
	Target  string `json:"target"`
	Deny    string `json:"deny,omitempty"` // an approval's request id: the notification then has a Deny button
}

type Pusher struct {
	devices Devices
	approve string // ~/claude/.services/approve
	client  *http.Client
	mu      sync.Mutex
	sent    map[string]bool // approval ids already pushed
	busyDir string          // ~/claude/.services/busy, one <role>.json per role
	unread  int             // bus messages to the user since the user last wrote
	last    string          // the status payload last sent
	lastAt  time.Time
	lastWt  int
	wg      sync.WaitGroup // the posts in flight, for tests
}

func newPusher(devices Devices, approve, busyDir string) *Pusher {
	return &Pusher{devices: devices, approve: approve, busyDir: busyDir, client: pushClient(), sent: map[string]bool{}}
}

// pushClient posts only to public addresses: the dialer checks the resolved IP itself, so a name
// that points at loopback, a LAN or link-local host (or rebinds there) is refused, and redirects
// and proxies are off. A device's endpoint is its own word, not the gateway's to aim inward.
func pushClient() *http.Client {
	d := &net.Dialer{Timeout: 10 * time.Second, Control: func(_, address string, _ syscall.RawConn) error {
		host, _, err := net.SplitHostPort(address)
		ip := net.ParseIP(host)
		if err != nil || ip == nil || !publicIP(ip) {
			return errors.New("push: endpoint address is not public")
		}
		return nil
	}}
	return &http.Client{
		Timeout:       15 * time.Second,
		Transport:     &http.Transport{DialContext: d.DialContext, DisableKeepAlives: true},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
}

func publicIP(ip net.IP) bool {
	if ip4 := ip.To4(); ip4 != nil && ip4[0] == 100 && ip4[1]&0xc0 == 64 { // CGNAT 100.64/10
		return false
	}
	return ip.IsGlobalUnicast() && !ip.IsPrivate() && !ip.IsLoopback() && !ip.IsLinkLocalUnicast()
}

func pushEndpointPath(devices Devices, name string) string {
	return filepath.Join(devices.dir, name, "push-endpoint")
}

// checkEndpoint accepts an https URL with a host and no user info, the shape a distributor gives.
func checkEndpoint(endpoint string) error {
	u, err := url.Parse(endpoint)
	if err != nil || len(endpoint) > pushEndpointMax || u.Scheme != "https" || u.Host == "" || u.User != nil {
		return errors.New("push: endpoint must be an https URL of at most 1024 bytes")
	}
	return nil
}

// Register stores ENDPOINT as the device's, or removes it when ENDPOINT is empty.
func (p *Pusher) Register(dev Device, endpoint string) error {
	path := pushEndpointPath(p.devices, dev.Name)
	if endpoint == "" {
		if err := os.Remove(path); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		return nil
	}
	if err := checkEndpoint(endpoint); err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	return writeAtomic(path, []byte(endpoint))
}

// endpoints are the registered endpoints, by device, of the devices that still exist, still valid.
func (p *Pusher) endpoints() map[Device]string {
	out := map[Device]string{}
	for _, dev := range p.devices.List() {
		body, err := os.ReadFile(pushEndpointPath(p.devices, dev.Name))
		if ep := strings.TrimSpace(string(body)); err == nil && checkEndpoint(ep) == nil {
			out[dev] = ep
		}
	}
	return out
}

// Record pushes what REC raises, if anything.
func (p *Pusher) Record(rec Record) {
	p.countUnread(rec)
	for _, m := range p.pushes(rec) {
		p.send(m)
	}
}

func (p *Pusher) pushes(rec Record) []Push {
	switch {
	case rec.Kind == "bus":
		var m struct {
			From, To, Alarm, Msg string
			TS                   int64
		}
		// a message older than pushMaxAge is a backlog read, not news
		if json.Unmarshal(rec.Data, &m) != nil || m.To != "user" || strings.TrimSpace(m.Msg) == "" ||
			time.Since(time.Unix(m.TS, 0)) > pushMaxAge {
			return nil
		}
		target := "region=main"
		if roleName.MatchString(m.From) {
			target = "role=" + m.From
		}
		return []Push{{Title: oneLine(m.From+": "+m.Alarm, 80), Message: oneLine(m.Msg, 300), Target: target}}
	case rec.Kind == "scene" && rec.Source == "approve.json":
		return p.newApprovals(time.Now())
	}
	return nil
}

// newApprovals are the pending requests not pushed yet: their tool only, never their input.
func (p *Pusher) newApprovals(now time.Time) []Push {
	files, _ := filepath.Glob(filepath.Join(p.approve, "requests", "*.json"))
	p.mu.Lock()
	defer p.mu.Unlock()
	var out []Push
	for _, f := range files {
		id := strings.TrimSuffix(filepath.Base(f), ".json")
		if p.sent[id] || !approveID.MatchString(id) || !requestPending(f, now) {
			continue
		}
		if _, err := os.Stat(filepath.Join(p.approve, "answers", id)); err == nil {
			continue
		}
		var r struct{ Tool string }
		body, _ := os.ReadFile(f)
		json.Unmarshal(body, &r)
		p.sent[id] = true
		out = append(out, Push{Title: "Approval needed", Message: oneLine(r.Tool, 80), Target: "region=main", Deny: id})
	}
	return out
}

// countUnread keeps the bus messages to the user that no word of the user's has followed.
func (p *Pusher) countUnread(rec Record) {
	var m struct{ From, To string }
	if rec.Kind != "bus" || json.Unmarshal(rec.Data, &m) != nil {
		return
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if m.To == "user" {
		p.unread++
	} else if m.From == "user" {
		p.unread = 0
	}
}

type roleStatus struct {
	Name string `json:"name"`
	Busy bool   `json:"busy"`
}

type statusPush struct {
	Kind    string       `json:"kind"`
	Roles   []roleStatus `json:"roles"`
	Waiting int          `json:"waiting"`
}

// Status sends the phone's widget its silent {kind:"status"} push when the roles' busy state or
// the count waiting on the user changed: at most one a minute, a rise of the count at once. A role
// is listed when it has a busy file; the count is the pending approvals and the unread bus words.
func (p *Pusher) Status(now time.Time) {
	st := statusPush{Kind: "status", Roles: []roleStatus{}}
	for role, entry := range rolesRegistry() {
		body, err := os.ReadFile(filepath.Join(p.busyDir, role+".json"))
		var b struct{ State string }
		if err != nil || json.Unmarshal(body, &b) != nil {
			continue
		}
		name := entry.Name
		if name == "" {
			name = role
		}
		st.Roles = append(st.Roles, roleStatus{name, b.State == "busy"})
	}
	sort.Slice(st.Roles, func(i, j int) bool { return st.Roles[i].Name < st.Roles[j].Name })
	files, _ := filepath.Glob(filepath.Join(p.approve, "requests", "*.json"))
	p.mu.Lock()
	st.Waiting = p.unread
	for _, f := range files {
		id := strings.TrimSuffix(filepath.Base(f), ".json")
		if _, err := os.Stat(filepath.Join(p.approve, "answers", id)); err != nil && approveID.MatchString(id) && requestPending(f, now) {
			st.Waiting++
		}
	}
	body, _ := json.Marshal(st)
	if string(body) == p.last || (st.Waiting <= p.lastWt && now.Sub(p.lastAt) < time.Minute) || len(p.endpoints()) == 0 {
		p.mu.Unlock()
		return
	}
	p.last, p.lastAt, p.lastWt = string(body), now, st.Waiting
	p.mu.Unlock()
	p.send(st)
}

// requestPending is whether the approval request file FILE is still waiting at NOW.
func requestPending(file string, now time.Time) bool {
	body, err := os.ReadFile(file)
	if err != nil {
		return false
	}
	var r struct{ Since, Timeout float64 }
	if json.Unmarshal(body, &r) != nil || r.Since == 0 {
		return true
	}
	if r.Timeout == 0 {
		r.Timeout = 60
	}
	return float64(now.Unix())-r.Since <= r.Timeout
}

// clip is S cut to N runes, with an ellipsis when it was longer.
func clip(s string, n int) string {
	r := []rune(s)
	if len(r) <= n {
		return s
	}
	return string(r[:n-1]) + "…"
}

// oneLine is S clipped to N runes with its whitespace runs made one space.
func oneLine(s string, n int) string { return clip(strings.Join(strings.Fields(s), " "), n) }

// send posts M to every endpoint, each in its own goroutine; the outcome is logged by device name,
// never with the endpoint, which is the device's capability (an accepted status push is not logged).
func (p *Pusher) send(m any) {
	for dev, ep := range p.endpoints() {
		name, m := dev.Name, m
		if pm, ok := m.(Push); ok && dev.ReadOnly {
			pm.Deny = ""
			m = pm
		}
		body, _ := json.Marshal(m)
		p.wg.Add(1)
		go func() {
			defer p.wg.Done()
			resp, err := p.client.Post(ep, "application/json", bytes.NewReader(body))
			if err != nil {
				log.Printf("neomoon-gateway: push to %s failed: %v", name, errors.Unwrap(err))
				return
			}
			resp.Body.Close()
			if resp.StatusCode/100 != 2 {
				log.Printf("neomoon-gateway: push to %s failed: %s", name, resp.Status)
			} else if _, ok := m.(Push); ok {
				log.Printf("neomoon-gateway: push to %s accepted", name)
			}
		}()
	}
}
