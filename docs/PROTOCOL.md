# How a transfer works

Bytween copies a selection once. Neither end publishes a browseable directory. The app needs two reachable peers, not a hosted service.

```mermaid
sequenceDiagram
    participant S as Sending device
    participant R as Receiving device
    S->>R: Discover locally or connect by address
    S->>R: Verify peer identity or a fresh QR
    S->>R: Offer a signed list of relative paths and sizes
    R->>R: Ask the user to accept
    R-->>S: Return approval and saved offsets
    S->>R: Send encrypted file bytes
    R->>R: Check and checkpoint received ranges
    R-->>S: Acknowledge completion
```

## Discovery and trust

The app uses local IPv4 addresses, DNS service discovery (`_bytween._tcp`) and local UDP beacons. The preferred transfer port is 47437. Discovery uses UDP 5353 and 47438. Device labels and discovery metadata can be visible to other machines on the network. A label alone does not authenticate a peer.

Each installation has its own certificate and private key. Compare the displayed verification code directly on both devices or use a fresh QR from the intended device. The app pins the peer certificate, meaning future connections can check its fingerprint. Do not share QR screenshots. An unexpected change in identity needs a new check.

A phone can also scan a computer's temporary receive code. In that path the computer connects back and the sender proves possession of the invitation. A new QR can resume an existing job. See [pickup](../lib/core/pickup.dart) and [QR encoding](../lib/core/compact_qr.dart).

## Transfer and recovery

The sender enumerates a selection into a manifest containing relative paths and sizes. A batch has a limit of 10,000 entries and 8 MiB of control data. The receiver validates the offer and requires explicit acceptance. Up to four offers can wait for a decision, each for 90 seconds. A declined or expired request does not authorize a new transfer.

The normal app requires encrypted transfers. Some low-level benchmarks and compatibility tests also exercise a plaintext code path. The app starts with plaintext disabled. Large files may use parallel ranges or a continuous upload. The upload route named `/v1/stream` accepts bytes for a transfer. It does not provide media playback, a file browser or persistent remote access.

The local journal records progress for interruption and resumption. Keep source files unchanged until completion. A pause may finish an in-flight range. Cancellation can retain completed files when selected. Name normalization and destination filesystem restrictions may change names. Every batch has its own destination.

## Encrypted transport and compatibility

On Linux, direct transfers use [OpenSSL 3](../lib/core/tls_transport.dart) if the system library and required symbols are available. A memory BIO is an in-memory buffer between OpenSSL and the socket. The adapter batches data in up to 256 KiB per call, uses TLS 1.2 or newer, and checks the receiving certificate against the saved SHA-256 fingerprint before handing the connection to the HTTP client. It uses the same device identity and port as the standard transport. Other platforms, reverse connections and direct probes use Dart SecureSocket. A missing Linux library selects SecureSocket. A failed handshake or fingerprint mismatch aborts that connection. A build with `--dart-define=BYTWEEN_DART_TLS=true` uses the Dart transport for comparison.

For encrypted batches of at least 24 MiB and below 64 MiB, updated receivers advertise `compactParallelTls` with an 8 MiB range size. If a single remaining file is at least 24 MiB and both ends support it, the sender can send up to four ranges concurrently. Each range is flushed before acknowledgement. The journal distinguishes these records so an older reader stops at an unknown record instead of treating a partial range as a longer one. A downgrade can require resending data. Older receivers continue to receive sequential uploads for that size. The 32 MiB range geometry used for large files is unchanged.

On Linux x86-64, encrypted parallel ranges of 16 MiB or larger can use [early writeback](../lib/core/writeback.dart). The receiver asks the operating system to start writing completed pages to storage while further bytes arrive. A hint does not advance the checkpoint. The required flushes still happen even when the hint fails or is unavailable.

For small files, each receiving connection can overlap up to 16 file writes with a combined pending payload limit of 2 MiB. Completion still follows bundle order and waits for data and journal flushes.

## Data boundaries

The recipient owns a local copy. A sender cannot revoke or delete that copy after delivery. Received files, job records, settings and saved identities remain on the device. Transport encryption does not encrypt exported files at rest. Clearing history is separate from deleting exported files.

[Sender](../lib/core/sender.dart) · [Receiver](../lib/core/receiver.dart) · [Journal](../lib/core/journal.dart) · [Transfer tests](../test/transfer_test.dart) · [Security policy](../SECURITY.md)
