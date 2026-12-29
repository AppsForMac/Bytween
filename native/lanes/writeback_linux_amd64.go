//go:build linux && amd64 && !android

package main

import (
	"os"
	"syscall"
)

// Start writeback from the writer itself, even when an entire range fits
// between polls. Only the owner can acknowledge a range after a real fsync.
func submitPages(f *os.File, offset, size int64) {
	const syncFileRangeWrite = 2
	_ = syscall.SyncFileRange(int(f.Fd()), offset, size, syncFileRangeWrite)
}

// Reserve contiguous space where possible before independent workers write
// distant offsets. One forward window at most, never the unbounded offer.
func prepareLayout(f *os.File, size int64) bool {
	return syscall.Fallocate(int(f.Fd()), 0, 0, size) == nil
}
