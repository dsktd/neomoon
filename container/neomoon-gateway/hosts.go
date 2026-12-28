package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"
)

// The sessions of the user's other hosts (docs/remote-run.md, "The devices of another host"). A device
// follows HOST:ROLE as a role of this host, through the socket of this host's unit neomoon-run, as the
// desktop's editor does. Every request names the device, in a form that a unit without `devices`
// refuses, and the other host decides: this gateway only asks. What a device writes there goes through
// the unit's second socket, for the user's words; everything else but the read mark is refused here
// (doOp) and again there (link.py).

var (
	hostRoleRe = regexp.MustCompile(`\A([a-z0-9][a-z0-9-]{0,31}):([a-z][a-z0-9_-]{0,31})\z`)
	hostsEvery = time.Minute      // how old the answers may be while a device is there to see them
	hostReach  = 20 * time.Second // the unit gives a host 15 s to answer
	wordsWait  = 40 * time.Second
)

const wordsSock = "/run/neomoon-words/sock" // only the editor's containers have it (run.nu, words-host)

type hostRole struct {
	Key    string `json:"key"`
	Name   string `json:"name"`
	Colour any    `json:"colour"`
}

// hostsDoc is the client's document ui/hosts: what the other hosts call this one, their roles, and the
// hosts whose roles the user can write to from here, and the id of each, by which a host with another
// name is known again.
type hostsDoc struct {
	Self  string                `json:"self"`
	Hosts map[string][]hostRole `json:"hosts"`
	Words []string              `json:"words"`
	IDs   map[string]string     `json:"ids,omitempty"`
}

// named keeps of the hosts those in NAMES, the config's. The roles of one that got another name since
// go to that name: the same one of IDS says so.
func (d *hostsDoc) named(names map[string]bool, ids map[string]string) {
	moved := map[string][]hostRole{}
	for was, id := range d.IDs {
		for name, now := range ids {
			if now == id && name != was && names[name] && d.Hosts[was] != nil {
				moved[name] = d.Hosts[was]
				delete(d.Hosts, was)
			}
		}
	}
	for name := range d.Hosts {
		if !names[name] {
			delete(d.Hosts, name)
		}
	}
	for name, roles := range moved {
		d.Hosts[name] = roles
	}
	if len(ids) > 0 { // a unit from before them names none
		d.IDs = ids
	}
}

// Hosts keeps what the other hosts last said, in memory and in a file, so that one that is off keeps
// its tabs.
type Hosts struct {
	file  string // "" keeps nothing
	mu    sync.Mutex
	read  bool
	asked time.Time
	doc   hostsDoc
}

// change replaces the document by what F makes of a copy, and its file when it is another one.
func (h *Hosts) change(f func(*hostsDoc)) {
	h.mu.Lock()
	defer h.mu.Unlock()
	next := h.doc
	next.Hosts = map[string][]hostRole{}
	for k, v := range h.doc.Hosts {
		next.Hosts[k] = v
	}
	f(&next)
	was, _ := json.Marshal(h.doc)
	now, _ := json.Marshal(next)
	h.doc = next
	if h.file != "" && !bytes.Equal(was, now) {
		writeAtomic(h.file, now)
	}
}

// otherHosts is what is known of the other hosts, at once. When that is old they are asked in the
// background, in the name of DEVICE: one that is off keeps nobody waiting.
func (s *Server) otherHosts(device string) hostsDoc {
	h := &s.hosts
	h.mu.Lock()
	defer h.mu.Unlock()
	if !h.read {
		h.read = true
		if body, err := os.ReadFile(h.file); err == nil {
			json.Unmarshal(body, &h.doc)
		}
	}
	if time.Since(h.asked) > hostsEvery {
		h.asked = time.Now()
		go s.askHosts(device)
	}
	return h.doc
}

// rolesFrame is the roles that run here, and beside them the other hosts' when there are any: a client
// from before them reads `roles` alone.
func (s *Server) rolesFrame(device string) map[string]any {
	f := map[string]any{"roles": s.liveRoles()}
	if doc := s.otherHosts(device); len(doc.Hosts) > 0 {
		f["hosts"] = doc
	}
	return f
}

func (s *Server) askHosts(device string) {
	conn, closeConn, err := s.dialUnit(context.Background(), map[string]any{"host": ""}, time.Now().Add(hostReach))
	if err != nil {
		return // no unit now: what is known stays
	}
	defer closeConn()
	var said struct {
		Out   string
		Words []string
		IDs   map[string]string
	}
	line, err := firstLine(conn)
	if err != nil || json.Unmarshal(line, &said) != nil {
		return
	}
	names := map[string]bool{}
	for _, name := range strings.Fields(said.Out) {
		names[name] = deviceName.MatchString(name) // what an editor there takes for a sender, too
	}
	s.hosts.change(func(doc *hostsDoc) {
		doc.Words = said.Words
		doc.named(names, said.IDs)
	})
	for name, ok := range names {
		if ok {
			go s.askHost(name, device)
		}
	}
}

// askHost asks HOST for its roles. A host that says that it shows devices nothing is forgotten; one that
// is off, or too old to say so, stays as it was: known or not.
func (s *Server) askHost(host, device string) {
	conn, closeConn, err := s.dialHost(context.Background(), host, "", device, time.Now().Add(hostReach))
	var no hostRefusal
	if errors.As(err, &no) && no.Devices != nil && !*no.Devices {
		s.hosts.change(func(doc *hostsDoc) { delete(doc.Hosts, host) })
	}
	if err != nil {
		return
	}
	defer closeConn()
	var said struct {
		You   string
		Roles []hostRole
	}
	line, err := firstLine(conn)
	if err != nil || json.Unmarshal(line, &said) != nil || said.You == "" {
		return
	}
	roles := []hostRole{}
	for _, r := range said.Roles {
		if roleRe.MatchString(r.Key) {
			roles = append(roles, r)
		}
	}
	s.hosts.change(func(doc *hostsDoc) { doc.Self, doc.Hosts[host] = said.You, roles })
}

// hostRefusal is why a session of another host is not to be had: that host's answer, or that none came.
type hostRefusal struct {
	Why     string `json:"refused"`
	Devices *bool  `json:"devices"`
}

func (r hostRefusal) Error() string { return r.Why }

func (s *Server) dialUnit(ctx context.Context, request any, deadline time.Time) (net.Conn, func(), error) {
	conn, closeConn, err := dialShim(ctx, filepath.Join(s.servicesDir(), "remote-run/sock"), deadline)
	if err != nil {
		return nil, nil, err
	}
	b, _ := json.Marshal(request)
	conn.Write(append(b, '\n')) // one that fails shows as no answer
	return conn, closeConn, nil
}

// dialHost joins DEVICE to the session of ROLE on HOST ("" asks for its roles); what comes next on the
// connection is that session's. An error is a hostRefusal, or that there is no unit here.
func (s *Server) dialHost(ctx context.Context, host, role, device string, deadline time.Time) (net.Conn, func(), error) {
	reach := time.Now().Add(hostReach)
	if !deadline.IsZero() && deadline.Before(reach) {
		reach = deadline
	}
	conn, closeConn, err := s.dialUnit(ctx, map[string]any{"host": host, "session": map[string]string{"of": role, "device": device}}, reach)
	if err != nil {
		return nil, nil, err
	}
	var said struct {
		OK bool
		hostRefusal
	}
	line, err := firstLine(conn)
	if err != nil || json.Unmarshal(line, &said) != nil || !said.OK {
		closeConn()
		if said.Why == "" {
			said.Why = host + " does not answer"
		}
		return nil, nil, said.hostRefusal
	}
	conn.SetDeadline(deadline)
	return conn, closeConn, nil
}

// firstLine reads the line CONN says next and not a byte more: what follows it is another reader's.
func firstLine(conn net.Conn) ([]byte, error) {
	var line []byte
	for c := make([]byte, 1); len(line) < 64<<10; {
		if _, err := conn.Read(c); err != nil {
			return nil, err
		}
		if c[0] == '\n' {
			return line, nil
		}
		line = append(line, c[0])
	}
	return nil, errors.New("too long a line")
}

// dialDoc connects DEV to the owner of document DOC, here or on another host.
func (s *Server) dialDoc(ctx context.Context, dev Device, doc string, deadline time.Time) (net.Conn, func(), error) {
	if m := hostRoleRe.FindStringSubmatch(strings.TrimPrefix(doc, "session/")); m != nil {
		return s.dialHost(ctx, m[1], m[2], dev.Name, deadline)
	}
	return dialShim(ctx, s.shimSock(doc), deadline)
}

// hostWords sends the user's words BODY to ROLE of HOST, once per ID: an editor there puts them in the
// role's box. An answer that does not come is `disconnected`: the client keeps the message and sends it
// again with its id, which the other end takes once.
func (a *Actor) hostWords(dev Device, id, host, role string, body []byte) (string, error) {
	conn, closeConn, err := dialShim(context.Background(), a.words, time.Now().Add(wordsWait))
	if err != nil {
		return "", errors.New("compose: no way to write to another host from here")
	}
	defer closeConn()
	enc := json.NewEncoder(conn)
	enc.SetEscapeHTML(false) // the unit takes a request of 32 kB
	enc.Encode(map[string]any{"host": host, "words": map[string]any{
		"device": dev.Name, "say": map[string]string{"to": role, "id": id, "text": string(body)}}})
	var said struct{ OK, Refused string }
	line, err := bufio.NewReader(conn).ReadBytes('\n')
	switch {
	case err != nil || json.Unmarshal(line, &said) != nil || said.OK == "" && said.Refused == "":
		return "", errors.New("disconnected")
	case said.OK == "":
		return "", errors.New(said.Refused)
	}
	return id, nil
}
