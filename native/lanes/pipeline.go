package main

import (
	"io"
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
	a, b := blocks.Get().(*payloadBlock), blocks.Get().(*payloadBlock)
	defer releaseBlock(a)
	defer releaseBlock(b)
	ready := make(chan []byte)
	quit := make(chan struct{})
	result := make(chan error, 1)
	go func() {
		defer close(ready)
		for pos := int64(0); pos < length; {
			buf := a[:min(int64(blockBytes), length-pos)]
			if _, err := src.ReadAt(buf, offset+pos); err != nil {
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
	for buf := range ready {
		if err := write(buf); err != nil {
			close(quit)
			<-result
			return err
		}
		op.bytes.Add(int64(len(buf)))
	}
	return <-result
}
