package main

import (
	"bytes"
	"io"
	"testing"
	"time"
)

func TestReceiveOverlapsDiskAndStopsBlockedReader(t *testing.T) {
	op := &operation{stop: make(chan struct{})}
	reading, interrupt, stopped := make(chan struct{}), make(chan struct{}), make(chan struct{})
	reads := 0
	err := op.receiveRange(2*blockBytes, func([]byte) error {
		reads++
		if reads == 1 {
			return nil
		}
		close(reading)
		<-interrupt
		close(stopped)
		return io.ErrClosedPipe
	}, func([]byte) error {
		select {
		case <-reading:
		case <-time.After(2 * time.Second):
			t.Error("next read did not overlap write")
		}
		return io.ErrShortWrite
	}, func() { close(interrupt) })
	if err != io.ErrShortWrite || op.bytes.Load() != 0 {
		t.Fatal("failed write counted", err)
	}
	select {
	case <-stopped:
	default:
		t.Fatal("reader outlived failed write")
	}
}

func TestReceiveChecksShortTailAndProgress(t *testing.T) {
	for _, short := range []bool{true, false} {
		data := make([]byte, 5*blockBytes+37)
		for i := range data {
			data[i] = byte(i/blockBytes + 1)
		}
		want := data
		if short {
			data = data[:len(data)-1]
			want = want[:5*blockBytes]
		}
		src := bytes.NewReader(data)
		op := &operation{stop: make(chan struct{})}
		var dst bytes.Buffer
		err := op.receiveRange(5*blockBytes+37, func(buf []byte) error { _, e := io.ReadFull(src, buf); return e }, func(buf []byte) error {
			time.Sleep(time.Millisecond)
			_, e := dst.Write(buf)
			return e
		}, func() { t.Error("unexpected write failure") })
		if (short && err != io.ErrUnexpectedEOF) || (!short && err != nil) || !bytes.Equal(dst.Bytes(), want) || op.bytes.Load() != int64(len(want)) {
			t.Fatal("partial block or progress mismatch", err)
		}
	}
}
