package main

import (
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"unsafe"
)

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

// Use the same open handle and metadata for validation and length.
// Never truncate until the regular-file and single-link checks pass.
func openChecked(path string, flags int, clearExisting bool) (*os.File, error) {
	return openWithAttrs(path, flags, clearExisting, 0)
}

func openWithAttrs(path string, flags int, clearExisting bool, extra uint32) (*os.File, error) {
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
	}
	h, err := syscall.CreateFile(name, access, syscall.FILE_SHARE_READ|syscall.FILE_SHARE_WRITE, nil, mode, syscall.FILE_ATTRIBUTE_NORMAL|syscall.FILE_FLAG_OPEN_REPARSE_POINT|extra, 0)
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
	return f, nil
}

// Use unbuffered IO only for complete aligned payloads. No metadata or
// checkpoint file uses this path. Both handles get identical link checks.
func openPayload(path string, flags int, clear bool, offset, length int64) (outputFile, error) {
	const noBuffering = 0x20000000 // FILE_FLAG_NO_BUFFERING
	if flags&os.O_WRONLY != 0 && wholePages(offset, length) {
		f, err := openWithAttrs(path, flags, clear, noBuffering)
		if err == nil || !unsupportedDirect(err) {
			return outputFile{File: f, direct: err == nil}, err
		}
	}
	f, err := openChecked(path, flags, clear)
	return outputFile{File: f}, err
}

// Slice within the allocation so the Go runtime retains its backing storage.
func payloadBuffer(length int) []byte {
	b := make([]byte, length+pageBytes-1)
	skip := int(-uintptr(unsafe.Pointer(&b[0])) & (pageBytes - 1))
	return b[skip : skip+length : skip+length]
}
