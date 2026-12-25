package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

func bundlePair(t *testing.T) (spec, spec) {
	t.Helper()
	s, d := pair(t)
	dir := t.TempDir()
	s.Path, d.Path = "", ""
	s.Offset, d.Offset = 0, 0
	s.Length = 0
	for i, n := range []int{1, blockBytes - 3, blockBytes + 17, 37, 254, 7, 4, 13, 518, 2 << 20} {
		name := filepath.Join(dir, strconv.Itoa(i))
		if err := os.WriteFile(name, bytes.Repeat([]byte{byte(i + 1)}, n), 0600); err != nil {
			t.Fatal(err)
		}
		info, err := os.Stat(name)
		if err != nil {
			t.Fatal(err)
		}
		s.Length += info.Size()
		s.Files = append(s.Files, bundleFile{Path: name, Size: info.Size(), Modified: info.ModTime().UnixMilli()})
		d.Files = append(d.Files, bundleFile{Path: name + ".out", Size: info.Size()})
	}
	d.Length = s.Length
	return s, d
}

func TestBundleBoundaryAndLease(t *testing.T) {
	s, d := bundlePair(t)
	if !validBundle(s) || !validBundle(d) {
		t.Fatal("invalid fixtures")
	}
	path := s.Files[1].Path
	file, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	if documentLeases {
		s.Files[1].Path = ""
		s.Files[1].FD = int(file.Fd())
	}
	if err := os.WriteFile(d.Files[0].Path, []byte("interrupted"), 0600); err != nil {
		t.Fatal(err)
	}
	if a, b := runPair(t, s, d); a != nil || b != nil {
		t.Fatal(a, b)
	}
	if _, err := file.Stat(); err != nil {
		t.Fatal(err)
	}
	s.Files[1].Path = path
	for i, item := range s.Files {
		got, err := os.ReadFile(d.Files[i].Path)
		want, e := os.ReadFile(item.Path)
		if err != nil || e != nil || !bytes.Equal(got, want) {
			t.Fatalf("file %d", i)
		}
	}
}

func TestBundleRejected(t *testing.T) {
	s, d := bundlePair(t)
	wrong := s
	wrong.Ticket = strings.Repeat("B", 32)
	if _, err := runPair(t, wrong, d); err == nil {
		t.Fatal("wrong ticket")
	}
	if _, err := os.Stat(d.Files[0].Path); !os.IsNotExist(err) {
		t.Fatal("wrote unauthenticated data")
	}
	s.Files[1].Modified++
	if a, b := runPair(t, s, d); a == nil || b == nil {
		t.Fatal("accepted modified source")
	}
	s.Files[1].Modified--
	if err := os.Symlink(s.Files[0].Path, d.Files[0].Path); err != nil {
		if documentLeases {
			t.Fatal(err)
		}
		// Some Windows accounts cannot create symlinks. Still require rejection
		// of an alias to a source file through a hard link.
		if err := os.Link(s.Files[0].Path, d.Files[0].Path); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := runPair(t, s, d); err == nil {
		t.Fatal("followed destination symlink")
	}
	d.Files[0].Path = d.Files[1].Path
	if validBundle(d) {
		t.Fatal("duplicate path")
	}
	s.Plain = true
	if validBundle(s) {
		t.Fatal("plaintext bundle")
	}
	s.Plain = false
	s.Length--
	if validBundle(s) {
		t.Fatal("incorrect byte count")
	}
}
