package main

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"encoding/pem"
	"errors"
	"io"
	"math/big"
	"net"
	"os"
	"strings"
	"sync"
	"testing"
	"time"
)

func pair(t *testing.T) (spec, spec) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	cert := &x509.Certificate{SerialNumber: big.NewInt(1), NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour)}
	der, err := x509.CreateCertificate(rand.Reader, cert, cert, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	encoded, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	digest := sha256.Sum256(der)
	dir := t.TempDir()
	src := spec{Path: dir + "/source", Host: "127.0.0.1", Pin: hex.EncodeToString(digest[:]), Ticket: strings.Repeat("T", 32), Offset: 19, Length: 512*1024 + 11}
	dst := src
	dst.Path = dir + "/dest"
	dst.Cert = string(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}))
	dst.Key = string(pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: encoded}))
	data := make([]byte, src.Length+src.Offset+5)
	rand.Read(data)
	if err = os.WriteFile(src.Path, data, 0600); err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(dst.Path, make([]byte, len(data)), 0600); err != nil {
		t.Fatal(err)
	}
	return src, dst
}

func runPair(t *testing.T, s, d spec) (error, error) {
	t.Helper()
	ln, err := listen("127.0.0.1", 0)
	if err != nil {
		t.Fatal(err)
	}
	s.Port = ln.Addr().(*net.TCPAddr).Port
	stop := make(chan struct{})
	done := make(chan struct{})
	defer close(done)
	result := make(chan error, 1)
	go func() { result <- (&operation{stop: stop}).transfer(d, ln, done) }()
	err = (&operation{stop: stop}).transfer(s, nil, done)
	return err, <-result
}

func TestFailureStatus(t *testing.T) {
	timeout := &net.OpError{Op: "read", Err: os.ErrDeadlineExceeded}
	if failureStatus(timeout, false) != -4 || failureStatus(invalid, false) != -2 ||
		failureStatus(timeout, true) != -3 || failureStatus(invalid, true) != -3 {
		t.Fatal("timeout classification must never make a failed bundle retryable")
	}
}

func TestReceiveDeadlineStage(t *testing.T) {
	timeout := &net.OpError{Op: "read", Err: os.ErrDeadlineExceeded}
	for i, stage := range []int64{acceptDeadline, authDeadline, payloadDeadline} {
		err := receiveResult(timeout, stage)
		if failureStatus(err, false) != -5-int64(i) || failureStatus(err, true) != -3 {
			t.Fatal("incorrect timeout status or unsafe bundle fallback", stage)
		}
		if receiveResult(nil, stage) != nil || receiveResult(invalid, stage) != invalid || failureStatus(receiveResult(net.ErrClosed, stage), false) != -2 {
			t.Fatal("non-timeout classified as deadline", stage)
		}
	}
}

func TestRange(t *testing.T) {
	for _, plain := range []bool{false, true} {
		s, d := pair(t)
		s.Plain = plain
		d.Plain = plain
		if a, b := runPair(t, s, d); a != nil || b != nil {
			t.Fatal(a, b)
		}
		got, _ := os.ReadFile(d.Path)
		want, _ := os.ReadFile(s.Path)
		clear(want[:s.Offset])
		clear(want[s.Offset+s.Length:])
		if !bytes.Equal(got, want) {
			t.Fatal("bytes outside range changed or range incomplete")
		}
	}
}

func TestParallel(t *testing.T) {
	s, d := pair(t)
	var wg sync.WaitGroup
	for i := range 4 {
		a, b := s, d
		a.Offset = int64(i) * 131072
		b.Offset = a.Offset
		a.Length = 131072
		b.Length = a.Length
		wg.Add(1)
		go func() {
			defer wg.Done()
			if x, y := runPair(t, a, b); x != nil || y != nil {
				t.Error(x, y)
			}
		}()
	}
	wg.Wait()
	got, _ := os.ReadFile(d.Path)
	want, _ := os.ReadFile(s.Path)
	if !bytes.Equal(got[:524288], want[:524288]) {
		t.Fatal("bad parallel output")
	}
}

func TestMismatch(t *testing.T) {
	s, d := pair(t)
	wrong := s
	wrong.Pin = strings.Repeat("0", 64)
	if a, b := runPair(t, wrong, d); a == nil || b == nil {
		t.Fatal("accepted unpinned peer")
	}
	s.Ticket = strings.Repeat("A", 32)
	if _, b := runPair(t, s, d); b == nil {
		t.Fatal("accepted wrong ticket")
	}
	data, _ := os.ReadFile(d.Path)
	if !bytes.Equal(data, make([]byte, len(data))) {
		t.Fatal("unexpected encrypted writes")
	}
	s.Plain = true
	d.Plain = true
	if _, b := runPair(t, s, d); b == nil {
		t.Fatal("accepted mismatched HMAC")
	}
}
func TestCancelAndTruncate(t *testing.T) {
	s, d := pair(t)
	if err := os.Truncate(s.Path, s.Length-1); err != nil {
		t.Fatal(err)
	}
	if a, b := runPair(t, s, d); a == nil || b == nil {
		t.Fatal("accepted truncated source")
	}
	ln, err := listen("127.0.0.1", 0)
	if err != nil {
		t.Fatal(err)
	}
	stop := make(chan struct{})
	close(stop)
	started := time.Now()
	if (&operation{stop: stop}).transfer(d, ln, make(chan struct{})) == nil || time.Since(started) > 2*time.Second {
		t.Fatal("cancel missed")
	}
}
func TestBounds(t *testing.T) {
	s, _ := pair(t)
	s.Port = 12345
	for _, n := range []int64{-1, 0, 32<<20 + 1} {
		s.Length = n
		if _, err := start(s); err == nil {
			t.Fatal("accepted invalid size")
		}
	}
}

func TestReadAhead(t *testing.T) {
	data := make([]byte, 5*blockBytes+31)
	rand.Read(data)
	op := &operation{stop: make(chan struct{})}
	var out bytes.Buffer
	if err := op.sendRange(bytes.NewReader(data), 7, int64(len(data)-7), func(p []byte) error {
		time.Sleep(time.Millisecond)
		_, err := out.Write(p)
		return err
	}); err != nil || !bytes.Equal(data[7:], out.Bytes()) || op.bytes.Load() != int64(out.Len()) {
		t.Fatal("read ahead changed payload or progress", err)
	}
	failed := &operation{stop: make(chan struct{})}
	if err := failed.sendRange(bytes.NewReader(data), 0, int64(len(data)), func([]byte) error { return invalid }); err != invalid || failed.bytes.Load() != 0 {
		t.Fatal("failed write was acknowledged", err)
	}
}

func TestOffer(t *testing.T) {
	_, d := pair(t)
	digest := sha256.Sum256([]byte("offer"))
	sig, err := signOffer([]byte(d.Key), digest[:])
	if err != nil {
		t.Fatal(err)
	}
	block, _ := pem.Decode([]byte(d.Cert))
	cert, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		t.Fatal(err)
	}
	der := cert.RawSubjectPublicKeyInfo
	if verifyOffer(der, digest[:], sig) != 1 {
		t.Fatal("valid signature failed")
	}
	digest[0] ^= 1
	if verifyOffer(der, digest[:], sig) != 0 || verifyOffer(nil, digest[:], sig) != -1 {
		t.Fatal("invalid input accepted")
	}
	if _, err = signOffer(nil, digest[:]); err == nil {
		t.Fatal("invalid key accepted")
	}
}

func TestDocumentRangeLease(t *testing.T) {
	if !documentLeases {
		s, _ := pair(t)
		s.Path = ""
		s.FD = 123
		s.Port = 5000
		if _, err := start(s); err == nil {
			t.Fatal("accepted foreign descriptor")
		}
		return
	}
	s, d := pair(t)
	f, err := os.Open(s.Path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	want, err := os.ReadFile(s.Path)
	if err != nil {
		t.Fatal(err)
	}
	s.FD = int(f.Fd())
	s.Path = ""
	if a, b := runPair(t, s, d); a != nil || b != nil {
		t.Fatal(a, b)
	}
	got, err := os.ReadFile(d.Path)
	if err != nil || !bytes.Equal(got[s.Offset:s.Offset+s.Length], want[s.Offset:s.Offset+s.Length]) {
		t.Fatal("bad range", err)
	}
	if pos, err := f.Seek(0, 1); err != nil || pos != 0 {
		t.Fatal("changed or closed lease", pos, err)
	}
	for _, bad := range []spec{{FD: 2}, {FD: s.FD, Plain: true}, {FD: s.FD, Cert: "receiver"}, {FD: s.FD, Path: d.Path}} {
		bad.Host = s.Host
		bad.Length = s.Length
		bad.Port = 65001
		bad.Ticket = s.Ticket
		bad.Pin = s.Pin
		if _, err := start(bad); err == nil {
			t.Fatal("accepted ambiguous or unauthorized descriptor")
		}
	}
}

func TestRejectAliasedOutputBeforeWrite(t *testing.T) {
	s, d := pair(t)
	alias := d.Path + "-link"
	if err := os.Link(s.Path, alias); err != nil {
		t.Fatal(err)
	}
	for _, flags := range []int{os.O_WRONLY, os.O_WRONLY | os.O_CREATE} {
		if f, e := openTransfer(alias, flags); e == nil {
			f.Close()
			t.Fatal("opened a multiply-linked output")
		}
	}
}

func TestCertificateOffer(t *testing.T) {
	_, d := pair(t)
	_, other := pair(t)
	cert, _ := pem.Decode([]byte(d.Cert))
	different, _ := pem.Decode([]byte(other.Cert))
	digest := sha256.Sum256([]byte("signed offer"))
	sig, err := signOffer([]byte(d.Key), digest[:])
	if err != nil || verifyCertificateOffer(cert.Bytes, digest[:], sig) != 1 {
		t.Fatal("valid certificate offer failed")
	}
	parsed, err := x509.ParseCertificate(cert.Bytes)
	if err != nil {
		t.Fatal(err)
	}
	if verifyCertificateOffer(different.Bytes, digest[:], sig) != 0 ||
		verifyCertificateOffer(parsed.RawSubjectPublicKeyInfo, digest[:], sig) != -1 ||
		verifyCertificateOffer(cert.Bytes, digest[:], nil) != 0 {
		t.Fatal("did not reject incorrect certificate or signature")
	}
	digest[0] ^= 1
	if verifyCertificateOffer(cert.Bytes, digest[:], sig) != 0 {
		t.Fatal("accepted changed offer")
	}
}

func TestRecordReaderDropsUnreadData(t *testing.T) {
	pool := make(wireReaders, 1)
	first := pool.take(strings.NewReader("old"))
	if c, err := first.ReadByte(); err != nil || c != 'o' || first.Buffered() != 2 {
		t.Fatal(c, err)
	}
	pool.release(first)
	second := pool.take(strings.NewReader("new"))
	if second != first || second.Buffered() != 0 {
		t.Fatal("reader did not reset")
	}
	data, err := io.ReadAll(second)
	if err != nil || string(data) != "new" {
		t.Fatal(string(data), err)
	}
	pool.release(second)
}

type failedRecordSink struct{}

func (failedRecordSink) Write(b []byte) (int, error) { return 1, io.ErrClosedPipe }

func TestRecordWriterDropsFailedOutput(t *testing.T) {
	pool := make(wireWriters, 1)
	first := pool.take(failedRecordSink{})
	if _, err := first.WriteString("old"); err != nil {
		t.Fatal(err)
	}
	if err := first.Flush(); err != io.ErrClosedPipe || first.Buffered() != 2 {
		t.Fatal(err)
	}
	pool.release(first)
	var dst bytes.Buffer
	second := pool.take(&dst)
	if second != first || second.Buffered() != 0 {
		t.Fatal("writer did not reset")
	}
	if _, err := second.WriteString("new"); err != nil {
		t.Fatal(err)
	}
	if err := second.Flush(); err != nil || dst.String() != "new" {
		t.Fatal(dst.String(), err)
	}
	pool.release(second)
}

func TestRecordBuffersNeverShareActiveLanes(t *testing.T) {
	reads, writes := make(wireReaders, 1), make(wireWriters, 1)
	r1, r2 := reads.take(strings.NewReader("a")), reads.take(strings.NewReader("b"))
	w1, w2 := writes.take(io.Discard), writes.take(io.Discard)
	if r1 == r2 || w1 == w2 {
		t.Fatal("active buffers shared")
	}
	reads.release(r1)
	reads.release(r2)
	writes.release(w1)
	writes.release(w2)
	if len(reads) != 1 || len(writes) != 1 {
		t.Fatal("idle capacity exceeded")
	}
}

func TestPinnedReadGate(t *testing.T) {
	for _, mode := range []string{"allow", "reject", "stop"} {
		op := &operation{stop: make(chan struct{})}
		first := make(chan struct{})
		reads, writes := 0, 0
		ready := false
		err := op.pumpWithSetup(blockBytes+1, func(b []byte, pos int64) error {
			reads++
			if pos == 0 {
				close(first)
			}
			b[0] = byte(reads)
			return nil
		}, func(b []byte) error {
			writes++
			if !ready || b[0] != byte(writes) {
				t.Fatal("premature or out-of-order write")
			}
			return nil
		}, nil, func() error {
			select {
			case <-first:
			case <-time.After(2 * time.Second):
				t.Error("local read did not overlap authentication")
				return invalid
			}
			if mode == "reject" {
				return invalid
			}
			if mode == "stop" {
				close(op.stop)
				return nil
			}
			ready = true
			return nil
		})
		if mode == "allow" {
			if err != nil || reads != 2 || writes != 2 || op.bytes.Load() != blockBytes+1 {
				t.Fatal("incomplete transfer", err)
			}
		} else if err == nil || reads != 1 || writes != 0 || op.bytes.Load() != 0 {
			t.Fatal("failed setup released data", mode, err, reads, writes)
		}
	}
}

func TestPinnedSourceError(t *testing.T) {
	s, _ := pair(t)
	if err := os.Remove(s.Path); err != nil {
		t.Fatal(err)
	}
	op := &operation{stop: make(chan struct{})}
	err := op.sendPinnedRange(s, func() error { return nil }, func([]byte) error { t.Fatal("wrote absent file"); return nil })
	if !os.IsNotExist(err) || op.bytes.Load() != 0 {
		t.Fatal("source error lost", err)
	}
}

func TestInvalidReceiverKeyBeforeAccept(t *testing.T) {
	_, d := pair(t)
	d.Key = "invalid"
	ln, err := listen("127.0.0.1", 0)
	if err != nil {
		t.Fatal(err)
	}
	done := make(chan struct{})
	defer close(done)
	started := time.Now()
	if err := (&operation{stop: make(chan struct{})}).transfer(d, ln, done); err == nil || time.Since(started) > 2*time.Second {
		t.Fatal("waited for peer before detecting bad identity", err)
	}
	if _, err := ln.Accept(); err == nil {
		t.Fatal("listener left open")
	}
}

// A receiver with any other certificate must see neither the ticket nor file data.
func TestUnpinnedReceiverGetsNoApplicationBytes(t *testing.T) {
	s, _ := pair(t)
	_, other := pair(t)
	cert, err := tls.X509KeyPair([]byte(other.Cert), []byte(other.Key))
	if err != nil {
		t.Fatal(err)
	}
	ln, err := listen("127.0.0.1", 0)
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	s.Port = ln.Addr().(*net.TCPAddr).Port
	if err := ln.SetDeadline(time.Now().Add(10 * time.Second)); err != nil {
		t.Fatal(err)
	}
	result := make(chan int, 1)
	go func() {
		raw, err := ln.Accept()
		if err != nil {
			result <- -1
			return
		}
		defer raw.Close()
		raw.SetDeadline(time.Now().Add(10 * time.Second))
		conn := tls.Server(raw, &tls.Config{MinVersion: tls.VersionTLS13, Certificates: []tls.Certificate{cert}})
		var first [1]byte
		n, _ := conn.Read(first[:])
		result <- n
	}()
	done := make(chan struct{})
	defer close(done)
	err = (&operation{stop: make(chan struct{})}).transfer(s, nil, done)
	if n := <-result; n != 0 || !errors.Is(err, invalid) {
		t.Fatalf("expected pin rejection before application data, read %d bytes, sender error %v", n, err)
	}
}
