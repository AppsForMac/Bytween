# Security policy

The current stable release receives security fixes. Upgrade both endpoints together.

Use [GitHub private vulnerability reporting](https://github.com/AppsForMac/Bytween/security/advisories/new). Provide the release, operating systems, expected and actual behavior and a minimal reproduction with synthetic files. Please avoid public disclosure while a fix is being prepared. Never attach real transfer contents, private keys, live invitation codes, unredacted addresses or personal logs.

Bytween is intended for trusted local networks. Check codes on the actual devices and review every incoming request. Treat received files as untrusted until you verify them. Do not expose the listener to the internet. Review [how transfers work](docs/PROTOCOL.md) and [signing limitations](docs/INSTALL.md) before deployment. There has been no independent security certification.

## Native sender certificate verification

Nearby peers present self-signed certificates. The Go sender uses TLS 1.3 and replaces public CA and hostname validation with a required fingerprint check in the same TLS configuration. Its VerifyConnection callback rejects an absent certificate or a leaf whose SHA-256 digest differs from the approved peer pin. The handshake must succeed before the receiver can read the transfer ticket or any payload. Compare verification codes on both devices to authenticate the initial pairing. A matching fingerprint alone cannot establish who owns a newly discovered device.

When changing this code, keep the callback and the custom trust setting together. Run `go test -race ./...` from `native/lanes`. TestMismatch checks the peer and ticket, and TestUnpinnedReceiverGetsNoApplicationBytes exercises a different self-signed receiver.
