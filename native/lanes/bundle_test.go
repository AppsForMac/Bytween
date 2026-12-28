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
	"time"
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
	if smallFileBytes != 64<<10 || pendingFiles*smallFileBytes > 2*blockBytes {
		t.Fatal("incorrect payload budget")
	}
	for _, platform := range []string{"darwin", "windows", "linux", "android"} {
		w := newSmallWindow(platform)
		switch platform {
		case "darwin", "windows":
			if w.results != 2*pendingFiles || cap(w.handles) != pendingFiles {
				t.Fatal("incorrect result or handle budget", platform)
			}
			if platform == "darwin" && cap(w.writers) != 2 || platform == "windows" && w.writers != nil {
				t.Fatal("incorrect writer budget", platform)
			}
		default:
			if w.results != pendingFiles || w.handles != nil || w.writers != nil {
				t.Fatal("unexpected disk gate", platform)
			}
		}
	}
}

func TestSmallReadAheadAndCloseReuse(t *testing.T) {
	w := newSmallWindow("darwin")
	// Busy writers must not block another read or consume its handle.
	for range 2 {
		if !reserveSlot(nil, w.handles) || !reserveSlot(nil, w.writers) {
			t.Fatal("missing write slot")
		}
	}
	if !reserveSlot(nil, w.handles) || len(w.writers) != cap(w.writers) {
		t.Fatal("no read ahead")
	}
	w.written()
	if !reserveSlot(nil, w.writers) || len(w.handles) != 3 {
		t.Fatal("write returned handle before close")
	}
	w.written()
	w.written()
	for range pendingFiles - 3 {
		reserveSlot(nil, w.handles)
	}
	// Keep the first sync pending and finish one later file.
	w.closed()
	if !reserveSlot(nil, w.handles) || len(w.handles) != pendingFiles || len(w.writers) != 0 {
		t.Fatal("later close did not restore capacity")
	}
	for range pendingFiles {
		w.closed()
	}
}

func TestSmallWindowCleanup(t *testing.T) {
	for _, platform := range []string{"darwin", "windows"} {
		w := newSmallWindow(platform)
		op := &operation{stop: make(chan struct{})}
		path := filepath.Join(t.TempDir(), "stage")
		if err := os.WriteFile(path, []byte("stale tail"), 0600); err != nil {
			t.Fatal(err)
		}
		for i, name := range []string{filepath.Dir(path), path, path} {
			if !reserveSlot(op.stop, w.handles) {
				t.Fatal("no slot")
			}
			if i == 2 {
				close(op.stop)
			}
			b := smallBlocks.Get().(*smallFileBlock)
			b[0] = 42
			err := op.saveSmall(bundleFile{Path: name, Size: 1}, b, nil, w)
			if (err == nil) != (i == 1) || len(w.writers)+len(w.handles) != 0 || op.bytes.Load() != 0 {
				t.Fatalf("%s case %d: %v", platform, i, err)
			}
		}
		if got, err := os.ReadFile(path); err != nil || !bytes.Equal(got, []byte{42}) {
			t.Fatal("stale data", got, err)
		}
	}
}

func TestSmallWindowCancellation(t *testing.T) {
	for _, platform := range []string{"darwin", "windows"} {
		w := newSmallWindow(platform)
		for _, slots := range []chan struct{}{w.handles, w.writers} {
			stop := make(chan struct{})
			for range cap(slots) {
				reserveSlot(stop, slots)
			}
			if slots != nil {
				done := make(chan bool, 1)
				go func() { done <- reserveSlot(stop, slots) }()
				close(stop)
				if <-done || len(slots) != cap(slots) {
					t.Fatal("cancelled waiter changed capacity")
				}
			} else {
				close(stop)
			}
			if reserveSlot(stop, slots) {
				t.Fatal("ignored cancellation")
			}
		}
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

func TestSmallOpenPrecedesWriter(t *testing.T) {
	for _, cancel := range []bool{false, true} {
		w := newSmallWindow("darwin")
		op := &operation{stop: make(chan struct{})}
		for range cap(w.writers) {
			reserveSlot(nil, w.writers)
		}
		reserveSlot(nil, w.handles)
		path := filepath.Join(t.TempDir(), "pending")
		b := smallBlocks.Get().(*smallFileBlock)
		b[0] = 17
		done := make(chan error, 1)
		go func() { done <- op.saveSmall(bundleFile{Path: path, Size: 1}, b, nil, w) }()
		deadline := time.Now().Add(3 * time.Second)
		for {
			info, err := os.Stat(path)
			if err == nil && info.Size() == 0 {
				break
			}
			if !os.IsNotExist(err) || time.Now().After(deadline) {
				close(op.stop)
				t.Fatal("expected an empty staged file before writer release", err, <-done)
			}
			time.Sleep(time.Millisecond)
		}
		if cancel {
			close(op.stop)
		} else {
			w.written()
		}
		err := <-done
		if cancel {
			if err != invalid {
				t.Fatal("unexpected cancellation", err)
			}
			w.written()
		} else if err != nil {
			t.Fatal(err)
		}
		w.written()
		data, err := os.ReadFile(path)
		if err != nil || (cancel && len(data) != 0) || (!cancel && !bytes.Equal(data, []byte{17})) || len(w.handles)+len(w.writers) != 0 {
			t.Fatal("wrong payload or slot leak", cancel, data, err)
		}
	}
}

// The sender can stall between files. Durable progress must not wait for
// the next read to complete, for either a small or streaming bundle.
func TestBundleProgressDuringBlockedRead(t *testing.T) {
	for _, size := range []int{smallFileBytes, blockBytes} {
		t.Run(strconv.Itoa(size), func(t *testing.T) {
			dir := t.TempDir()
			first := bundleFile{Path: filepath.Join(dir, "first"), Size: int64(size)}
			second := bundleFile{Path: filepath.Join(dir, "second"), Size: int64(size)}
			s := spec{Files: []bundleFile{first, second}, Length: 2 * int64(size)}
			op := &operation{stop: make(chan struct{})}
			r, w := net.Pipe()
			defer r.Close()
			result := make(chan error, 1)
			go func() { result <- op.receiveBundle(s, r) }()
			defer func() {
				w.Close()
				if err := <-result; err == nil {
					t.Error("accepted missing second file")
				}
			}()
			data := bytes.Repeat([]byte{43}, size)
			if _, err := w.Write(data); err != nil {
				t.Fatal(err)
			}
			deadline := time.Now().Add(2 * time.Second)
			for op.bytes.Load() == 0 && time.Now().Before(deadline) {
				time.Sleep(time.Millisecond)
			}
			if n := op.bytes.Load(); n != first.Size {
				t.Fatalf("expected only the closed prefix, got %d", n)
			}
			if got, err := os.ReadFile(first.Path); err != nil || !bytes.Equal(got, data) {
				t.Fatal("invalid durable file", err)
			}
			if _, err := os.Stat(second.Path); !os.IsNotExist(err) {
				t.Fatal("created incomplete file", err)
			}
		})
	}
}

func TestBundlePrefixRejectsGaps(t *testing.T) {
	op := &operation{}
	files := make([]bundleFile, 32)
	for i := range files {
		files[i].Size = int64(i + 1)
	}
	p := bundlePrefix{op: op, files: files, timing: &prefixTiming{}}
	for i := 31; i >= 2; i-- {
		p.complete(i, nil)
	}
	if op.bytes.Load() != 0 {
		t.Fatal("crossed unfinished first file")
	}
	p.complete(0, nil)
	if p.complete(1, io.ErrShortWrite) != io.ErrShortWrite || op.bytes.Load() != 1 {
		t.Fatal("advanced over a failed close")
	}
	if p.timing.advances != 1 {
		t.Fatal("published a noncontiguous result")
	}
}

func TestBundlePrefixReleasesAllClosedFiles(t *testing.T) {
	op := &operation{}
	files := make([]bundleFile, 32)
	for i := range files {
		files[i].Size = int64(i + 1)
	}
	p := bundlePrefix{op: op, files: files, timing: &prefixTiming{}}
	for i := 31; i >= 0; i-- {
		p.complete(i, nil)
	}
	for range files {
		p.timing.collected()
	}
	if op.bytes.Load() != 528 || p.timing.advances != 1 || p.timing.count != 32 || p.timing.longest > p.timing.total {
		t.Fatal("incorrect prefix or timer", p.timing)
	}
}
