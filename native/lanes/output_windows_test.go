package main

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
)

func TestBufferedOutputAndUnalignedRewrite(t *testing.T) {
	path := filepath.Join(t.TempDir(), "data")
	for _, n := range []int{writeBytes, blockBytes, smallFileBytes} {
		b := make([]byte, n)
		f, err := openBundleOutput(path)
		if err != nil {
			t.Fatal(err)
		}
		for i := range b {
			b[i] = byte(i)
		}
		if written, e := f.WriteAt(b, 0); e != nil || written != len(b) {
			t.Fatal(written, e)
		}
		if directOutput || transferAttrs&0x80000000 != 0 {
			t.Fatal("expected buffered output without write-through")
		}
		// A partial overwrite must work without closing or replacing the handle.
		if written, e := f.WriteAt([]byte("ok"), 1); e != nil || written != 2 {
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
