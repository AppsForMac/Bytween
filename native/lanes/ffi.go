package main

import "C"
import (
	"encoding/json"
	"unsafe"
)

//export BytweenSignOffer
func BytweenSignOffer(key *C.char, digest, dst *C.uchar) C.int {
	if key == nil || digest == nil || dst == nil {
		return 0
	}
	encoded := []byte(C.GoString(key))
	defer clear(encoded)
	sig, err := signOffer(encoded, C.GoBytes(unsafe.Pointer(digest), 32))
	if err != nil || len(sig) > 72 {
		return 0
	}
	return C.int(copy(unsafe.Slice((*byte)(unsafe.Pointer(dst)), 72), sig))
}

//export BytweenVerifyOffer
func BytweenVerifyOffer(der *C.uchar, n C.int, digest, sig *C.uchar, m C.int) C.int {
	if der == nil || digest == nil || sig == nil || n < 1 || n > 4096 || m < 1 || m > 72 {
		return 0
	}
	return C.int(verifyOffer(C.GoBytes(unsafe.Pointer(der), n), C.GoBytes(unsafe.Pointer(digest), 32), C.GoBytes(unsafe.Pointer(sig), m)))
}

//export BytweenVerifyCertificateOffer
func BytweenVerifyCertificateOffer(der *C.uchar, n C.int, digest, sig *C.uchar, m C.int) C.int {
	if der == nil || digest == nil || sig == nil || n < 1 || n > 4096 || m < 1 || m > 72 {
		return 0
	}
	return C.int(verifyCertificateOffer(C.GoBytes(unsafe.Pointer(der), n), C.GoBytes(unsafe.Pointer(digest), 32), C.GoBytes(unsafe.Pointer(sig), m)))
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

//export BytweenIOMicros
func BytweenIOMicros() C.longlong {
	return C.longlong(ioMicros())
}

//export BytweenBundleSynced
func BytweenBundleSynced(id C.longlong) C.longlong {
	return C.longlong(syncedBundleBytes(int64(id)))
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

//export BytweenSizeNewOutput
func BytweenSizeNewOutput(path *C.char, size C.longlong) C.int {
	if path == nil || sizeNewOutput(C.GoString(path), int64(size)) != nil {
		return 0
	}
	return 1
}

//export BytweenPrepareNewOutput
func BytweenPrepareNewOutput(path *C.char, size C.longlong) C.int {
	if path == nil {
		return 0
	}
	mode, err := prepareOutput(C.GoString(path), int64(size), prepareLayout)
	if err != nil {
		return 0
	}
	return C.int(mode)
}
