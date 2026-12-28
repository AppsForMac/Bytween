package main

import (
	"bufio"
	"bytes"
	"io"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

const pageBytes = 4096

func TestPayloadRangesPreserveNeighbours(t *testing.T) {
	path := filepath.Join(t.TempDir(), "ranges")
	want := bytes.Repeat([]byte{0x13}, blockBytes+2*pageBytes)
	if err := os.WriteFile(path, want, 0600); err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct{ off, n int }{{pageBytes, blockBytes}, {13, 471}, {pageBytes * 2, 4096}} {
		f, err := openTransfer(path, os.O_WRONLY)
		if err != nil {
			t.Fatal(err)
		}
		if directOutput {
			t.Fatal("expected a buffered handle")
		}
		b := make([]byte, c.n)
		for i := range b {
			b[i] = byte(i + 17)
		}
		copy(want[c.off:], b)
		n, err := f.WriteAt(b, int64(c.off))
		if err != nil || n != len(b) {
			t.Fatal(n, err)
		}
		if err = f.Sync(); err != nil {
			t.Fatal(err)
		}
		if err = f.Close(); err != nil {
			t.Fatal(err)
		}
		if got, e := os.ReadFile(path); e != nil || !bytes.Equal(got, want) {
			t.Fatal("wrong payload or adjacent bytes changed", e)
		}
	}
}

func TestPayloadRejectsHardlink(t *testing.T) {
	path := filepath.Join(t.TempDir(), "original")
	if err := os.WriteFile(path, []byte("original"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Link(path, path+".alias"); err != nil {
		t.Skip(err)
	}
	if f, err := openBundleOutput(path + ".alias"); err == nil {
		f.Close()
		t.Fatal("opened aliased payload")
	}
	if got, err := os.ReadFile(path); err != nil || string(got) != "original" {
		t.Fatal("truncated alias", err)
	}
}

func TestOpenSlotsReleaseAndCancel(t *testing.T) {
	gate := newOpenPool(1)
	defer close(gate.jobs)
	stop := make(chan struct{})
	close(stop)
	path := filepath.Join(t.TempDir(), "out")
	item := bundleFile{Path: path, Size: 14}
	if _, err := openSmall(stop, item, gate, nil, func(*os.File) {}); err != invalid {
		t.Fatal("ignored cancellation")
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("created file despite cancellation")
	}
	if _, err := openSmall(nil, bundleFile{Path: path + "/missing"}, gate, nil, func(*os.File) {}); err == nil {
		t.Fatal("must release on failure")
	}
	f, err := openSmall(nil, item, gate, nil, func(*os.File) {})
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if !gate.submit(nil, func() {}) {
		t.Fatal("slot held during write")
	}
}

func TestRecordReaderDoesNotWaitForFullBuffer(t *testing.T) {
	a, b := net.Pipe()
	defer a.Close()
	defer b.Close()
	a.SetDeadline(time.Now().Add(2 * time.Second))
	c := recordReader{a, bufio.NewReaderSize(a, 64<<10)}
	done := make(chan error, 1)
	go func() { _, err := b.Write([]byte("offer")); done <- err }()
	data := make([]byte, 1024)
	if n, err := c.Read(data); err != nil || string(data[:n]) != "offer" {
		t.Fatal(n, err)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	b.Close()
	if n, err := c.Read(data); n != 0 || err == nil {
		t.Fatal("missed closed peer")
	}
}

func TestCoalescedRangeAndFallback(t *testing.T) {
	for _, tc := range []struct {
		size, stride int
		busy         bool
	}{
		{2*writeBytes + 37, writeBytes, false},
		{2 * writeBytes, writeBytes, false},
		{2*writeBytes - 1, blockBytes, false},
		{2*writeBytes + 37, blockBytes, true},
	} {
		pool := newWritePool(1)
		if tc.busy {
			<-pool // A different lane already owns the only pair.
		}
		data := make([]byte, tc.size)
		for i := range data {
			data[i] = byte(i/blockBytes + 1)
		}
		src := bytes.NewReader(data)
		var got bytes.Buffer
		op := &operation{}
		calls := 0
		err := op.receiveFileRange(pool, int64(len(data)), func(b []byte) error {
			if len(b) > blockBytes {
				return invalid
			}
			_, err := io.ReadFull(src, b)
			return err
		}, func(b []byte) error {
			if len(b) != min(tc.stride, tc.size-got.Len()) {
				return invalid
			}
			calls++
			_, err := got.Write(b)
			return err
		}, nil)
		if err != nil || calls != (tc.size+tc.stride-1)/tc.stride || op.bytes.Load() != int64(tc.size) || !bytes.Equal(data, got.Bytes()) {
			t.Fatal(tc, calls, err, op.bytes.Load())
		}
		if !tc.busy && tc.stride == writeBytes {
			checkReleased(t, pool)
		} else if !tc.busy && <-pool != nil {
			t.Fatal("small range allocated a large buffer")
		}
	}
}

func TestCoalescedEncryptedResume(t *testing.T) {
	// Exercise the Windows pipeline on every host using real TLS and file
	// handles. This test owns the pool until both workers have returned.
	saved := windowsWrites
	windowsWrites = newWritePool(1)
	defer func() { windowsWrites = saved }()
	s, d := pair(t)
	s.Length = 2*writeBytes + 47
	d.Length = s.Length
	data := make([]byte, s.Offset+s.Length+19)
	for i := range data {
		data[i] = byte(i%251 + 1)
	}
	want := bytes.Repeat([]byte{0x5a}, len(data))
	if err := os.WriteFile(s.Path, data, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(d.Path, want, 0600); err != nil {
		t.Fatal(err)
	}
	if a, b := runPair(t, s, d); a != nil || b != nil {
		t.Fatal(a, b)
	}
	checkReleased(t, windowsWrites)
	copy(want[s.Offset:s.Offset+s.Length], data[s.Offset:])
	got, err := os.ReadFile(d.Path)
	if err != nil || !bytes.Equal(want, got) {
		t.Fatal("range or neighbouring bytes damaged", err)
	}
}

func checkReleased(t *testing.T, pool writePool) {
	t.Helper()
	if len(pool) != 1 {
		t.Fatal("lost buffer pair")
	}
	p := <-pool
	if p == nil || *p != (writePair{}) {
		t.Fatal("plaintext retained")
	}
	pool <- p
}

func TestCoalescedFailureAndCancellation(t *testing.T) {
	pool := newWritePool(1)
	for _, reason := range []string{"short", "disk", "stop"} {
		op := &operation{stop: make(chan struct{})}
		reads := 0
		err := op.receiveFileRange(pool, 3*writeBytes, func(b []byte) error {
			reads++
			b[0] = 1
			if reads == 2 && reason == "stop" {
				close(op.stop)
			}
			if reads == 6 && reason == "short" {
				return io.ErrUnexpectedEOF
			}
			return nil
		}, func([]byte) error {
			if reason == "disk" {
				return io.ErrShortWrite
			}
			return nil
		}, nil)
		want, progress := invalid, int64(0)
		if reason == "short" {
			want, progress = io.ErrUnexpectedEOF, writeBytes
		}
		if reason == "disk" {
			want = io.ErrShortWrite
		}
		if err != want || op.bytes.Load() != progress {
			t.Fatal(reason, err, op.bytes.Load())
		}
		checkReleased(t, pool)
	}
}

func TestSizeFreshOutput(t *testing.T) {
	path := filepath.Join(t.TempDir(), "staged")
	for _, size := range []int64{-1, 0, 512<<20 + 1} {
		if sizeNewOutput(path, size) == nil {
			t.Fatal("bad size accepted", size)
		}
	}
	if err := sizeNewOutput(path, 64<<20); err != nil {
		t.Fatal(err)
	}
	st, err := os.Stat(path)
	if err != nil || st.Size() != 64<<20 {
		t.Fatal("wrong initial length", st, err)
	}
	f, err := openTransfer(path, os.O_WRONLY)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.WriteAt([]byte("late"), (64<<20)-4); err != nil {
		t.Fatal(err)
	}
	if _, err := f.WriteAt([]byte("head"), 0); err != nil {
		t.Fatal(err)
	}
	if err := f.Sync(); err != nil {
		t.Fatal(err)
	}
	if err := f.Close(); err != nil {
		t.Fatal(err)
	}
	if sizeNewOutput(path, 1) == nil {
		t.Fatal("resized existing output")
	}
	r, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	for offset, want := range map[int64]string{0: "head", (64 << 20) - 4: "late"} {
		buf := make([]byte, 4)
		if _, err := r.ReadAt(buf, offset); err != nil || string(buf) != want {
			t.Fatal("data changed", offset, err)
		}
	}
}
func TestSizeFreshRefusesAliases(t *testing.T) {
	root := t.TempDir()
	path := filepath.Join(root, "source")
	if err := os.WriteFile(path, []byte("safe"), 0600); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(root, "alias")
	if err := os.Link(path, link); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{root, link, filepath.Join(root, "absent", "data")} {
		if sizeNewOutput(name, 4096) == nil {
			t.Fatal("accepted unsafe destination", name)
		}
	}
	if b, err := os.ReadFile(path); err != nil || string(b) != "safe" {
		t.Fatal("changed original")
	}
}

func TestPrepareRangeLayout(t *testing.T) {
	for _, hint := range []func(*os.File, int64) bool{prepareLayout, func(*os.File, int64) bool { return false }, func(*os.File, int64) bool { return true }} {
		path := filepath.Join(t.TempDir(), "new")
		const size = 8<<20 + 7
		mode, err := prepareOutput(path, size, hint)
		if err != nil || mode < 1 || mode > 2 {
			t.Fatal(mode, err)
		}
		f, err := openTransfer(path, os.O_WRONLY)
		if err != nil {
			t.Fatal(err)
		}
		if _, err = f.WriteAt([]byte("end"), size-3); err != nil {
			t.Fatal(err)
		}
		if _, err = f.WriteAt([]byte("begin"), 0); err != nil {
			t.Fatal(err)
		}
		if err = f.Sync(); err != nil {
			t.Fatal(err)
		}
		if err = f.Close(); err != nil {
			t.Fatal(err)
		}
		if _, err = prepareOutput(path, 1024, func(*os.File, int64) bool { t.Fatal("hint touched resumed file"); return true }); err == nil {
			t.Fatal("replaced existing file")
		}
		b, err := os.ReadFile(path)
		if err != nil || len(b) != size || string(b[:5]) != "begin" || string(b[size-3:]) != "end" {
			t.Fatal("wrong range data", err)
		}
		for _, v := range b[5 : size-3] {
			if v != 0 {
				t.Fatal("unwritten bytes are not zero")
			}
		}
	}
}

func TestRangeLayoutFallbackAndBounds(t *testing.T) {
	path := filepath.Join(t.TempDir(), "new")
	calls := 0
	hint := func(f *os.File, size int64) bool {
		calls++
		info, err := f.Stat()
		if err != nil || info.Size() != 0 || size != 4096 {
			t.Fatal("hint on wrong file")
		}
		return false
	}
	for _, size := range []int64{-1, 0, 512<<20 + 1} {
		if mode, err := prepareOutput(path, size, hint); err == nil || mode != 0 || calls != 0 {
			t.Fatal("unbounded allocation")
		}
	}
	if mode, err := prepareOutput(path, 4096, hint); err != nil || mode != 1 || calls != 1 {
		t.Fatal(mode, err)
	}
	if info, err := os.Stat(path); err != nil || info.Size() != 4096 {
		t.Fatal("fallback size")
	}
}

func TestSingleWriteOutputAndAlias(t *testing.T) {
	path := filepath.Join(t.TempDir(), "single")
	for _, size := range []int{smallFileBytes, 13, 1} {
		timing := &fileTiming{}
		f, err := openSmallOutput(path, timing)
		if err != nil {
			t.Fatal(err)
		}
		want := bytes.Repeat([]byte{byte(size + 1)}, size)
		n, written := f.WriteAt(want, 0)
		synced := f.Sync()
		closed := f.Close()
		if n != size || written != nil || synced != nil || closed != nil {
			t.Fatal(n, written, synced, closed)
		}
		if timing.through < 0 || timing.through > 1 || (documentLeases && timing.through != 0) || directOutput {
			t.Fatal("incorrect single-write policy", timing.through)
		}
		if got, err := os.ReadFile(path); err != nil || !bytes.Equal(got, want) {
			t.Fatal("wrong single-write content or stale suffix", err)
		}
	}
	if err := os.Link(path, path+".alias"); err != nil {
		t.Skip(err)
	}
	if f, err := openSmallOutput(path+".alias", nil); err == nil {
		f.Close()
		t.Fatal("accepted hard link")
	}
	if got, err := os.ReadFile(path); err != nil || !bytes.Equal(got, []byte{2}) {
		t.Fatal("modified original through alias", err)
	}
}
