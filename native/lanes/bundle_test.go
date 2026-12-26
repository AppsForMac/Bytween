package main

import (
	"bytes"
	"io"
	"net"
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

func smallPair(t *testing.T) (spec, spec) {
	t.Helper()
	s, d := pair(t)
	dir := t.TempDir()
	s.Path, d.Path = "", ""
	s.Offset, d.Offset = 0, 0
	s.Length = 0
	for i := range 32 {
		n := 1 + (i*7213)%smallFileBytes
		if i%4 == 0 {
			n = smallFileBytes
		}
		name := filepath.Join(dir, strconv.Itoa(i))
		if err := os.WriteFile(name, bytes.Repeat([]byte{byte(i + 1)}, n), 0600); err != nil {
			t.Fatal(err)
		}
		info, err := os.Stat(name)
		if err != nil {
			t.Fatal(err)
		}
		s.Files = append(s.Files, bundleFile{Path: name, Size: int64(n), Modified: info.ModTime().UnixMilli()})
		d.Files = append(d.Files, bundleFile{Path: name + ".out", Size: int64(n)})
		s.Length += int64(n)
	}
	d.Length = s.Length
	if !validBundle(s) || !validBundle(d) || !fitsSmallWindow(d.Files) {
		t.Fatal("small fixture")
	}
	return s, d
}

func TestSmallWriteLimit(t *testing.T) {
	for platform, want := range map[string]int{"darwin": 2, "windows": 8, "linux": 8, "android": 8} {
		n := smallWriteLimit(platform)
		if n != want || n*smallFileBytes > 2*blockBytes {
			t.Fatalf("%s: %d files, want %d within two blocks", platform, n, want)
		}
	}
	if smallFileBytes != 64<<10 {
		t.Fatal("changed small-file eligibility")
	}
}

func TestSmallBundleWindow(t *testing.T) {
	s, d := smallPair(t)
	if fitsSmallWindow([]bundleFile{{Size: 1}, {Size: smallFileBytes + 1}}) {
		t.Fatal("oversize file")
	}
	if err := os.WriteFile(d.Files[1].Path, make([]byte, smallFileBytes+1), 0600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("BYTWEEN_BUNDLE_TIMING", "1")
	if a, b := runPair(t, s, d); a != nil || b != nil {
		t.Fatal(a, b)
	}
	for i, item := range d.Files {
		got, err := os.ReadFile(item.Path)
		if err != nil || !bytes.Equal(got, bytes.Repeat([]byte{byte(i + 1)}, int(item.Size))) {
			t.Fatalf("file %d: %v", i, err)
		}
	}
}

func TestSmallBundleFailedPrefix(t *testing.T) {
	s, d := smallPair(t)
	// An alias midway through the window must never be truncated or counted.
	if err := os.Link(s.Files[0].Path, d.Files[3].Path); err != nil {
		t.Fatal(err)
	}
	op := &operation{stop: make(chan struct{})}
	r, w := net.Pipe()
	done := make(chan struct{})
	go func() {
		defer close(done)
		defer w.Close()
		_, _ = io.Copy(w, bytes.NewReader(make([]byte, s.Length)))
	}()
	err := op.receiveBundle(d, r)
	r.Close()
	<-done
	if err == nil || op.bytes.Load() != d.Files[0].Size+d.Files[1].Size+d.Files[2].Size {
		t.Fatalf("failure crossed gap: %d %v", op.bytes.Load(), err)
	}
	got, err := os.ReadFile(s.Files[0].Path)
	if err != nil || !bytes.Equal(got, bytes.Repeat([]byte{1}, smallFileBytes)) {
		t.Fatal("modified alias")
	}
	if err := os.Remove(d.Files[3].Path); err != nil {
		t.Fatal(err)
	}
	// A retry may encounter files written beyond the durable prefix.
	s.Length -= op.bytes.Load()
	d.Length = s.Length
	s.Files, d.Files = s.Files[3:], d.Files[3:]
	if a, b := runPair(t, s, d); a != nil || b != nil {
		t.Fatal(a, b)
	}
	for i, item := range d.Files {
		got, err := os.ReadFile(item.Path)
		if err != nil || !bytes.Equal(got, bytes.Repeat([]byte{byte(i + 4)}, int(item.Size))) {
			t.Fatalf("bad retry file %d: %v", i, err)
		}
	}
}

func TestSmallBundleTruncationAndStop(t *testing.T) {
	_, d := smallPair(t)
	for _, cancel := range []bool{false, true} {
		op := &operation{stop: make(chan struct{})}
		r, w := net.Pipe()
		if cancel {
			close(op.stop)
		}
		go func() {
			defer w.Close()
			_, _ = w.Write(make([]byte, smallFileBytes-1))
		}()
		err := op.receiveBundle(d, r)
		r.Close()
		if err == nil || op.bytes.Load() != 0 {
			t.Fatal("accepted incomplete file")
		}
		if _, e := os.Stat(d.Files[0].Path); !os.IsNotExist(e) {
			t.Fatal("opened incomplete input")
		}
	}
}
