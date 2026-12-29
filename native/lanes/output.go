package main

import (
	"os"
	"runtime"
)

// Coalesce four network blocks into one positional write on Windows.
// A file lane can borrow a pair without waiting. Saturation falls back
// to the regular pipeline, so a slow disk cannot stall unrelated lanes.
// Allocate lazily, with a hard limit of eight MiB across the library.
const writeBytes = 4 * blockBytes

type writePair [2][writeBytes]byte
type writePool chan *writePair

func newWritePool(n int) writePool {
	p := make(writePool, n)
	for range n {
		p <- nil
	}
	return p
}

var windowsWrites = func() writePool {
	if runtime.GOOS == "windows" {
		return newWritePool(4)
	}
	return nil
}()

func (op *operation) receiveFileRange(pool writePool, length int64, read func([]byte) error, write func([]byte) error, interrupt func()) error {
	if pool == nil || length < 2*writeBytes {
		return op.receiveRange(length, read, write, interrupt)
	}
	var pair *writePair
	select {
	case pair = <-pool:
		if pair == nil {
			pair = new(writePair)
		}
	default:
		return op.receiveRange(length, read, write, interrupt)
	}
	defer func() {
		clear(pair[0][:])
		clear(pair[1][:])
		pool <- pair
	}()
	// Keep the original per-block deadline and cancellation cadence.
	// Never extend a partial final write into the next worker's range.
	fill := func(b []byte, _ int64) error {
		for len(b) > 0 {
			select {
			case <-op.stop:
				return invalid
			default:
			}
			n := min(len(b), blockBytes)
			if err := read(b[:n]); err != nil {
				return err
			}
			b = b[n:]
		}
		return nil
	}
	return op.pumpBuffers(pair[0][:], pair[1][:], length, fill, write, interrupt, nil)
}

// Size only a newly created staging file, before any workers can open it.
// The logical length never represents a durable offset. The ceiling is the
// current forward window of sixteen 32 MiB ranges.
func sizeNewOutput(path string, size int64) error {
	_, err := prepareOutput(path, size, nil)
	return err
}

// The optimization is optional. Never open a resumed file or infer a
// checkpoint from preallocated space. 1 = regular sizing, 2 = optimized.
func prepareOutput(path string, size int64, hint func(*os.File, int64) bool) (int, error) {
	if size <= 0 || size > 512<<20 {
		return 0, invalid
	}
	f, err := openTransfer(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY)
	if err != nil {
		return 0, err
	}
	mode := 1
	if hint != nil && hint(f, size) {
		mode = 2
	}
	err = f.Truncate(size)
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return 0, err
	}
	return mode, nil
}
