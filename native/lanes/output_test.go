package main

import (
	"bufio"
	"bytes"
	"net"
	"os"
	"path/filepath"
	"syscall"
	"testing"
	"time"
)

func TestPayloadAlignment(t *testing.T) {
	for _, c := range []struct {
		off, size int64
		ok        bool
	}{
		{0, 0, false}, {-4096, 4096, false}, {0, 4095, false}, {1, 4096, false},
		{4096, 4097, false}, {4096, 8192, true}, {0, blockBytes, true},
	} {
		if wholePages(c.off, c.size) != c.ok {
			t.Fatal(c)
		}
	}
	for _, e := range []error{nil, os.ErrClosed, syscall.Errno(5), syscall.Errno(112)} {
		if unsupportedDirect(e) {
			t.Fatal("unsafe retry", e)
		}
	}
	if !unsupportedDirect(&os.PathError{Err: syscall.Errno(87)}) {
		t.Fatal("missing aligned IO fallback")
	}
}

func TestPayloadRangesPreserveNeighbours(t *testing.T) {
	path := filepath.Join(t.TempDir(), "ranges")
	want := bytes.Repeat([]byte{0x13}, blockBytes+2*pageBytes)
	if err := os.WriteFile(path, want, 0600); err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct{ off, n int }{{pageBytes, blockBytes}, {13, 471}, {pageBytes * 2, 4096}} {
		f, err := openPayload(path, os.O_WRONLY, false, int64(c.off), int64(c.n))
		if err != nil {
			t.Fatal(err)
		}
		if !wholePages(int64(c.off), int64(c.n)) && f.direct {
			t.Fatal("unaligned direct handle")
		}
		b := payloadBuffer(c.n)
		for i := range b {
			b[i] = byte(i + 17)
		}
		copy(want[c.off:], b)
		n, err := f.put(b, int64(c.off))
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
	if f, err := openPayload(path+".alias", os.O_WRONLY|os.O_CREATE, true, 0, pageBytes); err == nil {
		f.Close()
		t.Fatal("opened aliased payload")
	}
	if got, err := os.ReadFile(path); err != nil || string(got) != "original" {
		t.Fatal("truncated alias", err)
	}
}

func TestOpenSlotsReleaseAndCancel(t *testing.T) {
	gate := make(chan struct{}, 1)
	gate <- struct{}{}
	stop := make(chan struct{})
	close(stop)
	path := filepath.Join(t.TempDir(), "out")
	item := bundleFile{Path: path, Size: 14}
	if _, err := openSmall(stop, item, gate); err != invalid {
		t.Fatal("ignored cancellation")
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("created file despite cancellation")
	}
	<-gate
	if _, err := openSmall(nil, bundleFile{Path: path + "/missing"}, gate); err == nil || len(gate) != 0 {
		t.Fatal("must release on failure")
	}
	f, err := openSmall(nil, item, gate)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if len(gate) != 0 {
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
