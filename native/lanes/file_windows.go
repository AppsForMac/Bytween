package main

import (
	"os"
	"path/filepath"
	"strings"
	"syscall"
)

// Let the system combine adjacent writes. The checkpoint owner still
// flushes the file before acknowledging it. Keep diagnostics tied to the
// actual flags passed to CreateFile.
const transferAttrs = syscall.FILE_ATTRIBUTE_NORMAL | syscall.FILE_FLAG_OPEN_REPARSE_POINT
const directOutput = transferAttrs&0x20000000 != 0 // FILE_FLAG_NO_BUFFERING

// Android document leases are not Windows file handles.
const documentLeases = false

func (item bundleFile) source() (*os.File, error) {
	if item.FD != 0 {
		return nil, invalid
	}
	return openTransfer(item.Path, os.O_RDONLY)
}

// Never follow a reparse point or truncate an alias before checking the
// opened handle. Each worker has an independent seek position and allows
// sibling ranges and Dart's durable checkpoint handle to coexist.
func openTransfer(path string, flags int) (*os.File, error) {
	return openChecked(path, flags, false)
}

// Each small output has one cached write. Ask Windows to start persisting
// it in WriteAt, while other files are still arriving. Keep the explicit
// Sync and Close barriers, even when the filesystem accepts this hint.
// Never apply it to multi-write streams, ranges or source handles.
const writeThrough = 0x80000000 // FILE_FLAG_WRITE_THROUGH

func openSmallOutput(path string, timing *fileTiming) (*os.File, error) {
	return openCheckedHandle(path, os.O_WRONLY|os.O_CREATE, true, true, timing)
}

// Use the same open handle and metadata for validation and length.
// Never truncate until the regular-file and single-link checks pass.
func openChecked(path string, flags int, clearExisting bool) (*os.File, error) {
	return openCheckedHandle(path, flags, clearExisting, false, nil)
}

func createTransfer(singleWrite bool, create func(uint32) (syscall.Handle, error)) (syscall.Handle, bool, error) {
	if singleWrite {
		h, err := create(transferAttrs | writeThrough)
		// Some filesystems reject write-through. Only retry unsupported
		// options at open, before any handle checks, truncation or writes.
		switch err {
		case syscall.Errno(1), syscall.Errno(50), syscall.Errno(87):
			// ERROR_INVALID_FUNCTION, ERROR_NOT_SUPPORTED, ERROR_INVALID_PARAMETER.
		default:
			return h, err == nil, err
		}
	}
	h, err := create(transferAttrs)
	return h, false, err
}

func openCheckedHandle(path string, flags int, clearExisting, singleWrite bool, timing *fileTiming) (*os.File, error) {
	if flags&os.O_TRUNC != 0 || (clearExisting && flags&os.O_WRONLY == 0) {
		return nil, invalid
	}
	path = filepath.Clean(path)
	volume := filepath.VolumeName(path)
	if !filepath.IsAbs(path) || len(volume) != 2 || volume[1] != ':' || strings.Contains(path[2:], ":") || !filepath.IsLocal(path[3:]) {
		return nil, invalid
	}
	name, err := syscall.UTF16PtrFromString(`\\?\` + path)
	if err != nil {
		return nil, err
	}
	access := uint32(syscall.GENERIC_READ)
	writing := flags&os.O_WRONLY != 0
	if writing {
		access |= syscall.GENERIC_WRITE
	}
	mode := uint32(syscall.OPEN_EXISTING)
	if flags&os.O_CREATE != 0 {
		mode = syscall.OPEN_ALWAYS
		if flags&os.O_EXCL != 0 {
			mode = syscall.CREATE_NEW
		}
	}
	h, through, err := createTransfer(singleWrite, func(attrs uint32) (syscall.Handle, error) {
		return syscall.CreateFile(name, access, syscall.FILE_SHARE_READ|syscall.FILE_SHARE_WRITE, nil, mode, attrs, 0)
	})
	if err != nil {
		return nil, err
	}
	var info syscall.ByHandleFileInformation
	kind, err := syscall.GetFileType(h)
	if err != nil || kind != syscall.FILE_TYPE_DISK || syscall.GetFileInformationByHandle(h, &info) != nil ||
		info.FileAttributes&(syscall.FILE_ATTRIBUTE_REPARSE_POINT|syscall.FILE_ATTRIBUTE_DIRECTORY) != 0 || (writing && info.NumberOfLinks != 1) {
		syscall.CloseHandle(h)
		return nil, invalid
	}
	f := os.NewFile(uintptr(h), path)
	if clearExisting && (info.FileSizeHigh != 0 || info.FileSizeLow != 0) {
		if err := f.Truncate(0); err != nil {
			f.Close()
			return nil, err
		}
	}
	if timing != nil && through {
		timing.through = 1
	}
	return f, nil
}

// Mark the empty staging file sparse before setting EOF. A higher range can
// then land first without materializing the unwritten, zero-filled prefix.
// File systems without sparse files still use the normal truncate path.
func prepareLayout(f *os.File, _ int64) bool {
	const fsctlSetSparse = 0x0900c4
	var returned uint32
	return syscall.DeviceIoControl(syscall.Handle(f.Fd()), fsctlSetSparse, nil, 0, nil, 0, &returned, nil) == nil
}
