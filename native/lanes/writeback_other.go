//go:build !linux || !amd64 || android

package main

import "os"

func submitPages(_ *os.File, _, _ int64) {}
