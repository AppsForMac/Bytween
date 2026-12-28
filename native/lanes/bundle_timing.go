package main

import (
	"fmt"
	"os"
	"strings"
	"time"
)

// Optional local diagnostics. These totals include overlapping work. No
// paths, peer identifiers or transfer secrets are recorded.
type fileTiming struct {
	requested, finished                                                        time.Duration
	open, write, sync, close, queued, openWait, writeWait, beforeSync, publish time.Duration
	calls, direct, through                                                     int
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
		total.beforeSync += v.beforeSync
		total.publish += v.publish
		total.write += v.write
		total.writeWait += v.writeWait
		total.sync += v.sync
		total.close += v.close
		total.queued += v.queued
		total.direct += v.direct
		total.through += v.through
	}
	wait := t.handles + t.ordered
	fmt.Printf("BUNDLE_US %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d\n", len(t.files), time.Since(t.start).Microseconds(), wait.Microseconds(), total.open.Microseconds(), total.write.Microseconds(), total.sync.Microseconds(), total.close.Microseconds(), total.queued.Microseconds(), total.direct, total.openWait.Microseconds(),
		t.handles.Microseconds(), total.writeWait.Microseconds(), t.ordered.Microseconds(), total.beforeSync.Microseconds(), total.publish.Microseconds(), total.through)
}

// The producer stamps each prefix before publishing the result channel.
// The reader consumes every earlier result before reading that timestamp.
// This measures visibility to polling, not the time of a Dart checkpoint.
type prefixTiming struct {
	ready           [32]time.Time
	advances, count int
	longest, total  time.Duration
}

func newPrefixTiming() *prefixTiming {
	if os.Getenv("BYTWEEN_BUNDLE_TIMING") != "1" {
		return nil
	}
	return &prefixTiming{}
}

func (t *prefixTiming) published(first, end int) {
	if t == nil {
		return
	}
	now := time.Now()
	t.advances++
	for i := first; i < end; i++ {
		t.ready[i] = now
	}
}

func (t *prefixTiming) collected() {
	if t == nil {
		return
	}
	lag := time.Since(t.ready[t.count])
	t.count++
	t.total += lag
	t.longest = max(t.longest, lag)
}

func (t *prefixTiming) report() {
	if t != nil {
		fmt.Printf("PREFIX_US %d %d %d %d\n", t.count, t.advances, t.total.Microseconds(), t.longest.Microseconds())
	}
}

// File operations can overlap across a stream. Only elapsed and ordered
// describe wall time. Queue time is included in sync.
func (t *bundleTiming) reportStream(size int64) {
	if t == nil {
		return
	}
	var total fileTiming
	for _, v := range t.files {
		total.calls += v.calls
		total.open += v.open
		total.write += v.write
		total.sync += v.sync
		total.close += v.close
		total.queued += v.queued
	}
	// Keep each stream on one line. Report intervals in the receiver's
	// monotonic clock so overlapping flushes are counted only once.
	elapsed := time.Since(t.start)
	var line strings.Builder
	fmt.Fprintf(&line, "STREAM_US %d %d %d %d %d %d %d %d %d %d", len(t.files), size, total.calls, elapsed.Microseconds(), t.ordered.Microseconds(), total.open.Microseconds(), total.write.Microseconds(), total.sync.Microseconds(), total.queued.Microseconds(), total.close.Microseconds())
	for _, v := range t.files {
		fmt.Fprintf(&line, " %d %d %d", v.requested.Microseconds(), (v.requested + v.queued).Microseconds(), v.finished.Microseconds())
	}
	fmt.Println(line.String())
}
