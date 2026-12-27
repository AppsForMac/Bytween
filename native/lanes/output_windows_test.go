package main

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
	"unsafe"
)

func TestDirectOutputAndFallback(t *testing.T) {
	path := filepath.Join(t.TempDir(), "data")
	for _, n := range []int{blockBytes, smallFileBytes} {
		b := payloadBuffer(n)
		if uintptr(unsafe.Pointer(&b[0]))%pageBytes != 0 {
			t.Fatal("misaligned buffer")
		}
		f, err := openPayload(path, os.O_WRONLY|os.O_CREATE, true, 0, int64(n))
		if err != nil {
			t.Fatal(err)
		}
		for i := range b {
			b[i] = byte(i)
		}
		if written, e := f.put(b, 0); e != nil || written != len(b) {
			t.Fatal(written, e)
		}
		t.Log("direct write", f.direct)
		// Exercise a rejected unaligned write on an otherwise aligned handle.
		if written, e := f.put([]byte("ok"), 1); e != nil || written != 2 {
			t.Fatal(written, e)
		}
		if e := f.Sync(); e != nil {
			t.Fatal(e)
		}
		if e := f.Close(); e != nil {
			t.Fatal(e)
		}
		copy(b[1:], "ok")
		if got, e := os.ReadFile(path); e != nil || !bytes.Equal(got, b) {
			t.Fatal("unexpected content", e)
		}
	}
}
