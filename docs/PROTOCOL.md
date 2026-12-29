# How a transfer works

Bytween copies a selection once. Neither end publishes a browseable directory. The app needs two reachable peers, not a hosted service.

```mermaid
sequenceDiagram
    participant S as Sending device
    participant R as Receiving device
    S->>R: Discover locally or connect by address
    S->>R: Verify peer identity or a fresh QR
    S->>R: Offer a signed list of relative paths and sizes
    R->>R: Check per-device consent or ask the user
    R-->>S: Return approval and saved offsets
    S->>R: Send encrypted file bytes
    R->>R: Check and checkpoint received ranges
    R-->>S: Acknowledge completion
```

## Displaying a verification code

When a person selects an unverified device, the sender may request a comparison over direct, pinned TLS. A GET to `/v1/verify-device` issues a one-use challenge tied to the source address for 20 seconds. The POST carries the signed offer envelope with kind `verify-device-v1`, the sender pin and the challenge, bound to the receiver pin. Chat challenges are separate. The receiver requires Receive to be on and displays its own public code with the observed address for up to 45 seconds. There is one card at a time and a 30-second cooldown. Discovery probes stay silent. A card grants no trust or transfer permission. If unsupported or dismissed, compare with My QR.

## Discovery and trust

The app uses local IPv4 addresses, DNS service discovery (`_bytween._tcp`) and local UDP beacons. The preferred transfer port is 47437. Discovery uses UDP 5353 and 47438. Device labels and discovery metadata can be visible to other machines on the network. A label alone does not authenticate a peer.

Each installation has its own certificate and private key. Compare the displayed verification code directly on both devices or use a fresh QR from the intended device. The app pins the peer certificate, meaning future connections can check its fingerprint. Do not share QR screenshots. An unexpected change in identity needs a new check.

A phone can also scan a computer's temporary receive code. In that path the computer connects back and the sender proves possession of the invitation. A new QR can resume an existing job. See [pickup](../lib/core/pickup.dart) and [QR encoding](../lib/core/compact_qr.dart).

## Direct chat

Both devices must have each other saved and verified, with Receive on. The sender checks the receiver certificate on a direct encrypted connection. A GET to `/v1/chat` returns a single-use challenge tied to the source address for up to 20 seconds. A POST carries a signed `chat-v1` message for the receiving identity with that challenge, the sender fingerprint, background state and optional text. A status probe omits text. The receiver checks the saved identity and signature before delivering text or returning presence. Discovery alone never establishes presence.

An unreachable device appears offline, including when its operating system suspends it. Text has no offline queue or automatic retry. The sender can lose a reply after the other device received a message. Check before resending. Each device retains up to 200 texts per conversation in memory until exit or removal of the saved peer.

Files use the signed `chat-files-v1` offer kind and normal encrypted transfer and recovery records. Approval takes place in the conversation unless the user previously enabled auto-accept for that peer. Resumption must preserve the job kind. Older peers reject this kind. Sending a regular file to an older peer requires a separate action.

## Transfer and recovery

The sender enumerates a selection into a manifest containing relative paths and sizes. A batch has a limit of 10,000 entries and 8 MiB of control data. The receiver validates the offer and asks for approval by default. A user can separately authorize automatic acceptance for encrypted offers from an individually saved and verified device. This requires Receive to be on and the verified signing certificate fingerprint to match. Device names and network addresses never grant permission. Up to four offers can wait for a decision, each for 90 seconds. A declined or expired request does not authorize a new transfer.

The normal app requires encrypted transfers. Some low-level benchmarks and compatibility tests also exercise a plaintext code path. The app starts with plaintext disabled. Large files may use parallel ranges or a continuous upload. The upload route named `/v1/stream` accepts bytes for a transfer. It does not provide media playback, a file browser or persistent remote access.

The local journal records progress for interruption and resumption. Keep source files unchanged until completion. A pause may finish an in-flight range. Cancellation can retain completed files when selected. Name normalization and destination filesystem restrictions may change names. Every batch has its own destination.

## Encrypted transport and compatibility

On Linux, direct transfers use [OpenSSL 3](../lib/core/tls_transport.dart) if the system library and required symbols are available. A memory BIO is an in-memory buffer between OpenSSL and the socket. The adapter batches data in up to 256 KiB per call, uses TLS 1.2 or newer, and checks the receiving certificate against the saved SHA-256 fingerprint before handing the connection to the HTTP client. It uses the same device identity and port as the standard transport. Other platforms, reverse connections and direct probes use Dart SecureSocket. A missing Linux library selects SecureSocket. A failed handshake or fingerprint mismatch aborts that connection. A build with `--dart-define=BYTWEEN_DART_TLS=true` uses the Dart transport for comparison.

For encrypted batches of at least 24 MiB and below 64 MiB, updated receivers advertise `compactParallelTls` with an 8 MiB range size. If a single remaining file is at least 24 MiB and both ends support it, the sender can send up to four ranges concurrently. Each range is flushed before acknowledgement. The journal distinguishes these records so an older reader stops at an unknown record instead of treating a partial range as a longer one. A downgrade can require resending data. Older receivers continue to receive sequential uploads for that size. The 32 MiB range geometry used for large files is unchanged.

On Linux x86-64, encrypted parallel ranges of 16 MiB or larger can use [early writeback](../lib/core/writeback.dart). The receiver asks the operating system to start writing completed pages to storage while further bytes arrive. A hint does not advance the checkpoint. The required flushes still happen even when the hint fails or is unavailable.

For small files, each receiving connection can overlap up to 16 file writes (32 on Linux) with a combined pending payload limit of 2 MiB. Completion still follows bundle order and waits for data and journal flushes.

## Optional parallel workers

The [native workers](../native/lanes/main.go) write disjoint ranges at explicit offsets. Only a continuous sequence of durable ranges advances the restart position.

1. Linux, Windows, macOS and Android builds with a loaded worker library advertise `rangeWorker: 1`. The sender must already have approval. Direct peers normally use up to four lanes. See below for optional split ranges and wider desktop transfers. A single file can be split into ranges and different files can be written concurrently. Reverse connections and peers missing the extension stay on the existing transport.
2. The pinned HTTPS request to `/v1/worker` carries the existing job credentials, file index, range and ordering mode. The receiver validates the request under its normal file lock. It chooses the file from the accepted manifest. A remote peer cannot name an arbitrary destination.
3. The receiver returns a temporary TCP port and a fresh random ticket inside the existing HTTPS response headers. The listener accepts a single connection from the same IPv4 address with a ten-second connection deadline. Encrypted jobs require TLS 1.3 and the exact device certificate fingerprint before sending the ticket or file data. The receiver checks the ticket before writing. If the separate connection is unavailable, the sender can retry the range over the normal encrypted upload path.
4. Each worker transfers a bounded byte range in blocks of up to 256 KiB. The receiver waits for its file flush and journal update before returning a final offset in the HTTPS response body. A header alone never confirms delivery. A reconnect checks whether old writes are still finishing before fetching the latest offsets. An incomplete range is retried from the saved position.

The CI-only clear-payload test uses a separate approved plaintext job. Large clear ranges authenticate the bytes with a one-use HMAC-SHA256 key delivered over the encrypted control channel. They offer no confidentiality. The test sender also disables TLS bundling for small clear files. The public app keeps encryption enabled. Do not expose the test harness to a shared network.

## Data boundaries

The recipient owns a local copy. A sender cannot revoke or delete that copy after delivery. Received files, job records, settings and saved identities remain on the device. Transport encryption does not encrypt exported files at rest. Clearing history is separate from deleting exported files.

[Sender](../lib/core/sender.dart) · [Receiver](../lib/core/receiver.dart) · [Journal](../lib/core/journal.dart) · [Transfer tests](../test/transfer_test.dart) · [Security policy](../SECURITY.md)

## Development transfer changes

These extensions are optional. The original HTTPS offer, signed bytes,
peer checks, TLS requirements and checkpoint format stay the same.

- An encrypted receiver advertising `dualRangeTls: true` accepts parallel
  uploads starting at 64 MiB. The 64 to under 96 MiB interval uses the
  existing 32 MiB range geometry. An older receiver still gets its original
  sequential upload in this interval. Compact ranges from 24 MiB to below 64 MiB keep the
  original 8 MiB geometry.
- An encrypted receiver advertising both `smallWorkerTls: true` and
  `rangeWorker: 1` can serve native workers for single files from 8 MiB.
  The sender can fall back to regular encrypted uploads. Document-provider
  descriptors still use the regular transport.
- The Go sender has a two-buffer pipeline per worker. While TLS writes a block
  the reader can fetch one more 256 KiB block. The reader must stop before
  the file is closed or its buffers cleared and reused. This does not advance
  the receiver's acknowledged offset.
- With the new library the sender can sign and receiver can verify the same
  SHA-256/P-256 ECDSA offers through Go's standard library. Old libraries
  retain the Dart implementation. The authenticated certificate and curve
  checks remain mandatory. An invalid native signature is final.
- File selection keeps up to eight inspections active across a window of
  32 siblings. Results preserve selection order and depth-first traversal.

- Development checks exercise both directions of signature compatibility.
- A direct sender can reuse the idle HTTPS connection from a successful
  certificate-pinned device check, once, for up to two seconds. The handoff
  requires the exact returned peer object. An unpinned discovery, a reverse
  connection, a new address or an expired check gets no such handoff.
  The sender can retain that object while updating a saved display name or
  refreshing discovery at the same address, port and certificate pin.
  Encrypted batches up to 2 MiB using this handoff can occupy one bundle if
  the receiver's advertised file count allows it. The receiver still flushes
  files, records offsets and confirms completion in the normal order.

An immediate subsequent encrypted Android send to the identical peer object
can use the completed direct job's pinned HTTPS client for at most 18 seconds.
The new job still requires a signed offer, a fresh token and receiver approval.
Invites, reverse connections, cancellations and failed jobs are excluded.

When the receiver advertises `finishBundle`, an encrypted sender with just one
bundle remaining may ask for completion with `x-finish-bundle: 1`. The
receiver commits file offsets first and reacquires the ordinary exclusive
finish lock. A missing completion state still requires the normal finish
request. Earlier senders and receivers retain two requests. Short writes
are grouped for journal sync, normally at eight contiguous files or 512 KiB (16 files or 1 MiB on Linux),
with smaller groups at the halfway point or end of a short bundle. Only
durable offsets count towards resume.

### Optional split workers

For an approved encrypted, single-entry job, a receiver can advertise
`splitWorkerTls: 1`. A sender may include `x-bytween-parts` on a worker
request. The default is one. Both sides compute the same permitted count
from the manifest, range and ordering mode. An unstriped file below 24 MiB
can use four sockets for a range of at least 8 MiB. Parallel ranges of
at least 8 MiB in jobs below 96 MiB can use two sockets each. This allows
more streams without changing the resume record format or checkpoint size.

The first port and ticket use the existing headers. Extra pairs add
`-1`, `-2`, `-3` as applicable. Each socket has a distinct one-use ticket
and the same TLS and pin checks as a single worker. For N sockets the
relative boundaries are floor(length × i / N) for i from 0 through N.
All sockets must finish successfully before the receiver flushes the file,
persists the checkpoint and returns its offset. On a failure the group
drains before any regular HTTPS retry. A partial group has no checkpoint.

Linux native peers can negotiate up to eight concurrent 32 MiB ranges
on encrypted single files of at least 256 MiB. The receiver's overall
request cap and the 16-range checkpoint window remain in effect. Native
Linux x86-64 writers submit completed pages for background writeback from
the writing thread. The file sync and checkpoint sync remain mandatory.

### Reusing HTTPS for short transfers

An approved encrypted job containing a single file of at least 8 MiB
and less than 24 MiB can advertise `shortParallelTls: 2097152`. A direct
Android sender can then use up to four pinned HTTPS uploads at a time.
Each request covers the next 2 MiB boundary or shorter tail. The receiver
enforces alignment, overlap and window limits. It syncs each range and
journals its end before responding. Bit 29 on a chunk record identifies
this layout. Earlier readers stop at the unknown record, which can require
resending bytes. The ordinary sequential fallback discards staged chunks
before overwriting data. Peers missing the capability use the prior path.

A receiver with native bundle support advertises `bundleWorkerTls: 1` on
encrypted jobs. Direct senders can use `POST /v1/worker-bundle` with the
usual job credentials, ordered `x-file-indexes` and an empty body. Each
request locks 2 to 32 distinct, unstarted files of up to 2 MiB each,
16 MiB total. The receiver returns the same one-use TLS lane headers as
`/v1/worker`. The sender checks the pin, sends the ticket, then streams
the files in order. The accepted manifest gives exact lengths. Neither
paths nor local file descriptors travel on the data socket.

Each lane alternates two 256 KiB buffers across file boundaries and allows
up to eight file syncs in flight. Only a contiguous prefix of synced and
closed files is eligible for ordered journal commits. A successful reply
lists all committed indexes. An unavailable lane before payload handling
can fall back to HTTPS. File errors after authentication stop the upload. After a partial commit the sender must query the
receiver offsets before resuming. Legacy peers, single-bundle completion,
and smaller selections keep using HTTPS bundles.

For HTTPS bundles the limit remains 16 MiB. At most eight file reads are queued per stream,
with a 4 MiB read-ahead budget based on the largest member. Consumed
results leave the queue immediately.

For HTTPS bundles, Linux groups small-file flush submissions for up to 3 ms, 16 files or
1 MiB per connection. The end of a bundle and any queue backpressure
also release waiting files. Each file still gets its own flush. On native
transfers, the receiver can read and decrypt the next block while the
current one is written. A failed write interrupts and drains the reader
before returning either buffer to the pool.

### Storage feedback

After a successful encrypted parallel worker upload for a single file, a Windows
receiver can include an optional boolean `storageBusy` alongside the acknowledged
offset for ranges of at least 32 MiB. It signals a file flush lasting at least
80 ms and at least a third of the worker interval. It discloses no exact timings.
The sender can reduce concurrency for new requests, with a floor of two when
the negotiated maximum exceeds two. It gradually restores capacity on clear
signals. Unknown and missing hints have no effect. The offset, file flush,
journal acknowledgement and restart format are unchanged.
