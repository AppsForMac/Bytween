//go:build !windows

package main

import (
	"os"
	"syscall"
)

const documentLeases = true

func openTransfer(path string, flags int) (*os.File, error) {
	return openChecked(path, flags, false)
}

// Use the same open handle and metadata for validation and length.
// Never truncate until the regular-file and single-link checks pass.
func openChecked(path string, flags int, clearExisting bool) (*os.File, error) {
	if flags&os.O_TRUNC != 0 || (clearExisting && flags&os.O_WRONLY == 0) {
		return nil, invalid
	}
	f, err := os.OpenFile(path, flags|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0600)
	if err != nil {
		return nil, err
	}
	if flags&os.O_WRONLY != 0 {
		info, e := f.Stat()
		if e != nil || !info.Mode().IsRegular() || info.Sys().(*syscall.Stat_t).Nlink != 1 {
			f.Close()
			if e != nil {
				return nil, e
			}
			return nil, invalid
		}
		if clearExisting && info.Size() != 0 {
			if err := f.Truncate(0); err != nil {
				f.Close()
				return nil, err
			}
		}
	}
	return f, nil
}

func (item bundleFile) source() (*os.File, error) {
	if item.FD == 0 {
		return openTransfer(item.Path, os.O_RDONLY)
	}
	// A document lease stays alive until the native worker exits. ReadAt
	// leaves its cursor untouched. Never close the application's descriptor.
	fd, err := syscall.Dup(item.FD)
	if err != nil {
		return nil, err
	}
	syscall.CloseOnExec(fd)
	return os.NewFile(uintptr(fd), "document"), nil
}

func openPayload(path string, flags int, clear bool, offset, length int64) (outputFile, error) {
	f, err := openChecked(path, flags, clear)
	return outputFile{File: f}, err
}

func payloadBuffer(length int) []byte { return make([]byte, length) }
