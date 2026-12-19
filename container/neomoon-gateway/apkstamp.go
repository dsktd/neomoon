package main

// apkstamp.go: put a small value (the pairing link) into an already signed
// APK without re-signing it.
//
// An APK is [zip entries][APK Signing Block][central directory][EOCD]. The
// signing block is a size, ID-value pairs, the size again and the magic
// "APK Sig Block 42". Android verifies only the pairs whose IDs it knows (v2,
// v3, ...); an extra pair with our own ID is not covered by any signature
// (the channel-stamp trick of Walle and VasDolly). The signed digests cover
// the entries, the central directory and the EOCD with its central-directory
// offset taken as the start of the signing block, so growing the block and
// moving the central directory leaves the signature valid.

import (
	"bytes"
	"encoding/binary"
	"errors"
	"io"
)

// stampPairID is Neomoon's pair-link pair ("NMPA"); not a scheme ID Android
// knows (v2 0x7109871a, v3 0xf05368c0, v3.1 0x1b93ad61, verity padding
// 0x42726577, source stamp 0x6dff800d).
const stampPairID uint32 = 0x4e4d5041

const (
	sigBlockMagic = "APK Sig Block 42"
	verityPadID   = 0x42726577
	blockAlign    = 4096
)

var le = binary.LittleEndian

type sigPair struct {
	id  uint32
	val []byte
}

// apkLayout is where the parts of an APK are.
type apkLayout struct {
	eocdAt     int64 // offset of the EOCD record
	cdAt       int64 // central directory offset (= end of the signing block)
	blockAt    int64 // start of the signing block
	pairs      []sigPair
	hadPadding bool
}

func readLayout(src io.ReaderAt, size int64) (*apkLayout, error) {
	n := int64(22 + 65535)
	if n > size {
		n = size
	}
	tail := make([]byte, n)
	if _, err := src.ReadAt(tail, size-n); err != nil && err != io.EOF {
		return nil, err
	}
	i := bytes.LastIndex(tail, []byte{'P', 'K', 5, 6})
	if i < 0 || len(tail)-i < 22 {
		return nil, errors.New("apkstamp: no end of central directory")
	}
	l := &apkLayout{eocdAt: size - n + int64(i)}
	cd := le.Uint32(tail[i+16:])
	if cd == 0xffffffff {
		return nil, errors.New("apkstamp: zip64 is not supported")
	}
	l.cdAt = int64(cd)
	if l.cdAt < 32 || l.cdAt > l.eocdAt {
		return nil, errors.New("apkstamp: bad central directory offset")
	}
	foot := make([]byte, 24)
	if _, err := src.ReadAt(foot, l.cdAt-24); err != nil {
		return nil, errors.New("apkstamp: no signing block")
	}
	if string(foot[8:]) != sigBlockMagic {
		return nil, errors.New("apkstamp: APK is not signed with a signing block (v2 or later)")
	}
	bs := int64(le.Uint64(foot))
	l.blockAt = l.cdAt - bs - 8
	if bs < 24 || l.blockAt < 0 {
		return nil, errors.New("apkstamp: bad signing block size")
	}
	head := make([]byte, 8)
	if _, err := src.ReadAt(head, l.blockAt); err != nil || int64(le.Uint64(head)) != bs {
		return nil, errors.New("apkstamp: signing block sizes disagree")
	}
	body := make([]byte, bs-24)
	if _, err := src.ReadAt(body, l.blockAt+8); err != nil {
		return nil, err
	}
	for len(body) > 0 {
		if len(body) < 12 {
			return nil, errors.New("apkstamp: truncated pair")
		}
		pl := le.Uint64(body)
		if pl < 4 || pl > uint64(len(body)-8) {
			return nil, errors.New("apkstamp: bad pair length")
		}
		p := sigPair{id: le.Uint32(body[8:]), val: append([]byte(nil), body[12:8+pl]...)}
		if p.id == verityPadID {
			l.hadPadding = true
		}
		l.pairs = append(l.pairs, p)
		body = body[8+pl:]
	}
	return l, nil
}

func encodePair(p sigPair) []byte {
	b := make([]byte, 12, 12+len(p.val))
	le.PutUint64(b, uint64(4+len(p.val)))
	le.PutUint32(b[8:], p.id)
	return append(b, p.val...)
}

// StampAPK copies the APK in src to w with pair id=value in its signing
// block, replacing a pair with the same id. The signature stays valid. A
// verity padding pair is recomputed so the block stays a multiple of 4096.
func StampAPK(src io.ReaderAt, size int64, id uint32, value []byte, w io.Writer) error {
	l, err := readLayout(src, size)
	if err != nil {
		return err
	}
	var pairs []byte
	placed := false
	for _, p := range l.pairs {
		switch {
		case p.id == verityPadID:
		case p.id == id:
			pairs = append(pairs, encodePair(sigPair{id, value})...)
			placed = true
		default:
			pairs = append(pairs, encodePair(p)...)
		}
	}
	if !placed {
		pairs = append(pairs, encodePair(sigPair{id, value})...)
	}
	if l.hadPadding {
		total := len(pairs) + 32
		pad := (blockAlign - total%blockAlign) % blockAlign
		if pad > 0 && pad < 12 {
			pad += blockAlign
		}
		if pad > 0 {
			pairs = append(pairs, encodePair(sigPair{verityPadID, make([]byte, pad-12)})...)
		}
	}
	bs := uint64(len(pairs) + 24)
	block := make([]byte, 8, 8+len(pairs)+24)
	le.PutUint64(block, bs)
	block = append(block, pairs...)
	block = le.AppendUint64(block, bs)
	block = append(block, sigBlockMagic...)

	if _, err := io.Copy(w, io.NewSectionReader(src, 0, l.blockAt)); err != nil {
		return err
	}
	if _, err := w.Write(block); err != nil {
		return err
	}
	// central directory up to the EOCD, then the EOCD with the new offset
	if _, err := io.Copy(w, io.NewSectionReader(src, l.cdAt, l.eocdAt-l.cdAt)); err != nil {
		return err
	}
	eocd := make([]byte, size-l.eocdAt)
	if _, err := src.ReadAt(eocd, l.eocdAt); err != nil && err != io.EOF {
		return err
	}
	newCD := l.blockAt + int64(len(block))
	if newCD >= 0xffffffff {
		return errors.New("apkstamp: APK too large")
	}
	le.PutUint32(eocd[16:], uint32(newCD))
	_, err = w.Write(eocd)
	return err
}

// ReadStamp returns the value of pair id in the APK's signing block.
func ReadStamp(src io.ReaderAt, size int64, id uint32) ([]byte, bool, error) {
	l, err := readLayout(src, size)
	if err != nil {
		return nil, false, err
	}
	for _, p := range l.pairs {
		if p.id == id {
			return p.val, true, nil
		}
	}
	return nil, false, nil
}
