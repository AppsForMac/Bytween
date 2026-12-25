package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"encoding/pem"
)

// The caller supplies SHA-256 of the same canonical offer bytes as the Dart
// implementation. The signature remains ASN.1 DER, including for older peers.
// No key material, signatures or caller buffers are retained between calls.
func signOffer(encoded, digest []byte) ([]byte, error) {
	block, _ := pem.Decode(encoded)
	if block == nil || block.Type != "EC PRIVATE KEY" || len(digest) != 32 {
		return nil, invalid
	}
	defer clear(block.Bytes)
	key, err := x509.ParseECPrivateKey(block.Bytes)
	if err != nil || key.Curve != elliptic.P256() {
		return nil, invalid
	}
	return ecdsa.SignASN1(rand.Reader, key, digest)
}

// -1 means the library could not load this key. An invalid signature returns
// zero and is never retried with a different verifier.
func verifyOffer(der, digest, sig []byte) int {
	key, err := x509.ParsePKIXPublicKey(der)
	pub, ok := key.(*ecdsa.PublicKey)
	if err != nil || !ok || pub.Curve != elliptic.P256() {
		return -1
	}
	if len(digest) == 32 && ecdsa.VerifyASN1(pub, digest, sig) {
		return 1
	}
	return 0
}
