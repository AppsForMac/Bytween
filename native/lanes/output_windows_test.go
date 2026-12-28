package main

import (
	"bytes"
	"os"
	"path/filepath"
	"syscall"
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
		if directOutput {
			t.Fatal("unbuffered output")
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

func TestSingleWriteFlagFallback(t *testing.T) {
	for _, tc := range []struct {
		single        bool
		first, second error
		attempts      int
	}{
		{false, nil, nil, 1},
		{true, nil, nil, 1},
		{true, syscall.ERROR_ACCESS_DENIED, nil, 1},
		{true, syscall.Errno(1), nil, 2},
		{true, syscall.Errno(50), nil, 2},
		{true, syscall.Errno(87), syscall.ERROR_ACCESS_DENIED, 2},
	} {
		calls := 0
		h, through, err := createTransfer(tc.single, func(attrs uint32) (syscall.Handle, error) {
			calls++
			want := uint32(transferAttrs)
			if tc.single && calls == 1 {
				want |= writeThrough
			}
			if attrs != want {
				t.Fatal(tc, calls, attrs)
			}
			if calls == 1 {
				return 1, tc.first
			}
			return 2, tc.second
		})
		wantErr := tc.first
		if tc.attempts == 2 {
			wantErr = tc.second
		}
		if calls != tc.attempts || int(h) != tc.attempts || err != wantErr || through != (tc.single && tc.first == nil) {
			t.Fatal(tc, calls, h, through, err)
		}
	}
}
