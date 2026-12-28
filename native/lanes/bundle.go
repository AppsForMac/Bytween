package main

import (
	"io"
	"net"
	"os"
	"runtime"
	"sync"
	"time"
)

// Only the local owner supplies paths and leased descriptors. No filename,
// size or descriptor from the data socket is ever used to open a file.
type bundleFile struct {
	Path     string
	Size     int64
	Modified int64
	FD       int
}

func validBundle(s spec) bool {
	if s.Plain || s.Path != "" || s.Offset != 0 || len(s.Files) < 2 || len(s.Files) > 32 {
		return false
	}
	paths := map[string]bool{}
	var size int64
	for _, item := range s.Files {
		if item.Size <= 0 || item.Size > 2<<20 {
			return false
		}
		if item.FD != 0 {
			if !documentLeases || item.FD < 3 || item.Path != "" || s.Cert != "" {
				return false
			}
		} else if item.Path == "" {
			return false
		}
		if s.Cert != "" {
			if paths[item.Path] {
				return false
			}
			paths[item.Path] = true
		}
		size += item.Size
	}
	return size == s.Length && size <= 16<<20
}

func (item bundleFile) check(f *os.File) error {
	info, err := f.Stat()
	if err != nil {
		return err
	}
	if !info.Mode().IsRegular() || info.Size() != item.Size || info.ModTime().UnixMilli() != item.Modified {
		return invalid
	}
	return nil
}

// A block can span any number of file boundaries. Check the source again
// before handing off the last block that contains bytes from that file.
func (op *operation) sendBundle(s spec, write func([]byte) error) error {
	var f *os.File
	defer func() {
		if f != nil {
			f.Close()
		}
	}()
	var i int
	var pos int64
	return op.pumpRange(s.Length, func(b []byte, _ int64) error {
		for len(b) > 0 {
			item := s.Files[i]
			if f == nil {
				var err error
				f, err = item.source()
				if err != nil {
					return err
				}
				if err = item.check(f); err != nil {
					return err
				}
			}
			n := min(int64(len(b)), item.Size-pos)
			if got, err := f.ReadAt(b[:n], pos); err != nil {
				return err
			} else if int64(got) != n {
				return io.ErrUnexpectedEOF
			}
			pos += n
			b = b[n:]
			if pos == item.Size {
				if err := item.check(f); err != nil {
					return err
				}
				if err := f.Close(); err != nil {
					return err
				}
				f = nil
				pos = 0
				i++
			}
		}
		return nil
	}, write, nil)
}

// A reader may be blocked on network input or waiting for a free handle.
// Make a contiguous prefix visible to polling as soon as Sync and Close
// succeed. The reader still drains all results in order and reports errors.
type bundlePrefix struct {
	mu     sync.Mutex
	op     *operation
	files  []bundleFile
	closed uint32 // validBundle caps the file count at 32
	next   int
	timing *prefixTiming
}

func (p *bundlePrefix) complete(index int, err error) error {
	if err != nil {
		return err
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	p.closed |= 1 << index
	first := p.next
	var n int64
	for p.next < len(p.files) && p.closed&(1<<p.next) != 0 {
		n += p.files[p.next].Size
		p.next++
	}
	if n != 0 {
		p.op.bytes.Add(n)
		p.timing.published(first, p.next)
	}
	return nil
}

// Retry only uncheckpointed regular files in the private staging tree.
// openChecked checks for links on the handle before any truncation.
func openBundleOutput(path string) (*os.File, error) {
	return openChecked(path, os.O_WRONLY|os.O_CREATE, true)
}

const pendingFiles = 8

// Each bundle can have several files ready at once. Bound outstanding
// Windows flushes across all lanes without serializing reads or writes.
// Every file still has its own Sync and Close before durable progress.
type flushSlots chan struct{}

// These limits are shared across connections. Keep the per-connection
// buffers, handles and ordered result windows independent of disk capacity.
type bundleGates struct {
	opens            *openPool
	flushes, streams flushSlots
}

func newBundleGates(platform string) bundleGates {
	switch platform {
	case "darwin":
		// Share four opens across connections. Release this gate before
		// waiting for either writer on the lane.
		return bundleGates{opens: newOpenPool(4)}
	case "windows":
		// Two windows of small files can sync concurrently. Larger
		// streaming bundles still share at most one window between them.
		return bundleGates{
			flushes: make(flushSlots, 2*pendingFiles),
			streams: make(flushSlots, pendingFiles),
		}
	}
	return bundleGates{}
}

var bundleDisk = newBundleGates(runtime.GOOS)

// Each opener immediately takes another waiting file instead of passing a
// permit to a sleeping writer. The unbuffered channel keeps queued work with
// its caller, which already owns a bounded handle slot and can still cancel.
type openPool struct {
	limit int
	jobs  chan func()
	once  sync.Once
}

func newOpenPool(limit int) *openPool {
	return &openPool{limit: limit, jobs: make(chan func())}
}

func (p *openPool) submit(stop <-chan struct{}, open func()) bool {
	p.once.Do(func() {
		for range p.limit {
			go func() {
				for job := range p.jobs {
					job()
				}
			}()
		}
	})
	select {
	case <-stop:
		return false
	case p.jobs <- open:
		return true
	}
}

// A checked file goes straight from its opener to the lane's writers.
// The callback takes ownership of the checked file before the opener returns.
func openSmall(stop <-chan struct{}, item bundleFile, pool *openPool, timing *fileTiming, ready func(*os.File)) (*os.File, error) {
	started := timing.start()
	var f *os.File
	var err error
	open := func() {
		select {
		case <-stop:
			err = invalid
			return
		default:
		}
		if timing != nil && pool != nil {
			timing.openWait = time.Since(started)
		}
		f, err = openBundleOutput(item.Path)
		if err == nil {
			if timing != nil {
				timing.open = time.Since(started)
			}
			ready(f)
		}
	}
	if pool == nil {
		open()
	} else {
		done := make(chan struct{})
		if !pool.submit(stop, func() { open(); close(done) }) {
			return nil, invalid
		}
		<-done
	}
	return f, err
}

// Acquire the narrower gate first so a waiting stream cannot reserve a
// shared slot. Release both on cancellation or a failed sync.
func (g bundleGates) flushStream(stop <-chan struct{}, syncFile func() error) error {
	return g.streams.flush(stop, func() error {
		return g.flushes.flush(stop, syncFile)
	})
}

func (slots flushSlots) flush(stop <-chan struct{}, syncFile func() error) error {
	if slots == nil {
		return syncFile()
	}
	select {
	case slots <- struct{}{}:
		defer func() { <-slots }()
	case <-stop:
		return invalid
	}
	select {
	case <-stop:
		return invalid
	default:
		return syncFile()
	}
}

// An ordered result is just a completion channel. Don't tie
// buffer or file availability to the slowest earlier sync in the group.
type smallWindow struct {
	writers, syncers chan func()
	finished         chan struct{}
	handles          chan struct{}
	results          int
}

func newSmallWindow(platform string, stop <-chan struct{}) smallWindow {
	switch platform {
	case "darwin":
		// Bound reads, opens and pending syncs together. Take a writer
		// only after open completes. Any close releases capacity, but
		// only the closed prefix advances durable progress.
		finished := make(chan struct{})
		return smallWindow{
			writers:  newWriters(stop, finished),
			syncers:  newFileWorkers(syncersPerLane),
			finished: finished,
			handles:  make(chan struct{}, pendingFiles),
			results:  2 * pendingFiles,
		}
	case "windows":
		// Reuse any of eight closed slots even if an earlier file is
		// blocked in FlushFileBuffers. Never open a ninth file per lane.
		return smallWindow{handles: make(chan struct{}, pendingFiles), results: 2 * pendingFiles}
	default:
		return smallWindow{results: pendingFiles}
	}
}

func reserveSlot(stop <-chan struct{}, slots chan struct{}) bool {
	select {
	case <-stop:
		return false
	default:
	}
	if slots == nil {
		return true
	}
	select {
	case slots <- struct{}{}:
		return true
	case <-stop:
		return false
	}
}

// Both stages share the same eight handles. A file in either queue holds
// a slot until Close, so neither producer can block on a full queue.
// Separating the pools keeps slow Sync calls from tying up both writers.
const writersPerLane = 2
const syncersPerLane = 2

func drainFiles(jobs <-chan func()) {
	for job := range jobs {
		job()
	}
}

func newFileWorkers(count int) chan func() {
	jobs := make(chan func(), pendingFiles)
	for range count {
		go drainFiles(jobs)
	}
	return jobs
}

func newWriters(stop, finished <-chan struct{}) chan func() {
	jobs := newFileWorkers(writersPerLane)
	// One cancellation listener per lane replaces a waiter per file.
	// If both writers are in WriteAt, reclaim queued files immediately.
	// After stop closes writeSmall rejects every unstarted write. A single
	// receive claims each job, so an in-flight file stays with its writer.
	go func() {
		select {
		case <-stop:
			drainFiles(jobs)
		case <-finished:
		}
	}()
	return jobs
}

func (w smallWindow) finish() {
	if w.writers != nil {
		// All results have been drained, including on read or save errors.
		close(w.writers)
		close(w.syncers)
		close(w.finished)
	}
}

func (w smallWindow) closed() {
	if w.handles != nil {
		<-w.handles
	}
}

// At most eight outstanding payloads fit the streaming two-block budget.
// Recycle plaintext as soon as Write returns, before a potentially slow sync.
const smallFileBytes = 2 * blockBytes / pendingFiles

type smallFileBlock [smallFileBytes]byte

func fitsSmallWindow(files []bundleFile) bool {
	for _, item := range files {
		if item.Size <= 0 || item.Size > smallFileBytes {
			return false
		}
	}
	return len(files) > 0
}

var smallBlocks = sync.Pool{New: func() any { return new(smallFileBlock) }}

func releaseSmall(b *smallFileBlock) {
	clear(b[:])
	smallBlocks.Put(b)
}

func (op *operation) writeSmall(f io.WriterAt, data []byte, timing *fileTiming) error {
	select {
	case <-op.stop:
		return invalid
	default:
	}
	started := timing.start()
	n, err := f.WriteAt(data, 0)
	if err != nil {
		return err
	}
	if n != len(data) {
		return io.ErrShortWrite
	}
	if timing != nil {
		timing.write = time.Since(started)
	}
	return nil
}

// Only an opened file can enter the write queue.
func (w smallWindow) queueWrite(timing *fileTiming, save func()) {
	queued := timing.start()
	w.writers <- func() {
		if timing != nil {
			timing.writeWait = time.Since(queued)
		}
		save()
	}
}

type smallOutput interface {
	io.WriterAt
	Sync() error
	Close() error
}

// Every path releases the buffer after its last use and the handle slot
// after Close. Neither a failed Sync nor a failed Close can advance a prefix.
func (op *operation) finishSmall(f smallOutput, b *smallFileBlock, size int64, timing *fileTiming, window smallWindow, complete func(error)) {
	err := op.writeSmall(f, b[:size], timing)
	written := timing.start()
	releaseSmall(b)
	if err != nil {
		window.closeSmall(f, timing, err, complete)
		return
	}
	started := timing.start()
	if timing != nil {
		timing.beforeSync = started.Sub(written)
	}

	// A successful write transfers sole ownership of the open handle.
	// Even after cancellation the sync queue drains before the lane exits.
	syncAndClose := func() {
		syncErr := bundleDisk.flushes.flush(op.stop, func() error {
			if timing != nil {
				if window.syncers != nil || bundleDisk.flushes != nil {
					timing.queued = time.Since(started)
				}
				if directOutput {
					timing.direct = 1
				}
			}
			return f.Sync()
		})
		if timing != nil {
			timing.sync = time.Since(started)
		}
		window.closeSmall(f, timing, syncErr, complete)
	}
	if window.syncers != nil {
		window.syncers <- syncAndClose
		return
	}
	syncAndClose()
}

func (w smallWindow) closeSmall(f smallOutput, timing *fileTiming, err error, complete func(error)) {
	closing := timing.start()
	if e := f.Close(); err == nil {
		err = e
	}
	if timing != nil {
		timing.close = time.Since(closing)
	}
	w.closed()
	complete(err)
}

func (op *operation) saveSmall(item bundleFile, b *smallFileBlock, timing *fileTiming, window smallWindow, complete func(error)) {
	abandon := func(err error) {
		releaseSmall(b)
		window.closed()
		complete(err)
	}
	select {
	case <-op.stop:
		abandon(invalid)
		return
	default:
	}
	if window.writers != nil {
		_, err := openSmall(op.stop, item, bundleDisk.opens, timing, func(file *os.File) {
			window.queueWrite(timing, func() {
				op.finishSmall(file, b, item.Size, timing, window, complete)
			})
		})
		if err != nil {
			abandon(err)
		}
		return
	}
	started := timing.start()
	f, err := openSmallOutput(item.Path, timing)
	if timing != nil {
		timing.open = time.Since(started)
	}
	if err != nil {
		abandon(err)
		return
	}
	op.finishSmall(f, b, item.Size, timing, window, complete)
}

// Publish before signalling the ordered reader. The result send is the
// last access to this file's timing. Success requires Sync and Close.
func (p *bundlePrefix) result(index int, timing *fileTiming, out chan<- error) func(error) {
	return func(err error) {
		started := timing.start()
		err = p.complete(index, err)
		if timing != nil {
			timing.publish = time.Since(started)
		}
		out <- err
	}
}

// Overlap the next file with pending syncs. Report progress only through
// the contiguous prefix whose sync AND close have both succeeded.
func (op *operation) receiveBundle(s spec, conn net.Conn) error {
	return op.receiveBundleWithPool(s, conn, windowsWrites)
}

// Only combine writes if no network block group will straddle a file
// boundary. A truncated stream must never hold back the preceding file.
// The final file can end in a short group.
func streamPool(pool writePool, files []bundleFile) writePool {
	if pool != nil {
		for i, item := range files {
			if i+1 < len(files) && item.Size%writeBytes != 0 {
				return nil
			}
		}
	}
	return pool
}

func (op *operation) receiveBundleWithPool(s spec, conn net.Conn, pool writePool) error {
	var pending []chan error
	var window smallWindow
	prefix := bundlePrefix{op: op, files: s.Files, timing: newPrefixTiming()}
	limit := pendingFiles
	var trace *bundleTiming
	var f *os.File
	var i int
	var pos int64
	collect := func(wait bool) error {
		for len(pending) > 0 {
			head := pending[0]
			if !wait && len(pending) < limit && len(head) == 0 {
				break
			}
			pending = pending[1:]
			var started time.Time
			if trace != nil {
				started = time.Now()
			}
			err := <-head
			if trace != nil {
				trace.ordered += time.Since(started)
			}
			if err != nil {
				return err
			}
			prefix.timing.collected()
		}
		return nil
	}
	defer func() {
		if f != nil {
			f.Close()
		}
		for _, p := range pending {
			<-p
		}
		window.finish()
	}()
	// Independent files can open, write and sync concurrently. Always
	// drain in order, even when a later file has already closed.
	if fitsSmallWindow(s.Files) {
		window = newSmallWindow(runtime.GOOS, op.stop)
		limit = window.results
		trace = newBundleTiming(len(s.Files))
		for i, item := range s.Files {
			if err := collect(false); err != nil {
				return err
			}
			started := time.Time{}
			if trace != nil {
				started = time.Now()
			}
			if !reserveSlot(op.stop, window.handles) {
				return invalid
			}
			if trace != nil {
				trace.handles += time.Since(started)
			}
			b := smallBlocks.Get().(*smallFileBlock)
			conn.SetReadDeadline(time.Now().Add(20 * time.Second))
			if _, err := io.ReadFull(conn, b[:item.Size]); err != nil {
				releaseSmall(b)
				window.closed()
				return err
			}
			p := make(chan error, 1)
			pending = append(pending, p)
			timing := trace.file(i)
			go op.saveSmall(item, b, timing, window, prefix.result(i, timing, p))
		}
		if err := collect(true); err != nil {
			return err
		}
		trace.report()
		prefix.timing.report()
		return nil
	}
	// Keep buffered byte progress separate from the durable prefix.
	pipe := &operation{stop: op.stop}
	trace = newBundleTiming(len(s.Files))
	err := pipe.receiveFileRange(streamPool(pool, s.Files), s.Length, func(b []byte) error {
		conn.SetReadDeadline(time.Now().Add(20 * time.Second))
		_, err := io.ReadFull(conn, b)
		return err
	}, func(b []byte) error {
		for len(b) > 0 {
			select {
			case <-op.stop:
				return invalid
			default:
			}
			item := s.Files[i]
			if f == nil {
				if err := collect(false); err != nil {
					return err
				}
				var err error
				timing := trace.file(i)
				started := timing.start()
				f, err = openBundleOutput(item.Path)
				if timing != nil {
					timing.open = time.Since(started)
				}
				if err != nil {
					return err
				}
			}
			n := min(int64(len(b)), item.Size-pos)
			timing := trace.file(i)
			started := timing.start()
			if got, err := f.Write(b[:n]); err != nil {
				return err
			} else if int64(got) != n {
				return io.ErrShortWrite
			}
			if timing != nil {
				timing.write += time.Since(started)
				timing.calls++
			}
			b = b[n:]
			pos += n
			if pos == item.Size {
				p := make(chan error, 1)
				pending = append(pending, p)
				go func(file *os.File, index int) {
					t := trace.file(index)
					start := t.start()
					err := bundleDisk.flushStream(op.stop, func() error {
						if t != nil {
							t.queued = time.Since(start)
						}
						return file.Sync()
					})
					if t != nil {
						t.sync = time.Since(start)
					}
					start = t.start()
					if e := file.Close(); err == nil {
						err = e
					}
					if t != nil {
						t.close = time.Since(start)
					}
					p <- prefix.complete(index, err)
				}(f, i)
				f = nil
				i++
				pos = 0
			}
		}
		return collect(false)
	}, func() { conn.Close() })
	if err != nil {
		return err
	}
	if err := collect(true); err != nil {
		return err
	}
	trace.reportStream(s.Length)
	prefix.timing.report()
	return nil
}
