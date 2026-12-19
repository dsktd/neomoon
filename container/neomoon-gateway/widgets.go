package main

import (
	"errors"
	"os"
	"path/filepath"
	"regexp"
)

// Widget state is shared by every device: the text of the first answer to a transcript widget
// is kept in <dir>/<message uuid>/<widget id>, written by the gateway for a device's answer and by
// the desktop Neomoon for its own. A second answer to the same widget is not sent.

var (
	widgetReply = regexp.MustCompile(`^\[(?:clicked|set) ([A-Za-z0-9_.-]{1,64})(?:=[^\]\n]*)? on ([A-Za-z0-9_-]{1,64})\]`)
	errAnswered = errors.New("already answered")
)

// widgetKey is the uuid and id a widget reply names, or empty strings.
func widgetKey(text string) (uuid, id string) {
	if m := widgetReply.FindStringSubmatch(text); m != nil {
		return m[2], m[1]
	}
	return "", ""
}

// widgetClaim writes TEXT as the answer of its widget; errAnswered when one is already kept.
func widgetClaim(dir, text string) error {
	uuid, id := widgetKey(text)
	if dir == "" || uuid == "" {
		return nil
	}
	if err := os.MkdirAll(filepath.Join(dir, uuid), 0o700); err != nil {
		return err
	}
	f, err := os.OpenFile(filepath.Join(dir, uuid, id), os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if errors.Is(err, os.ErrExist) {
		return errAnswered
	}
	if err != nil {
		return err
	}
	_, err = f.WriteString(text)
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	return err
}
