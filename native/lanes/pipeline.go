package main

import (
	"io"
	"os"
	"sync"
)

// A lane owns both buffers until the reader has exited. Never put plaintext
// back into the pool or allow a reader to outlive its file descriptor.
const blockBytes = 256 << 10

type payloadBlock [blockBytes]byte

var blocks = sync.Pool{New: func() any { return new(payloadBlock) }}

func releaseBlock(b *payloadBlock) {
	clear(b[:])
	blocks.Put(b)
}

// Keep at most one block ahead of the TLS writer, even when the network stalls.
func (op *operation) sendRange(src io.ReaderAt, offset, length int64, write func([]byte) error) error {
	return op.pumpRange(length, func(buf []byte, pos int64) error {
		n, err := src.ReadAt(buf, offset+pos)
		if err == nil && n != len(buf) {
			return io.ErrUnexpectedEOF
		}
		return err
	}, write, nil)
}

// Overlap TLS decryption with positional writes and writeback submission.
// A disk failure must wake the pending read before returning either buffer.
func (op *operation) receiveRange(length int64, read func([]byte) error, write func([]byte) error, interrupt func()) error {
	return op.pumpRange(length, func(buf []byte, _ int64) error { return read(buf) }, write, interrupt)
}

func (op *operation) pumpRange(length int64, read func([]byte, int64) error, write func([]byte) error, interrupt func()) error {
	return op.pumpWithSetup(length, read, write, interrupt, nil)
}

func (op *operation) pumpWithSetup(length int64, read func([]byte, int64) error, write func([]byte) error, interrupt func(), authenticate func() error) error {
	a, b := blocks.Get().(*payloadBlock), blocks.Get().(*payloadBlock)
	defer releaseBlock(a)
	defer releaseBlock(b)
	return op.pumpBuffers(a[:], b[:], length, read, write, interrupt, authenticate)
}

// The unbuffered handoff is intentional. Once a writer accepts B it has
// finished using A, so only then may the reader fill A again.
func (op *operation) pumpBuffers(a, b []byte, length int64, read func([]byte, int64) error, write func([]byte) error, interrupt func(), authenticate func() error) error {
	ready := make(chan []byte)
	quit := make(chan struct{})
	result := make(chan error, 1)
	go func() {
		defer close(ready)
		for pos := int64(0); pos < length; {
			buf := a[:min(int64(len(a)), length-pos)]
			if err := read(buf, pos); err != nil {
				result <- err
				return
			}
			select {
			case ready <- buf:
			case <-quit:
				result <- invalid
				return
			case <-op.stop:
				result <- invalid
				return
			}
			pos += int64(len(buf))
			a, b = b, a
		}
		result <- nil
	}()
	// The unbuffered channel bounds speculative local work to one block.
	// Nothing reaches write or progress until the pinned connection is ready.
	if authenticate != nil {
		err := authenticate()
		if err == nil {
			select {
			case <-op.stop:
				err = invalid
			default:
			}
		}
		if err != nil {
			close(quit)
			<-result
			return err
		}
	}
	for buf := range ready {
		if err := write(buf); err != nil {
			close(quit)
			if interrupt != nil {
				interrupt()
			}
			<-result
			return err
		}
		op.bytes.Add(int64(len(buf)))
	}
	return <-result
}

// Only locally selected ordinary files use this path. The receiver still
// opens its destination after authenticating the one-use ticket.
func (op *operation) sendPinnedRange(s spec, authenticate func() error, write func([]byte) error) (result error) {
	var f *os.File
	defer func() {
		if f != nil {
			if err := f.Close(); result == nil {
				result = err
			}
		}
	}()
	read := func(buf []byte, pos int64) error {
		if f == nil {
			var err error
			f, err = openTransfer(s.Path, os.O_RDONLY)
			if err != nil {
				return err
			}
			info, err := f.Stat()
			if err != nil || !info.Mode().IsRegular() {
				return invalid
			}
		}
		n, err := f.ReadAt(buf, s.Offset+pos)
		if err == nil && n != len(buf) {
			return io.ErrUnexpectedEOF
		}
		return err
	}
	return op.pumpWithSetup(s.Length, read, write, nil, authenticate)
}
