package main

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestBundleGateBounds(t *testing.T) {
	win := newBundleGates("windows")
	if cap(win.flushes) != 16 || cap(win.streams) != 8 || win.opens != nil {
		t.Fatal("incorrect shared or streaming flush budget")
	}
	for _, platform := range []string{"linux", "android"} {
		if newBundleGates(platform) != (bundleGates{}) {
			t.Fatal("unexpected disk limit", platform)
		}
	}
	mac := newBundleGates("darwin")
	if mac.opens.limit != 4 || cap(mac.opens.jobs) != 0 || mac.streams != nil || mac.flushes != nil {
		t.Fatal("incorrect open budget")
	}
	defer close(mac.opens.jobs)
	release := make(chan struct{})
	defer close(release)
	for range 3 {
		if !mac.opens.submit(nil, func() { <-release }) {
			t.Fatal("missing opener")
		}
	}
	item := bundleFile{Path: filepath.Join(t.TempDir(), "fourth")}
	f, err := openSmall(nil, item, mac.opens, nil, func(*os.File) {})
	if err != nil {
		t.Fatal(err)
	}
	if err := f.Close(); err != nil {
		t.Fatal("open slot leaked", err)
	}
	if !mac.opens.submit(nil, func() { <-release }) {
		t.Fatal("fourth opener failed to return")
	}
	stop := make(chan struct{})
	close(stop)
	item.Path += "-cancelled"
	if _, err := openSmall(stop, item, mac.opens, nil, func(*os.File) {}); err != invalid {
		t.Fatal("cancelled open", err)
	}
	if _, err := os.Stat(item.Path); !os.IsNotExist(err) {
		t.Fatal("cancelled open created a file", err)
	}
}

func TestMixedBundleFlushLimits(t *testing.T) {
	g := newBundleGates("windows")
	// Hold all stream slots in actual callbacks. They must also occupy
	// half the shared budget, leaving room for an entire small window.
	entered, release := make(chan struct{}, 8), make(chan struct{})
	done := make(chan error, 8)
	defer close(release)
	for range 8 {
		go func() {
			done <- g.flushStream(nil, func() error {
				entered <- struct{}{}
				<-release
				return nil
			})
		}()
	}
	for range 8 {
		select {
		case <-entered:
		case <-time.After(3 * time.Second):
			t.Fatal("stream did not reach sync")
		}
	}
	if len(g.streams) != 8 || len(g.flushes) != 8 {
		t.Fatal("streams bypassed shared budget")
	}
	for range 7 {
		g.flushes <- struct{}{}
	}
	fail := errors.New("disk full")
	if err := g.flushes.flush(nil, func() error {
		if len(g.flushes) != 16 {
			t.Fatal("small sync bypassed shared budget")
		}
		return fail
	}); err != fail || len(g.flushes) != 15 {
		t.Fatal("small sync lost error or leaked slot", err)
	}
	for range 7 {
		<-g.flushes
	}
	for range 8 {
		release <- struct{}{}
		if err := <-done; err != nil {
			t.Fatal(err)
		}
	}
	if len(g.flushes)+len(g.streams) != 0 {
		t.Fatal("mixed sync leaked slots")
	}
}

func TestStreamFlushCancellationAndFailure(t *testing.T) {
	g := newBundleGates("windows")
	for range cap(g.flushes) {
		g.flushes <- struct{}{}
	}
	stop := make(chan struct{})
	done := make(chan error, 1)
	fail := errors.New("sync failed")
	go func() { done <- g.flushStream(stop, func() error { return fail }) }()
	deadline := time.Now().Add(3 * time.Second)
	for len(g.streams) == 0 && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	waiting := len(g.streams)
	close(stop)
	if err := <-done; waiting != 1 || err != invalid || len(g.streams) != 0 || len(g.flushes) != cap(g.flushes) {
		t.Fatal("cancel while waiting for shared slot", waiting, err)
	}
	for range cap(g.flushes) {
		<-g.flushes
	}
	if err := g.flushStream(nil, func() error { return fail }); err != fail || len(g.streams)+len(g.flushes) != 0 {
		t.Fatal("stream sync lost error or leaked slots", err)
	}
}

func TestSaturatedFlushCanCancel(t *testing.T) {
	slots := make(flushSlots, 1)
	entered, release := make(chan struct{}), make(chan struct{})
	done := make(chan error, 1)
	go func() { done <- slots.flush(nil, func() error { close(entered); <-release; return nil }) }()
	<-entered
	stop := make(chan struct{})
	close(stop)
	blocked := make(chan error, 1)
	go func() { blocked <- slots.flush(stop, func() error { return nil }) }()
	select {
	case err := <-blocked:
		if err != invalid {
			t.Errorf("unexpected result %v", err)
		}
	case <-time.After(time.Second):
		t.Error("blocked despite cancellation")
	}
	close(release)
	if err := <-done; err != nil || len(slots) != 0 {
		t.Fatalf("leaked flush slot: %v", err)
	}
}

func TestFailedFlushReleasesCapacity(t *testing.T) {
	slots := make(flushSlots, 1)
	fail := errors.New("disk error")
	if slots.flush(nil, func() error { return fail }) != fail || len(slots) != 0 {
		t.Fatal("sync failure lost or slot stuck")
	}
	calls := 0
	for _, gate := range []flushSlots{slots, nil} {
		if gate.flush(nil, func() error { calls++; return nil }) != nil {
			t.Fatal("unexpected error")
		}
	}
	if calls != 2 {
		t.Fatal("missing sync")
	}
}

// A busy writer cannot hold an opener after it has accepted the result.
func TestOpenPoolBoundAndCancellation(t *testing.T) {
	pool := newOpenPool(4)
	defer close(pool.jobs)
	occupied := make(chan struct{}, 4)
	release := make(chan struct{})
	defer close(release)
	for range 4 {
		pool.submit(nil, func() { occupied <- struct{}{}; <-release })
	}
	for range 4 {
		<-occupied
	}
	stop := make(chan struct{})
	result := make(chan error, 1)
	path := filepath.Join(t.TempDir(), "cancel")
	go func() { _, err := openSmall(stop, bundleFile{Path: path}, pool, nil, func(*os.File) {}); result <- err }()
	close(stop)
	select {
	case err := <-result:
		if err != invalid {
			t.Fatal(err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("cancellation stuck behind full pool")
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("created cancelled file", err)
	}
	release <- struct{}{}
	timing := &fileTiming{}
	f, err := openSmall(nil, bundleFile{Path: path}, pool, timing, func(*os.File) {})
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if !pool.submit(nil, func() {}) {
		t.Fatal("opener held until close")
	}
}

func TestOpenPoolDrainsAcceptedWork(t *testing.T) {
	pool := newOpenPool(1)
	defer close(pool.jobs)
	stop := make(chan struct{})
	entered, release, finished := make(chan struct{}), make(chan struct{}), make(chan struct{})
	if !pool.submit(stop, func() { close(entered); <-release; close(finished) }) {
		t.Fatal("work rejected")
	}
	<-entered
	close(stop)
	close(release)
	select {
	case <-finished:
	case <-time.After(2 * time.Second):
		t.Fatal("lost accepted work")
	}
}
