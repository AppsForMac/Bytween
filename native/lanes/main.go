// Workers read and write disjoint file ranges at explicit offsets.
// Dart owns consent, job state, checkpoint ordering and publication.
package main

import (
	"bufio"
	"crypto/hmac"
	"crypto/sha256"
	"crypto/tls"
	"encoding/hex"
	"errors"
	"fmt"
	"hash"
	"io"
	"net"
	"os"
	"runtime"
	"strconv"
	"sync"
	"sync/atomic"
	"time"
)

func main() {}

// Receiver-local diagnostic clock. No timestamps are sent to the peer.
var ioOrigin = time.Now()

func ioMicros() int64 { return time.Since(ioOrigin).Microseconds() }

// Reuse only the buffers on the wire side of TLS. Never retain a socket,
// TLS state or plaintext. Each lane owns its buffer until transfer returns.
// Four idle pairs retain at most 1296 KiB. Extra lanes never wait for a slot.
type wireReaders chan *bufio.Reader
type wireWriters chan *bufio.Writer

var incomingRecords = make(wireReaders, 4)
var outgoingRecords = make(wireWriters, 4)

func (pool wireReaders) take(src io.Reader) *bufio.Reader {
	select {
	case r := <-pool:
		r.Reset(src)
		return r
	default:
		return bufio.NewReaderSize(src, 64<<10)
	}
}

func (pool wireReaders) release(r *bufio.Reader) {
	r.Reset(nil)
	select {
	case pool <- r:
	default:
	}
}

func (pool wireWriters) take(dst io.Writer) *bufio.Writer {
	select {
	case w := <-pool:
		w.Reset(dst)
		return w
	default:
		return bufio.NewWriterSize(dst, blockBytes+4096)
	}
}

func (pool wireWriters) release(w *bufio.Writer) {
	// A failed write may leave a partial record. Drop it without flushing.
	w.Reset(nil)
	select {
	case pool <- w:
	default:
	}
}

// Read several encrypted records per system call when data is available.
// A buffered reader returns short data immediately. It never delays a
// ticket or waits to fill a block. Deadlines and cancellation use raw.
type recordReader struct {
	net.Conn
	input *bufio.Reader
}

func (c *recordReader) Read(b []byte) (int, error) { return c.input.Read(b) }

// Keep handshake traffic immediate, then combine encrypted TLS records into
// block writes. The reader and writer of a sending lane share one goroutine.
type batchConn struct {
	net.Conn
	pending *bufio.Writer
}

func (c *batchConn) Write(b []byte) (int, error) {
	if c.pending == nil {
		return c.Conn.Write(b)
	}
	return c.pending.Write(b)
}

type spec struct {
	Files                              []bundleFile
	Path, Host, Key, Cert, Pin, Ticket string
	Offset, Length                     int64
	Port, FD                           int
	Plain                              bool
}

type operation struct {
	bundleReceiver bool // immutable after publication in running
	bytes          atomic.Int64
	status         atomic.Int64
	bundleStarted  bool // owned by transfer until it returns
	stop           chan struct{}
	once           sync.Once
}

// A journal snapshot must never consume a terminal poll or mistake an
// ordinary worker's buffered byte counter for a closed file prefix.
func syncedBundleBytes(id int64) int64 {
	v, ok := running.Load(id)
	if !ok {
		return 0
	}
	op := v.(*operation)
	if !op.bundleReceiver || op.status.Load() < -1 {
		return 0
	}
	return op.bytes.Load()
}

var running sync.Map
var sequence atomic.Int64
var slots = make(chan struct{}, 32)
var invalid = errors.New("invalid transfer")

func listen(ip string, port int) (*net.TCPListener, error) {
	return net.ListenTCP("tcp4", &net.TCPAddr{IP: net.ParseIP(ip), Port: port})
}

// A busy mobile peer may be scheduling multiple encrypted lanes. Keep the
// ticket and handshake bounded, separately from the payload idle timeout.
const setupTimeout = 10 * time.Second

// Only classify deadlines at the network operation that failed. Do not
// expose endpoint details or mistake a local file failure for a stalled peer.
type receiveDeadline struct {
	error
	status int64
}

func (d receiveDeadline) Unwrap() error { return d.error }

const (
	acceptDeadline  int64 = -5
	authDeadline    int64 = -6
	payloadDeadline int64 = -7
)

func receiveResult(err error, status int64) error {
	if err != nil && errors.Is(err, os.ErrDeadlineExceeded) {
		return receiveDeadline{err, status}
	}
	return err
}

func failureStatus(err error, bundleStarted bool) int64 {
	if bundleStarted {
		return -3 // Never fall back after a bundle has started writing.
	}
	if errors.Is(err, os.ErrDeadlineExceeded) {
		var d receiveDeadline
		if errors.As(err, &d) {
			return d.status
		}
		return -4
	}
	return -2
}

func start(s spec) (int64, error) {
	if s.FD != 0 && (!documentLeases || s.FD < 3 || s.Files != nil || s.Path != "" || s.Plain || s.Cert != "") {
		return 0, invalid
	}
	if s.Files != nil && !validBundle(s) {
		return 0, invalid
	}
	ip := net.ParseIP(s.Host)
	if ip.To4() == nil || !(ip.IsLoopback() || ip.IsPrivate() || ip.IsLinkLocalUnicast()) || s.Length <= 0 || s.Length > 32<<20 || s.Offset < 0 || s.Offset+s.Length < s.Offset || len(s.Ticket) != 32 || s.Port < 0 || s.Port > 65535 {
		return 0, invalid
	}
	var ln *net.TCPListener
	port := s.Port
	if s.Cert != "" {
		bind := "0.0.0.0"
		if ip.IsLoopback() {
			bind = "127.0.0.1"
		}
		var err error
		ln, err = listen(bind, s.Port)
		if err != nil {
			return 0, err
		}
		port = ln.Addr().(*net.TCPAddr).Port
	} else if s.Port == 0 || len(s.Pin) != 64 {
		return 0, invalid
	}
	id := sequence.Add(1)<<16 | int64(port)
	op := &operation{stop: make(chan struct{}), bundleReceiver: ln != nil && s.Files != nil}
	running.Store(id, op)
	go func() {
		defer func() { <-slots }()
		done := make(chan struct{})
		defer close(done)
		if err := op.transfer(s, ln, done); err != nil {
			op.status.Store(failureStatus(err, op.bundleStarted))
		} else {
			op.status.Store(-1)
		}
	}()
	return id, nil
}

func (op *operation) transfer(s spec, ln *net.TCPListener, done <-chan struct{}) (result error) {
	receiving := ln != nil
	var cert tls.Certificate
	var conn net.Conn
	var err error
	if receiving {
		defer ln.Close()
		go func() {
			select {
			case <-op.stop:
				ln.Close()
			case <-done:
			}
		}()
		ln.SetDeadline(time.Now().Add(setupTimeout))
		// Parse this lane's local identity while the authenticated control
		// response delivers the endpoint. The listener is already bound.
		if !s.Plain {
			cert, err = tls.X509KeyPair([]byte(s.Cert), []byte(s.Key))
			if err != nil {
				return err
			}
		}
		conn, err = ln.Accept()
		if err != nil {
			return receiveResult(err, acceptDeadline)
		}
		ln.Close()
		if !conn.RemoteAddr().(*net.TCPAddr).IP.Equal(net.ParseIP(s.Host)) {
			conn.Close()
			return invalid
		}
	} else {
		conn, err = net.DialTimeout("tcp4", net.JoinHostPort(s.Host, strconv.Itoa(s.Port)), setupTimeout)
		if err != nil {
			return err
		}
	}
	// Queue several encrypted blocks when an Android sender is sharing
	// the CPU with the application. Leave desktop TCP autotuning intact.
	if runtime.GOOS == "android" && !receiving {
		_ = conn.(*net.TCPConn).SetWriteBuffer(4 << 20)
	}
	raw := conn
	defer raw.Close()
	go func() {
		select {
		case <-op.stop:
			raw.Close()
		case <-done:
		}
	}()
	raw.SetDeadline(time.Now().Add(setupTimeout))
	var mac hash.Hash
	var batch *batchConn
	var authenticate func() error
	if s.Plain {
		// Only the isolated test adapter enables clear payloads. The one-use
		// authentication key travels exclusively over the pinned control channel.
		mac = hmac.New(sha256.New, []byte(s.Ticket))
	} else {
		cfg := &tls.Config{MinVersion: tls.VersionTLS13, DynamicRecordSizingDisabled: true}
		if receiving {
			cfg.Certificates = []tls.Certificate{cert}
			transport := raw
			if s.Length >= blockBytes {
				input := incomingRecords.take(raw)
				defer incomingRecords.release(input)
				transport = &recordReader{Conn: raw, input: input}
			}
			conn = tls.Server(transport, cfg)
			var ticket [32]byte
			if _, err = io.ReadFull(conn, ticket[:]); err != nil {
				return receiveResult(err, authDeadline)
			}
			if !hmac.Equal(ticket[:], []byte(s.Ticket)) {
				return invalid
			}
		} else {
			// Devices have self-signed certificates. Require the exact pinned DER
			// from the approved HTTPS peer before sending a ticket or payload.
			cfg.InsecureSkipVerify = true
			cfg.VerifyConnection = func(state tls.ConnectionState) error {
				if len(state.PeerCertificates) == 0 {
					return invalid
				}
				sum := sha256.Sum256(state.PeerCertificates[0].Raw)
				if hex.EncodeToString(sum[:]) != s.Pin {
					return invalid
				}
				return nil
			}
			batch = &batchConn{Conn: raw}
			conn = tls.Client(batch, cfg)
			authenticate = func() error {
				// Write drives the TLS handshake and pin check first.
				n, e := conn.Write([]byte(s.Ticket))
				if e != nil {
					return e
				}
				if n != len(s.Ticket) {
					return io.ErrShortWrite
				}
				batch.pending = outgoingRecords.take(raw)
				return nil
			}
			defer func() {
				if batch.pending != nil {
					outgoingRecords.release(batch.pending)
				}
			}()
			// Document providers and bundles keep their original open order.
			if s.Files != nil || s.FD != 0 {
				if err = authenticate(); err != nil {
					return err
				}
			}
		}
	}
	writePayload := func(block []byte) error {
		raw.SetDeadline(time.Now().Add(20 * time.Second))
		if n, e := conn.Write(block); e != nil {
			return e
		} else if n != len(block) {
			return io.ErrShortWrite
		}
		if mac != nil {
			mac.Write(block)
		}
		if batch != nil {
			return batch.pending.Flush()
		}
		return nil
	}
	if s.Files != nil {
		op.bundleStarted = true
		if receiving {
			return op.receiveBundle(s, conn)
		}
		return op.sendBundle(s, writePayload)
	}
	if authenticate != nil && s.Files == nil && s.FD == 0 {
		return op.sendPinnedRange(s, authenticate, writePayload)
	}
	flag := os.O_RDONLY
	if receiving {
		flag = os.O_WRONLY
	}
	var f *os.File
	if s.FD != 0 {
		if receiving || s.Plain || s.FD < 3 || s.Path != "" {
			return invalid
		}
		// Duplicate only the sender's local document lease. ReadAt shares
		// neither a seek cursor nor ownership with another worker.
		f, err = (bundleFile{FD: s.FD}).source()
	} else {
		f, err = openTransfer(s.Path, flag)
	}
	if err != nil {
		return err
	}
	defer func() {
		if e := f.Close(); result == nil {
			result = e
		}
	}()
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return invalid
	}
	traceWrites := receiving && os.Getenv("BYTWEEN_BUNDLE_TIMING") == "1"
	var writes, totalWrite, longestStart, longestEnd int64
	if receiving {
		var pos, submitted int64
		err = op.receiveFileRange(windowsWrites, s.Length, func(block []byte) error {
			raw.SetDeadline(time.Now().Add(20 * time.Second))
			_, e := io.ReadFull(conn, block)
			return receiveResult(e, payloadDeadline)
		}, func(block []byte) error {
			var begin int64
			if traceWrites {
				begin = ioMicros()
			}
			if n, e := f.WriteAt(block, s.Offset+pos); e != nil {
				return e
			} else if n != len(block) {
				return io.ErrShortWrite
			}
			if mac != nil {
				mac.Write(block)
			}
			if traceWrites {
				end := ioMicros()
				totalWrite += end - begin
				if writes == 0 || end-begin > longestEnd-longestStart {
					longestStart, longestEnd = begin, end
				}
			}
			writes++
			pos += int64(len(block))
			if !s.Plain && s.Length >= 2<<20 && (pos-submitted >= 2<<20 || pos == s.Length) {
				submitPages(f, s.Offset+submitted, pos-submitted)
				submitted = pos
			}
			return nil
		}, func() { raw.Close() })
		if err != nil {
			return err
		}
	} else if err = op.sendRange(f, s.Offset, s.Length, writePayload); err != nil {
		return err
	}
	if mac != nil {
		if receiving {
			var tag [32]byte
			if _, err = io.ReadFull(conn, tag[:]); err != nil {
				return err
			}
			if !hmac.Equal(tag[:], mac.Sum(nil)) {
				return invalid
			}
		} else if _, err = conn.Write(mac.Sum(nil)); err != nil {
			return err
		}
	}
	if traceWrites {
		fmt.Printf("OUTPUT_IO %d %t %d %d %d %d %d\n", s.Length, directOutput, writes, s.Offset, totalWrite, longestStart, longestEnd)
	}
	// File and journal flush follow in Dart. Only its HTTPS response is an ack.
	return nil
}
