package main

import (
	"fmt"
	"os"
	"time"
)

// Optional local diagnostics. These totals include overlapping work. No
// paths, peer identifiers or transfer secrets are recorded.
type fileTiming struct {
	open, write, sync, close, queued, openWait, writeWait time.Duration
	direct                                                int
}

func (t *fileTiming) start() time.Time {
	if t == nil {
		return time.Time{}
	}
	return time.Now()
}

type bundleTiming struct {
	start            time.Time
	files            []fileTiming
	handles, ordered time.Duration
}

func newBundleTiming(count int) *bundleTiming {
	if os.Getenv("BYTWEEN_BUNDLE_TIMING") != "1" {
		return nil
	}
	return &bundleTiming{start: time.Now(), files: make([]fileTiming, count)}
}
func (t *bundleTiming) file(i int) *fileTiming {
	if t == nil {
		return nil
	}
	return &t.files[i]
}
func (t *bundleTiming) report() {
	if t == nil {
		return
	}
	var total fileTiming
	for _, v := range t.files {
		total.open += v.open
		total.openWait += v.openWait
		total.write += v.write
		total.writeWait += v.writeWait
		total.sync += v.sync
		total.close += v.close
		total.queued += v.queued
		total.direct += v.direct
	}
	wait := t.handles + t.ordered
	fmt.Printf("BUNDLE_US %d %d %d %d %d %d %d %d %d %d %d %d %d\n", len(t.files), time.Since(t.start).Microseconds(), wait.Microseconds(), total.open.Microseconds(), total.write.Microseconds(), total.sync.Microseconds(), total.close.Microseconds(), total.queued.Microseconds(), total.direct, total.openWait.Microseconds(),
		t.handles.Microseconds(), total.writeWait.Microseconds(), t.ordered.Microseconds())
}
