// Bytween bulk transport. Like croc, use independent concurrent workers
// reading and writing at explicit offsets. The Dart owner still controls
// consent, job state, range ordering, fsync, checkpoints and publication.
package main

import "C"
import (
	"bufio"
	"crypto/hmac"
	"crypto/sha256"
	"crypto/tls"
	"encoding/hex"
	"encoding/json"
	"errors"
	"hash"
	"io"
	"net"
	"os"
	"runtime"
	"strconv"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

func main() {}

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
	bytes         atomic.Int64
	status        atomic.Int64
	bundleStarted bool // owned by transfer until it returns
	stop          chan struct{}
	once          sync.Once
}

var running sync.Map
var sequence atomic.Int64
var slots = make(chan struct{}, 32)
var invalid = errors.New("invalid transfer")

func listen(ip string, port int) (*net.TCPListener, error) {
	return net.ListenTCP("tcp4", &net.TCPAddr{IP: net.ParseIP(ip), Port: port})
}

func start(s spec) (int64, error) {
	if s.FD != 0 && (s.FD < 3 || s.Files != nil || s.Path != "" || s.Plain || s.Cert != "") {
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
	op := &operation{stop: make(chan struct{})}
	running.Store(id, op)
	go func() {
		defer func() { <-slots }()
		done := make(chan struct{})
		defer close(done)
		if err := op.transfer(s, ln, done); err != nil {
			if op.bundleStarted {
				// Do not retry rejected paths or failed disk writes on the portable path.
				op.status.Store(-3)
			} else {
				op.status.Store(-2)
			}
		} else {
			op.status.Store(-1)
		}
	}()
	return id, nil
}

func (op *operation) transfer(s spec, ln *net.TCPListener, done <-chan struct{}) error {
	receiving := ln != nil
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
		ln.SetDeadline(time.Now().Add(5 * time.Second))
		conn, err = ln.Accept()
		if err != nil {
			return err
		}
		ln.Close()
		if !conn.RemoteAddr().(*net.TCPAddr).IP.Equal(net.ParseIP(s.Host)) {
			conn.Close()
			return invalid
		}
	} else {
		conn, err = net.DialTimeout("tcp4", net.JoinHostPort(s.Host, strconv.Itoa(s.Port)), 4*time.Second)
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
	raw.SetDeadline(time.Now().Add(6 * time.Second))
	var mac hash.Hash
	var batch *batchConn
	if s.Plain {
		// Only the isolated test adapter enables clear payloads. The one-use
		// authentication key travels exclusively over the pinned control channel.
		mac = hmac.New(sha256.New, []byte(s.Ticket))
	} else {
		cfg := &tls.Config{MinVersion: tls.VersionTLS13, DynamicRecordSizingDisabled: true}
		if receiving {
			cert, err := tls.X509KeyPair([]byte(s.Cert), []byte(s.Key))
			if err != nil {
				return err
			}
			cfg.Certificates = []tls.Certificate{cert}
			conn = tls.Server(raw, cfg)
			var ticket [32]byte
			if _, err = io.ReadFull(conn, ticket[:]); err != nil {
				return err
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
			if _, err = conn.Write([]byte(s.Ticket)); err != nil {
				return err
			}
			// Enough space for one full payload block and TLS record overhead.
			batch.pending = bufio.NewWriterSize(raw, blockBytes+4096)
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
		f, err = os.OpenFile(s.Path, flag|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	}
	if err != nil {
		return err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return invalid
	}
	if receiving {
		var pos, submitted int64
		err = op.receiveRange(s.Length, func(block []byte) error {
			raw.SetDeadline(time.Now().Add(20 * time.Second))
			_, e := io.ReadFull(conn, block)
			return e
		}, func(block []byte) error {
			if n, e := f.WriteAt(block, s.Offset+pos); e != nil {
				return e
			} else if n != len(block) {
				return io.ErrShortWrite
			}
			if mac != nil {
				mac.Write(block)
			}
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
	// File and journal flush follow in Dart. Only its HTTPS response is an ack.
	return nil
}

//export BytweenDocumentRanges
func BytweenDocumentRanges() C.int { return 1 }

//export BytweenStart
func BytweenStart(config *C.char) C.longlong {
	return startConfig(config, false)
}

//export BytweenStartBundle
func BytweenStartBundle(config *C.char) C.longlong {
	return startConfig(config, true)
}

func startConfig(config *C.char, bundle bool) C.longlong {
	var s spec
	if config == nil || json.Unmarshal([]byte(C.GoString(config)), &s) != nil || (s.Files != nil) != bundle {
		return 0
	}
	select {
	case slots <- struct{}{}:
	default:
		return 0
	}
	id, err := start(s)
	if err != nil {
		<-slots
		return 0
	}
	return C.longlong(id)
}

//export BytweenPoll
func BytweenPoll(id C.longlong, stop C.int) C.longlong {
	v, ok := running.Load(int64(id))
	if !ok {
		return -2
	}
	op := v.(*operation)
	if stop != 0 {
		op.once.Do(func() { close(op.stop) })
	}
	if status := op.status.Load(); status != 0 {
		running.Delete(int64(id))
		return C.longlong(status)
	}
	return C.longlong(op.bytes.Load())
}
