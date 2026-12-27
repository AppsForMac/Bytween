package main

import (
	"errors"
	"os"
	"syscall"
)

const pageBytes = 4096

// Workers receive whole pages only on the direct path. Never pad a tail or
// round a write into a neighbouring range. All paths keep the sync barrier.
func wholePages(offset, length int64) bool {
	return offset >= 0 && length >= pageBytes && (offset|length)%pageBytes == 0
}

type outputFile struct {
	*os.File
	direct bool
}

// Some volumes accept a direct handle but reject the first aligned write.
// Retry only an unsupported zero-byte operation, on the very same file.
// Disk, permission and partial-write failures must reach the owner.
func (f *outputFile) put(block []byte, offset int64) (int, error) {
	n, err := f.WriteAt(block, offset)
	if !f.direct || n != 0 || !unsupportedDirect(err) {
		return n, err
	}
	old, statErr := f.Stat()
	if statErr != nil {
		return 0, statErr
	}
	replacement, openErr := openTransfer(f.Name(), os.O_WRONLY)
	if openErr != nil {
		return 0, openErr
	}
	current, statErr := replacement.Stat()
	if statErr != nil || !os.SameFile(old, current) {
		replacement.Close()
		return 0, invalid
	}
	if closeErr := f.Close(); closeErr != nil {
		replacement.Close()
		return 0, closeErr
	}
	f.File = replacement
	f.direct = false
	return f.WriteAt(block, offset)
}

// Windows ERROR_INVALID_FUNCTION, ERROR_NOT_SUPPORTED and ERROR_INVALID_PARAMETER.
// Only interpreted for a Windows direct handle.
func unsupportedDirect(err error) bool {
	return errors.Is(err, syscall.Errno(87)) || errors.Is(err, syscall.Errno(50)) || errors.Is(err, syscall.Errno(1))
}
