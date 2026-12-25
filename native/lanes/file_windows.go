package main

import (
	"os"
	"path/filepath"
	"strings"
	"syscall"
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
	h, err := syscall.CreateFile(name, access, syscall.FILE_SHARE_READ|syscall.FILE_SHARE_WRITE, nil, mode, syscall.FILE_ATTRIBUTE_NORMAL|syscall.FILE_FLAG_OPEN_REPARSE_POINT, 0)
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
	return os.NewFile(uintptr(h), path), nil
}
