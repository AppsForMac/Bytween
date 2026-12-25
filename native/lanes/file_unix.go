//go:build !windows

package main

import (
	"os"
	"syscall"
)

const documentLeases = true

func openTransfer(path string, flags int) (*os.File, error) {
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
