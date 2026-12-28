//go:build !windows && (!linux || !amd64 || android)

package main

import "os"

func prepareLayout(*os.File, int64) bool { return false }
