package main

import (
	"encoding/json"
	"net/http"
	"os"
	"regexp"
	"slices"
	"strings"
)

var (
	nodeID      = regexp.MustCompile(`^[0-9a-f]{64}$`)
	serviceWord = regexp.MustCompile(`^\+[a-z0-9][a-z0-9_-]{0,31}$`)
	flagWords   = map[string]bool{"readonly": true, "secrets": true, "approve": true, "alarms": true}
)

var hostName = regexp.MustCompile(`^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$`)

// deviceLink is the prefix of a device link, "https://<host>/d/", from NEOMOON_DEVICE_LINK_HOST (a
// bare host name), or "" when it is unset or no host name.
func deviceLink() string {
	host := os.Getenv("NEOMOON_DEVICE_LINK_HOST")
	if !hostName.MatchString(host) {
		return ""
	}
	return "https://" + host + "/d/"
}

// socketNames are the services with a socket <name>.sock in dir, sorted.
func socketNames(dir string) (names []string) {
	files, _ := os.ReadDir(dir)
	for _, f := range files {
		name, ok := strings.CutSuffix(f.Name(), ".sock")
		if ok && f.Type() == os.ModeSocket && name != "gateway" && serviceWord.MatchString("+"+name) {
			names = append(names, name)
		}
	}
	return names
}

// GET /client/forwards answers the services the device may reach over iroh besides this gateway:
// the `+service` words of its lines in neomoon-iroh's allowed file, then the services that every
// device with a line there may reach, each once ({"forwards":["graphs","design"]}, [] when none), and
// "link", the device link prefix, when NEOMOON_DEVICE_LINK_HOST is set. A line the node itself would
// ignore (a bad id, an unknown word) is none, as allow.rs parses it.
func (s *Server) forwardsRoute(w http.ResponseWriter, r *http.Request) {
	dev, ok := s.auth(w, r)
	if !ok {
		return
	}
	out, paired := []string{}, false
	text, _ := os.ReadFile(s.irohAllowed)
	for _, line := range strings.Split(string(text), "\n") {
		line, _, _ = strings.Cut(line, "#")
		words := strings.Fields(line)
		if len(words) < 2 || !nodeID.MatchString(words[0]) || words[1] != dev.Name {
			continue
		}
		var got []string
		valid := true
		for _, word := range words[2:] {
			switch {
			case serviceWord.MatchString(word) && word != "+gateway":
				got = append(got, word[1:])
			case !flagWords[word]:
				valid = false
			}
		}
		if valid {
			out, paired = append(out, got...), true
		}
	}
	if paired {
		for _, name := range socketNames(s.irohAll) {
			if !slices.Contains(out, name) {
				out = append(out, name)
			}
		}
	}
	answer := map[string]any{"forwards": out}
	if link := deviceLink(); link != "" {
		answer["link"] = link
	}
	b, _ := json.Marshal(answer)
	writeBlob(w, b)
}
