package main

import (
	"errors"
	"testing"
	"time"
)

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
