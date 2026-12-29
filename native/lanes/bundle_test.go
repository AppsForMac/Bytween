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
		w := newSmallWindow(platform, nil)
		defer w.finish()
		switch platform {
		case "darwin", "windows":
			if w.results != 2*pendingFiles || cap(w.handles) != pendingFiles {
				t.Fatal("incorrect result or handle budget", platform)
			}
			if platform == "darwin" && (cap(w.writers) != pendingFiles || writersPerLane != 2 || cap(w.syncers) != pendingFiles || syncersPerLane != 2) || platform == "windows" && w.writers != nil {
				t.Fatal("incorrect writer budget", platform)
			}
		default:
			if w.results != pendingFiles || w.handles != nil || w.writers != nil {
				t.Fatal("unexpected disk gate", platform)
			}
		}
	}
}

// Hold both writers so later tasks must wait. No timing assumption about
// when a goroutine starts is needed.
func occupyWriters(t *testing.T, w smallWindow) chan struct{} {
	t.Helper()
	entered := make(chan struct{}, 2)
	release := make(chan struct{}, 2)
	for range 2 {
		w.writers <- func() { entered <- struct{}{}; <-release }
	}
	for range 2 {
		select {
		case <-entered:
		case <-time.After(3 * time.Second):
			t.Fatal("missing writer")
		}
	}
	return release
}

func TestSmallReadAheadAndCloseReuse(t *testing.T) {
	w := newSmallWindow("darwin", nil)
	defer w.finish()
	release := occupyWriters(t, w)
	defer close(release)
	for range pendingFiles {
		if !reserveSlot(nil, w.handles) {
			t.Fatal("missing handle")
		}
	}
	// Read ahead while both writers are occupied. A third write must wait.
	started := make(chan struct{})
	w.writers <- func() { close(started) }
	select {
	case <-started:
		t.Fatal("third concurrent writer")
	case <-time.After(20 * time.Millisecond):
	}
	release <- struct{}{}
	select {
	case <-started:
	case <-time.After(3 * time.Second):
		t.Fatal("worker did not accept next file")
	}
	if len(w.handles) != pendingFiles {
		t.Fatal("write returned handle before close")
	}
	w.closed()
	if !reserveSlot(nil, w.handles) || len(w.handles) != pendingFiles {
		t.Fatal("later close did not restore capacity")
	}
	for range pendingFiles {
		w.closed()
	}
}

func queuedResult(w smallWindow, timing *fileTiming, save func() error) <-chan error {
	done := make(chan error, 1)
	w.queueWrite(timing, func() { done <- save() })
	return done
}

func TestQueuedWriteFailureAndReuse(t *testing.T) {
	w := newSmallWindow("darwin", nil)
	defer w.finish()
	op := &operation{stop: make(chan struct{})}
	f, err := os.CreateTemp(t.TempDir(), "stage")
	if err != nil {
		t.Fatal(err)
	}
	if err = f.Close(); err != nil {
		t.Fatal(err)
	}
	if err = <-queuedResult(w, nil, func() error { return op.writeSmall(f, []byte{1}, nil) }); err == nil {
		t.Fatal("ignored closed file")
	}
	f, err = os.OpenFile(f.Name(), os.O_RDWR, 0600)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if err = <-queuedResult(w, nil, func() error { return op.writeSmall(f, []byte{2}, nil) }); err != nil {
		t.Fatal(err)
	}
	if got, e := os.ReadFile(f.Name()); e != nil || !bytes.Equal(got, []byte{2}) {
		t.Fatal(got, e)
	}
}

func TestWriterCancellationBeforeClaim(t *testing.T) {
	op := &operation{stop: make(chan struct{})}
	f, err := os.CreateTemp(t.TempDir(), "stage")
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	w := newSmallWindow("darwin", op.stop)
	defer w.finish()
	release := occupyWriters(t, w)
	defer close(release)
	data := []byte{5}
	done := queuedResult(w, nil, func() error { return op.writeSmall(f, data, nil) })
	close(op.stop)
	select {
	case err = <-done:
		if err != invalid {
			t.Fatal("accepted cancelled write", err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("blocked behind active writers")
	}
	data[0] = 8
	drained := make(chan struct{})
	w.writers <- func() { close(drained) }
	closeAfter := time.After(3 * time.Second)
	select {
	case <-drained:
	case <-closeAfter:
		t.Fatal("cancelled queue not drained")
	}
	if info, e := f.Stat(); e != nil || info.Size() != 0 {
		t.Fatal("stale write", e)
	}
}

func TestSmallWindowCleanup(t *testing.T) {
	for _, platform := range []string{"darwin", "windows"} {
		w := newSmallWindow(platform, nil)
		defer w.finish()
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
			done := make(chan error, 1)
			op.queueSmall(bundleFile{Path: name, Size: 1}, b, nil, w, func(err error) { done <- err })
			err := <-done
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
		w := newSmallWindow(platform, nil)
		defer w.finish()
		stop := make(chan struct{})
		for range cap(w.handles) {
			reserveSlot(stop, w.handles)
		}
		done := make(chan bool, 1)
		go func() { done <- reserveSlot(stop, w.handles) }()
		close(stop)
		if <-done || len(w.handles) != cap(w.handles) || reserveSlot(stop, w.handles) {
			t.Fatal("cancelled waiter changed capacity")
		}
	}
}

func TestWriterStartsWithoutCaller(t *testing.T) {
	w := newSmallWindow("darwin", nil)
	defer w.finish()
	pool := newOpenPool(1)
	defer close(pool.jobs)
	op := &operation{stop: make(chan struct{})}
	item := bundleFile{Path: filepath.Join(t.TempDir(), "stage"), Size: 1}
	var done <-chan error
	timing := &fileTiming{}
	f, err := openSmall(op.stop, item, pool, timing, func(file *os.File) {
		done = queuedResult(w, timing, func() error { return op.writeSmall(file, []byte{9}, timing) })
	})
	if err != nil {
		t.Fatal(err)
	}
	// Observe the write through the size of the write-only handle.
	// The caller has not collected the result or started sync yet.
	deadline := time.Now().Add(3 * time.Second)
	for {
		info, e := f.Stat()
		if e != nil || time.Now().After(deadline) {
			f.Close()
			t.Fatal("writer blocked on result collection", e)
		}
		if info.Size() == 1 {
			break
		}
		time.Sleep(time.Millisecond)
	}
	err = <-done
	if e := f.Close(); e != nil || err != nil || op.bytes.Load() != 0 || timing.sync != 0 {
		t.Fatal("unexpected result or progress", err, e)
	}
	if data, e := os.ReadFile(item.Path); e != nil || !bytes.Equal(data, []byte{9}) {
		t.Fatal(data, e)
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
		op := &operation{stop: make(chan struct{})}
		w := newSmallWindow("darwin", op.stop)
		defer w.finish()
		release := occupyWriters(t, w)
		defer close(release)
		reserveSlot(nil, w.handles)
		path := filepath.Join(t.TempDir(), "pending")
		b := smallBlocks.Get().(*smallFileBlock)
		b[0] = 17
		done := make(chan error, 1)
		op.queueSmall(bundleFile{Path: path, Size: 1}, b, nil, w, func(err error) { done <- err })
		deadline := time.Now().Add(3 * time.Second)
		for len(w.writers) == 0 && time.Now().Before(deadline) {
			time.Sleep(time.Millisecond)
		}
		if info, e := os.Stat(path); e != nil || info.Size() != 0 || len(w.writers) != 1 {
			close(op.stop)
			t.Fatal("expected checked file before writer release", e, <-done)
		}
		if cancel {
			close(op.stop)
		} else {
			release <- struct{}{}
		}
		select {
		case err := <-done:
			if (cancel && err != invalid) || (!cancel && err != nil) {
				t.Fatal("unexpected save result", err)
			}
		case <-time.After(3 * time.Second):
			t.Fatal("blocked behind writer")
		}
		// A later worker must see no stale task after cancellation.
		if cancel {
			release <- struct{}{}
		}
		drained := make(chan struct{})
		w.writers <- func() { close(drained) }
		<-drained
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

type stagedSave struct {
	calls            string
	failAt           byte
	syncing, release chan struct{}
}

func (s *stagedSave) WriteAt(b []byte, offset int64) (int, error) {
	s.calls += "w"
	if s.failAt == 'w' {
		return 0, io.ErrShortWrite
	}
	return len(b), nil
}
func (s *stagedSave) Sync() error {
	s.calls += "s"
	if s.syncing != nil {
		close(s.syncing)
		<-s.release
	}
	if s.failAt == 's' {
		return io.ErrUnexpectedEOF
	}
	return nil
}
func (s *stagedSave) Close() error {
	s.calls += "c"
	if s.failAt == 'c' {
		return io.ErrClosedPipe
	}
	return nil
}

func TestQueuedSaveThroughClose(t *testing.T) {
	for _, tc := range []struct {
		failAt byte
		calls  string
		want   error
	}{
		{'w', "wc", io.ErrShortWrite}, {'s', "wsc", io.ErrUnexpectedEOF}, {'c', "wsc", io.ErrClosedPipe}, {0, "wsc", nil},
	} {
		op := &operation{stop: make(chan struct{})}
		w := smallWindow{handles: make(chan struct{}, 1), writers: make(chan func(), 1), syncers: make(chan func(), 1)}
		reserveSlot(nil, w.handles)
		f := &stagedSave{failAt: tc.failAt}
		b := smallBlocks.Get().(*smallFileBlock)
		p := bundlePrefix{op: op, files: []bundleFile{{Size: 1}, {Size: 2}}}
		if err := p.complete(1, nil); err != nil {
			t.Fatal(err)
		}
		timing := &fileTiming{}
		result := make(chan error, 1)
		w.queueWrite(timing, func() { op.finishSmall(f, b, 1, timing, w, p.result(0, timing, result)) })
		if op.bytes.Load() != 0 {
			t.Fatal("published before close")
		}
		(<-w.writers)()
		if tc.failAt != 'w' {
			if f.calls != "w" || len(w.syncers) != 1 || len(result) != 0 || len(w.handles) != 1 || op.bytes.Load() != 0 {
				t.Fatal("premature completion")
			}
			(<-w.syncers)()
		}
		if len(w.syncers) != 0 {
			t.Fatal("extra sync")
		}
		if f.calls != tc.calls || len(w.handles) != 0 || len(result) != 1 {
			t.Fatal(f.calls, tc.calls)
		}
		if err := <-result; err != tc.want {
			t.Fatal(err, tc.want)
		}
		if (tc.want == nil && op.bytes.Load() != 3) || (tc.want != nil && op.bytes.Load() != 0) {
			t.Fatal("wrong durable prefix", op.bytes.Load())
		}
	}
}

func TestWriterCancellationDuringSync(t *testing.T) {
	op := &operation{stop: make(chan struct{})}
	w := newSmallWindow("darwin", op.stop)
	defer w.finish()
	reserveSlot(nil, w.handles)
	f := &stagedSave{syncing: make(chan struct{}), release: make(chan struct{}), failAt: 's'}
	b := smallBlocks.Get().(*smallFileBlock)
	done := make(chan error, 1)
	w.queueWrite(nil, func() { op.finishSmall(f, b, 1, nil, w, func(err error) { done <- err }) })
	select {
	case <-f.syncing:
	case <-time.After(3 * time.Second):
		close(f.release)
		t.Fatal("sync waited for caller")
	}
	close(op.stop)
	select {
	case <-done:
		close(f.release)
		t.Fatal("returned before sync finished")
	case <-time.After(10 * time.Millisecond):
	}
	if len(w.handles) != 1 || op.bytes.Load() != 0 {
		close(f.release)
		t.Fatal("handle or progress released during sync")
	}
	close(f.release)
	select {
	case err := <-done:
		if err != io.ErrUnexpectedEOF || f.calls != "wsc" || len(w.handles) != 0 {
			t.Fatal(err, f.calls)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("writer did not finish")
	}
}

// A later file may close first. Completion must not block on a sleeping
// submitter or advance the durable prefix past an unfinished earlier file.
func TestWriterPublishesWithoutSubmitter(t *testing.T) {
	op := &operation{stop: make(chan struct{})}
	w := smallWindow{handles: make(chan struct{}, 2), writers: make(chan func(), 2), dispatch: newFileWorkers(1)}
	defer close(w.dispatch)
	files := []bundleFile{{Path: filepath.Join(t.TempDir(), "a"), Size: 1}, {Path: filepath.Join(t.TempDir(), "b"), Size: 2}}
	prefix := bundlePrefix{op: op, files: files, timing: &prefixTiming{}}
	var timings [2]fileTiming
	var results [2]chan error
	for i, file := range files {
		reserveSlot(op.stop, w.handles)
		b := smallBlocks.Get().(*smallFileBlock)
		b[0], b[1] = 42, 43
		results[i] = make(chan error, 1)
		// Submission returns even when neither writer has started.
		op.queueSmall(file, b, &timings[i], w, prefix.result(i, &timings[i], results[i]))
	}
	drained := make(chan struct{})
	w.dispatch <- func() { close(drained) }
	<-drained
	if len(w.writers) != 2 || len(w.handles) != 2 || op.bytes.Load() != 0 {
		t.Fatal("unexpected early completion")
	}
	first, second := <-w.writers, <-w.writers
	second()
	if len(results[1]) != 1 || len(w.handles) != 1 || op.bytes.Load() != 0 {
		t.Fatal("advanced across a gap")
	}
	first()
	if len(results[0]) != 1 || len(w.handles) != 0 || op.bytes.Load() != 3 || prefix.timing.advances != 1 {
		t.Fatal("missing contiguous progress")
	}
	for i, file := range files {
		if err := <-results[i]; err != nil {
			t.Fatal(err)
		}
		prefix.timing.collected()
		if data, err := os.ReadFile(file.Path); err != nil || !bytes.Equal(data, []byte{42, 43}[:file.Size]) {
			t.Fatal(data, err)
		}
	}
}

func TestCancelledLaneDrainsAllQueuedFiles(t *testing.T) {
	op := &operation{stop: make(chan struct{})}
	w := newSmallWindow("darwin", op.stop)
	defer w.finish()
	release := occupyWriters(t, w)
	defer close(release)
	files := make([]bundleFile, pendingFiles)
	prefix := bundlePrefix{op: op, files: files}
	results := make([]chan error, pendingFiles)
	dir := t.TempDir()
	for i := range files {
		files[i] = bundleFile{Path: filepath.Join(dir, strconv.Itoa(i)), Size: 1}
		reserveSlot(op.stop, w.handles)
		b := smallBlocks.Get().(*smallFileBlock)
		b[0] = 9
		results[i] = make(chan error, 1)
		op.queueSmall(files[i], b, nil, w, prefix.result(i, nil, results[i]))
	}
	deadline := time.Now().Add(3 * time.Second)
	for len(w.writers) != pendingFiles && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	if len(w.writers) != pendingFiles {
		t.Fatal("missing queued files")
	}
	close(op.stop)
	for i, result := range results {
		select {
		case err := <-result:
			if err != invalid {
				t.Fatal("unexpected result", err)
			}
		case <-time.After(3 * time.Second):
			t.Fatal("cancelled file still queued")
		}
		if info, err := os.Stat(files[i].Path); err != nil || info.Size() != 0 {
			t.Fatal("cancelled payload was written", err)
		}
	}
	if op.bytes.Load() != 0 || len(w.handles)+len(w.writers) != 0 {
		t.Fatal("stale progress or handle")
	}
}

// Two blocked syncs must not prevent writes to the remaining six files.
// A later successful close must still wait for a gap in durable progress.
func TestWritersRunWhileSyncsBlocked(t *testing.T) {
	op := &operation{stop: make(chan struct{})}
	w := newSmallWindow("darwin", op.stop)
	defer w.finish()
	release := make(chan struct{})
	defer func() {
		if release != nil {
			close(release)
		}
	}()
	files := make([]bundleFile, pendingFiles)
	for i := range files {
		files[i].Size = 1
	}
	prefix := bundlePrefix{op: op, files: files}
	var saves [pendingFiles]stagedSave
	var results [pendingFiles]chan error
	for i := range saves {
		f := &saves[i]
		if i < syncersPerLane {
			f.syncing = make(chan struct{})
			f.release = release
		}
		if i == 2 {
			f.failAt = 's'
		}
		reserveSlot(nil, w.handles)
		b := smallBlocks.Get().(*smallFileBlock)
		b[0] = 42
		results[i] = make(chan error, 1)
		queued := make(chan struct{})
		w.queueWrite(nil, func() {
			op.finishSmall(f, b, 1, nil, w, prefix.result(i, nil, results[i]))
			close(queued)
		})
		select {
		case <-queued:
		case <-time.After(3 * time.Second):
			t.Fatal("writer held by sync", i)
		}
		if f.syncing != nil {
			select {
			case <-f.syncing:
			case <-time.After(3 * time.Second):
				t.Fatal("sync never started")
			}
		} else if f.calls != "w" {
			t.Fatal("unexpected save before a sync worker was available")
		}
	}
	if len(w.syncers) != pendingFiles-syncersPerLane || len(w.handles) != pendingFiles || op.bytes.Load() != 0 {
		t.Fatal("invalid queue or early progress")
	}
	close(release)
	release = nil
	for i, result := range results {
		select {
		case err := <-result:
			if (i == 2 && err != io.ErrUnexpectedEOF) || (i != 2 && err != nil) || saves[i].calls != "wsc" {
				t.Fatal(i, err, saves[i].calls)
			}
		case <-time.After(3 * time.Second):
			t.Fatal("blocked on result", i)
		}
	}
	if len(w.syncers)+len(w.handles) != 0 || op.bytes.Load() != 2 {
		t.Fatal("handle leak or progress beyond failed sync")
	}
}

// Once submitted, a handle cannot be abandoned even if the reader stops.
func TestQueuedSyncRetainsHandleOnStop(t *testing.T) {
	op := &operation{stop: make(chan struct{})}
	w := smallWindow{handles: make(chan struct{}, 1), syncers: make(chan func(), 1)}
	reserveSlot(nil, w.handles)
	f := &stagedSave{}
	result := make(chan error, 1)
	op.finishSmall(f, smallBlocks.Get().(*smallFileBlock), 1, nil, w, func(err error) { result <- err })
	close(op.stop)
	if len(w.syncers) != 1 || len(result) != 0 || len(w.handles) != 1 || f.calls != "w" {
		t.Fatal("abandoned queued file")
	}
	(<-w.syncers)()
	if len(result) != 1 || len(w.handles) != 0 {
		t.Fatal("missing close or result")
	}
	err := <-result
	if bundleDisk.flushes == nil {
		if f.calls != "wsc" || err != nil {
			t.Fatal(f.calls, err)
		}
	} else if f.calls != "wc" || err != invalid {
		t.Fatal(f.calls, err)
	}
}

func TestStreamWriteBoundaries(t *testing.T) {
	pool := newWritePool(1)
	files := []bundleFile{{Size: writeBytes}, {Size: 2 * writeBytes}, {Size: 13}}
	if streamPool(pool, files) != pool || streamPool(nil, files) != nil {
		t.Fatal("short tail or unavailable pool")
	}
	files[1].Size--
	if streamPool(pool, files) != nil {
		t.Fatal("combined across an interior file boundary")
	}
}

func TestStreamWriteRecovery(t *testing.T) {
	for _, tc := range []struct {
		name                string
		first, second, sent int
		exhausted           bool
	}{
		{"aligned", 2 * writeBytes, 2 * writeBytes, 2 * writeBytes, false},
		{"tail", 2 * writeBytes, 13, 13, false},
		{"interrupted", 2 * writeBytes, 2 * writeBytes, blockBytes, false},
		{"fallback", blockBytes, 2 * writeBytes, 0, false},
		{"busy", writeBytes, writeBytes, writeBytes, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv("BYTWEEN_BUNDLE_TIMING", "1")
			dir := t.TempDir()
			first := bundleFile{Path: filepath.Join(dir, "first"), Size: int64(tc.first)}
			second := bundleFile{Path: filepath.Join(dir, "second"), Size: int64(tc.second)}
			s := spec{Files: []bundleFile{first, second}, Length: first.Size + second.Size}
			pool := newWritePool(1)
			if tc.exhausted {
				<-pool
			}
			op := &operation{stop: make(chan struct{})}
			r, w := net.Pipe()
			defer r.Close()
			defer w.Close()
			data := append(bytes.Repeat([]byte{19}, tc.first), bytes.Repeat([]byte{53}, tc.sent)...)
			done := make(chan error, 1)
			go func() { _, err := w.Write(data); w.Close(); done <- err }()
			err := op.receiveBundleWithPool(s, r, pool)
			r.Close()
			if e := <-done; e != nil {
				t.Fatal(e)
			}
			if got, e := os.ReadFile(first.Path); e != nil || !bytes.Equal(got, data[:tc.first]) {
				t.Fatal("bad first file", e)
			}
			if tc.sent == tc.second {
				if err != nil || op.bytes.Load() != s.Length {
					t.Fatal("missing final prefix", err)
				}
				if got, e := os.ReadFile(second.Path); e != nil || !bytes.Equal(got, data[tc.first:]) {
					t.Fatal("bad second file", e)
				}
			} else {
				if err == nil || op.bytes.Load() != first.Size {
					t.Fatal("incorrect interrupted prefix", err)
				}
				if _, e := os.Stat(second.Path); !os.IsNotExist(e) {
					t.Fatal("opened an incomplete block", e)
				}
			}
			if !tc.exhausted {
				if len(pool) != 1 {
					t.Fatal("lost write pair")
				}
				pair := <-pool
				if (pair != nil) != (tc.first%writeBytes == 0) {
					t.Fatal("unexpected pool selection")
				}
				if pair != nil && *pair != (writePair{}) {
					t.Fatal("retained payload")
				}
			}
		})
	}
}

func TestBundleSnapshotIsReadOnly(t *testing.T) {
	const id int64 = -123
	if syncedBundleBytes(id) != 0 {
		t.Fatal("unknown worker")
	}
	worker := &operation{bundleReceiver: true}
	running.Store(id, worker)
	defer running.Delete(id)
	prefix := bundlePrefix{op: worker, files: []bundleFile{{Size: 7}, {Size: 13}, {Size: 11}}}
	if err := prefix.complete(1, nil); err != nil || syncedBundleBytes(id) != 0 {
		t.Fatal("snapshot crossed a gap", err)
	}
	if err := prefix.complete(0, nil); err != nil || syncedBundleBytes(id) != 20 {
		t.Fatal("missing closed prefix", err)
	}
	if err := prefix.complete(2, invalid); err != invalid || syncedBundleBytes(id) != 20 {
		t.Fatal("failed file exposed", err)
	}
	worker.status.Store(-3)
	if syncedBundleBytes(id) != 0 || worker.status.Load() != -3 {
		t.Fatal("consumed failed poll")
	}
	done := &operation{bundleReceiver: true}
	done.bytes.Store(31)
	done.status.Store(-1)
	running.Store(id, done)
	if syncedBundleBytes(id) != 31 || syncedBundleBytes(id) != 31 || done.status.Load() != -1 {
		t.Fatal("consumed terminal success")
	}
	other := &operation{}
	other.bytes.Store(42)
	running.Store(id, other)
	if syncedBundleBytes(id) != 0 {
		t.Fatal("ordinary buffered bytes exposed")
	}
}

// Tests of the open gate inspect the handle after the callback returns.
func openSmall(stop <-chan struct{}, item bundleFile, pool *openPool, timing *fileTiming, ready func(*os.File)) (*os.File, error) {
	done := make(chan struct{})
	var f *os.File
	var err error
	submitSmall(stop, item, pool, timing, timing.start(), func(file *os.File, e error) {
		f, err = file, e
		if e == nil {
			ready(file)
		}
		close(done)
	})
	<-done
	return f, err
}

func TestOrderedOpenDispatch(t *testing.T) {
	for _, cancel := range []bool{false, true} {
		op := &operation{stop: make(chan struct{})}
		pool := newOpenPool(1)
		defer close(pool.jobs)
		blocked := make(chan struct{})
		pool.submit(nil, func() { <-blocked })
		w := smallWindow{dispatch: newFileWorkers(1), opens: pool, handles: make(chan struct{}, pendingFiles)}
		defer close(w.dispatch)
		dir := t.TempDir()
		completed := make(chan int, pendingFiles)
		for i := range pendingFiles {
			reserveSlot(op.stop, w.handles)
			b := smallBlocks.Get().(*smallFileBlock)
			b[0] = byte(i + 1)
			item := bundleFile{Path: filepath.Join(dir, strconv.Itoa(i)), Size: 1}
			op.queueSmall(item, b, nil, w, func(err error) {
				if (cancel && err != invalid) || (!cancel && err != nil) {
					t.Errorf("file %d: %v", i, err)
				}
				completed <- i
			})
		}
		if cancel {
			close(op.stop)
			defer close(blocked)
		} else {
			close(blocked)
		}
		for i := range pendingFiles {
			select {
			case got := <-completed:
				if got != i {
					t.Fatalf("file %d overtook %d", got, i)
				}
			case <-time.After(3 * time.Second):
				t.Fatal("dispatch did not drain")
			}
			data, err := os.ReadFile(filepath.Join(dir, strconv.Itoa(i)))
			if (cancel && !os.IsNotExist(err)) || (!cancel && (err != nil || !bytes.Equal(data, []byte{byte(i + 1)}))) {
				t.Fatal(i, data, err)
			}
		}
		if len(w.handles) != 0 || op.bytes.Load() != 0 {
			t.Fatal("leaked handles or early progress")
		}
	}
}
