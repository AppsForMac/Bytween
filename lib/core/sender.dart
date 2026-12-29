import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import 'chunk_queue.dart';
import 'chat.dart';
import 'identity.dart';
import 'tls_transport.dart';
import 'range_worker.dart';
import 'journal.dart';
import 'file_blocks.dart' show fileBlockSize, readFileBlocks, UploadWaits;
import 'models.dart';
import 'verification.dart';
import 'receiver.dart';

const _requestTimeout = Duration(seconds: 55);
const _probeTimeout = Duration(seconds: 5);
const _plainParallelLatency = Duration(milliseconds: 50);

typedef SourceLease = ({File file, Future<void> Function()? close});

HttpClient _client({bool secure = true, SecurityContext? context}) =>
    HttpClient(
        context: secure
            ? context ?? SecurityContext(withTrustedRoots: false)
            : null,
      )
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = const Duration(seconds: 5)
      ..idleTimeout = const Duration(seconds: 15)
      ..autoUncompress = false;

// Separate TCP setup and the TLS handshake for performance diagnostics.
// The phone harness collects durations only, never peer details.
void Function(int tcpUs, int tlsUs)? onTransportReady;
void Function(String route)? onUploadAcknowledged;

// First block, submission and reply are relative to body start. Opening the
// request precedes that clock. Source and consumer waits can include scheduling;
// stream completion does not imply a durable acknowledgement.
void Function(
  int bytes,
  int blocks,
  int firstBytes,
  int firstUs,
  int sentUs,
  int replyUs,
  int openUs,
  int sourceUs,
  int consumerUs,
  int readyFiles,
)?
onUploadTiming;
// Elapsed times only. The opt-in lab callback receives no peer or file data.
void Function(String phase)? onSetupPhase;
void Function(int active, int limit, int waiting)? onRangeClaim;
void Function(bool busy, int limit)? onStorageReply;

Future<ConnectionTask<Socket>> connectMobile(Peer peer, Uri uri) async {
  if (uri.scheme != 'https' ||
      uri.host != peer.host ||
      uri.port != peer.port ||
      !isLocal(peer.host) ||
      !isPin(peer.pin)) {
    throw const HandshakeException('Invalid device address');
  }
  final elapsed = Stopwatch()..start();
  final task = await Socket.startConnect(InternetAddress(peer.host), peer.port);
  return _secureTask(task, peer.host, peer.pin, mobileClock: elapsed);
}

// No caller gets a usable socket until the certificate matches the saved pin.
ConnectionTask<Socket> _secureTask(
  ConnectionTask<Socket> task,
  String host,
  String pin, {
  SecurityContext? context,
  Stopwatch? mobileClock,
  bool traceProbe = false,
  void Function()? mismatch,
}) {
  Socket? active;
  var cancelled = false;
  final connected = task.socket.then<Socket>((socket) async {
    final tcp = mobileClock?.elapsedMicroseconds;
    active = socket;
    try {
      if (cancelled) throw const SocketException('Connection cancelled');
      if (traceProbe) onSetupPhase?.call('probeTcp');
      socket.setOption(SocketOption.tcpNoDelay, true);
      final handshake = SecureSocket.secure(
        socket,
        host: host,
        context: context ?? SecurityContext(withTrustedRoots: false),
        onBadCertificate: (cert) {
          if (digest(cert.der) == pin) return true;
          mismatch?.call();
          return false;
        },
      );
      final tls = await handshake.timeout(
        _probeTimeout,
        onTimeout: () {
          // SecureSocket takes ownership of the underlying TCP descriptor.
          handshake.then((lateSocket) => lateSocket.destroy()).ignore();
          throw TimeoutException('Device handshake timed out');
        },
      );
      active = tls;
      final cert = tls.peerCertificate;
      if (cancelled) throw const SocketException('Connection cancelled');
      if (cert == null || digest(cert.der) != pin) {
        mismatch?.call();
        throw const HandshakeException('Device identity changed');
      }
      if (traceProbe) onSetupPhase?.call('probeTls');
      if (mobileClock != null && tcp != null) {
        onTransportReady?.call(tcp, mobileClock.elapsedMicroseconds - tcp);
      }
      return tls;
    } catch (_) {
      active?.destroy();
      rethrow;
    }
  });
  return ConnectionTask.fromSocket(connected, () {
    if (cancelled) return;
    cancelled = true;
    task.cancel();
    active?.destroy();
  });
}

// A successfully pinned probe may hand its idle connection to the very next
// direct transfer. Never look it up by name or IP. Only the exact, immutable
// Peer returned by the probe can consume the connection, and only once.
final _probed = Expando<({HttpClient client, Timer expiry})>();

void _retain(Peer peer, HttpClient client, Duration timeout) {
  final previous = _probed[peer];
  if (previous != null) {
    previous.expiry.cancel();
    previous.client.close(force: true);
  }
  client.idleTimeout = timeout;
  final expiry = Timer(timeout, () {
    _probed[peer] = null;
    client.close(force: true);
  });
  _probed[peer] = (client: client, expiry: expiry);
}

HttpClient _takeClient(Peer peer, SecureSocket? connected) {
  if (connected != null) return _client();
  final idle = _probed[peer];
  if (idle == null) return _client();
  idle.expiry.cancel();
  final client = idle.client;
  _probed[peer] = null;
  client.idleTimeout = const Duration(seconds: 15);
  return client;
}

Future<Peer> probePeer(String host, int port, {String? pin}) =>
    _probe(host, port, pin: pin);

/// Recheck the live endpoint, including both the certificate and the device
/// response. Only the identical peer can hand over its idle HTTPS session.
/// An invitation, another peer object or a changed address gets a new socket.
Future<Peer> recheckPeer(Peer peer) =>
    _probe(peer.host, peer.port, pin: peer.pin, previous: peer);

Future<Peer> _probe(
  String host,
  int port, {
  String? pin,
  Peer? previous,
}) async {
  if (!isLocal(host) || port < 1 || port > 65535) {
    throw const TransferException('Enter a local IPv4 address and valid port.');
  }
  final reuse =
      previous != null && previous.invite == null && _probed[previous] != null;
  var handedOff = false;
  var identityMismatch = false;
  HttpClient? client;
  ConnectionTask<Socket>? pending;
  try {
    final uri = Uri(
      scheme: 'https',
      host: host,
      port: port,
      path: '/v1/device',
    );
    if (!reuse && pin != null && isPin(pin)) {
      // Overlap the TCP connection with TLS context and HTTP client setup.
      // The first socket is exclusive to this exact read-only probe.
      onSetupPhase?.call('probeStart');
      final raw = await Socket.startConnect(InternetAddress(host), port);
      pending = raw;
      final context = SecurityContext(withTrustedRoots: false);
      pending = _secureTask(
        raw,
        host,
        pin,
        context: context,
        traceProbe: true,
        mismatch: () => identityMismatch = true,
      );
      // Observe failures even if HTTP initialization fails before handoff.
      pending.socket.ignore();
      client = _client(context: context);
      ConnectionTask<Socket>? first = pending;
      client.connectionFactory = (address, proxy, _) async {
        if (proxy != null || address.origin != uri.origin) {
          throw const HandshakeException('Invalid probe connection');
        }
        final dial = first;
        if (dial != null) {
          if (address != uri) {
            throw const HandshakeException('Invalid probe route');
          }
          first = null;
          return dial;
        }
        // An existing HTTP pool can retain this factory for parallel
        // uploads. Each additional socket must prove the same identity.
        return _secureTask(
          await Socket.startConnect(InternetAddress(host), port),
          host,
          pin,
          context: context,
        );
      };
    } else {
      client = reuse ? _takeClient(previous, null) : _client();
    }
    client.badCertificateCallback = (certificate, address, _) {
      if (address != host) return false;
      identityMismatch = pin != null && digest(certificate.der) != pin;
      return !identityMismatch;
    };
    final request = await client.getUrl(uri).timeout(_probeTimeout);
    if (pending != null) {
      pending = null;
      client.connectionFactory = null;
      onSetupPhase?.call('probeReady');
    }
    request.followRedirects = false;
    final response = await request.close().timeout(_probeTimeout);
    final cert = response.certificate;
    final result = await _decode(response);
    if (cert == null ||
        result['pin'] != digest(cert.der) ||
        (pin != null && pin != result['pin'])) {
      throw const TransferException(
        'Device identity changed. Verify it again.',
        403,
      );
    }
    final verified = Peer.fromJson({
      'name': result['name'],
      'pin': result['pin'],
      'host': host,
      'port': port,
    });
    if (pin != null && response.persistentConnection) {
      _retain(verified, client, const Duration(seconds: 2));
      handedOff = true;
    }
    return verified;
  } on Exception catch (error) {
    if (identityMismatch) {
      throw const TransferException(
        'Device identity changed. Verify it again.',
        403,
      );
    }
    // Retry only a stale, read-only probe, never an offer or an upload.
    if (reuse && (error is SocketException || error is HttpException)) {
      return probePeer(host, port, pin: pin);
    }
    if (error is! SocketException && error is! TimeoutException) rethrow;
    throw TransferException(
      'No reply from $host:$port. Check that Receive is on in My QR and that '
      'the address is right. On Windows, open Settings → Network check.',
      503,
    );
  } finally {
    pending?.cancel();
    if (!handedOff) client?.close(force: true);
  }
}

Future<Peer> probeNearbyPeer(Peer primary, Iterable<Peer> alternatives) async {
  final addresses = {
    (primary.host, primary.port),
    for (final peer in alternatives)
      if (peer.pin == primary.pin) (peer.host, peer.port),
  }.take(maxDiscoveryAddresses + 1).toList();
  if (addresses.length == 1) {
    return recheckPeer(primary);
  }

  final result = Completer<Peer>();
  var failures = 0;
  TransferException? identityError;
  for (final (host, port) in addresses) {
    unawaited(
      (host == primary.host && port == primary.port
              ? recheckPeer(primary)
              : probePeer(host, port, pin: primary.pin))
          .then<void>(
            (peer) {
              if (!result.isCompleted) result.complete(peer);
            },
            onError: (Object error, StackTrace stack) {
              if (error is TransferException && error.status == 403) {
                identityError = error;
              }
              if (++failures == addresses.length && !result.isCompleted) {
                result.completeError(identityError ?? error, stack);
              }
            },
          ),
    );
  }
  return result.future;
}

// Only multi-file peers advertising the new minimum can receive these
// smaller ranges. Keep tiny files bundled and legacy range limits intact.
int encryptedWorkerMinimum(
  Map<String, dynamic> offer, {
  required bool mobile,
  required int fileCount,
  required int total,
}) {
  if (mobile &&
      fileCount > 1 &&
      total > maxBundleBytes &&
      offer['batchWorkerTls'] == batchWorkerMinimum) {
    return batchWorkerMinimum;
  }
  return offer['smallWorkerTls'] == true
      ? smallWorkerMinimum
      : compactParallelMinimum;
}

int? _documentFd(SourceLease lease) {
  const prefix = '/proc/self/fd/';
  if (!Platform.isAndroid ||
      lease.close == null ||
      !lease.file.path.startsWith(prefix)) {
    return null;
  }
  final n = int.tryParse(lease.file.path.substring(prefix.length));
  return n != null && n >= 3 ? n : null;
}

class Sender {
  Sender(
    this.journal,
    this.selfName,
    this.identity,
    this.onUpdate, {
    this.onProgress,
    this.parallelism,
    this.bundlePlain = true,
    this.openSource,
  });

  final Journal journal;
  final String Function() selfName;
  final Identity identity;
  final void Function() onUpdate;
  final void Function()? onProgress;
  final int? parallelism;
  final bool bundlePlain;
  final Future<SourceLease> Function(String)? openSource;
  final _running = <String, _Channels>{};

  // A single use on the same sender and job. The job fixes the token,
  // encryption and ID. Recheck all other signed inputs before reuse.
  final _prepared =
      Expando<
        ({Peer peer, String name, List<Entry> entries, Uint8List bytes})
      >();

  /// Byte progress is reported at most about ten times a second; state
  /// changes still call [onUpdate] directly.
  late final _progress = UpdateThrottle(onProgress ?? onUpdate);

  // A known device still has to prove its pin. Only local metadata is
  // prepared concurrently. No offer can be made until both checks pass.
  Future<Job> createVerified(
    Peer target,
    List<String> paths, {
    required bool encrypted,
    Future<FileStat> Function(String)? statSource,
  }) async {
    if (target.invite != null) {
      throw const TransferException('Use pairing for invitations.');
    }
    onSetupPhase?.call('begin');
    final proof = recheckPeer(target);
    if (onSetupPhase != null) {
      proof.then((_) => onSetupPhase?.call('verified')).ignore();
    }
    // Observe early failures even if the local scan fails first.
    proof.ignore();
    final entries = await buildManifest(paths, statSource: statSource);
    onSetupPhase?.call('scanned');
    return create(await proof, entries, encrypted: encrypted);
  }

  Future<Job> create(
    Peer peer,
    List<Entry> entries, {
    required bool encrypted,
    String? id,
    bool receiverConnects = false,
    bool queued = false,
    bool chat = false,
  }) async {
    if (chat && (!encrypted || receiverConnects || peer.invite != null)) {
      throw const TransferException(
        'Chat requires a direct encrypted connection.',
      );
    }
    if (id != null && !isId(id)) {
      throw const FormatException('Invalid transfer ID.');
    }
    final job = Job(
      id: id ?? secret(),
      token: secret(),
      peer: peer,
      entries: entries,
      encrypted: encrypted,
      incoming: false,
      chat: chat,
      receiverConnects: receiverConnects,
      created: DateTime.now(),
      state: queued ? JobState.queued : JobState.waiting,
    );
    final saved = journal.write(job);
    // Only prepare immediate, directly verified offers. The first record
    // save has started, but no request can leave until both saves succeed.
    if (!queued &&
        !receiverConnects &&
        peer.invite == null &&
        _probed[peer] != null &&
        entries.length < 1500) {
      try {
        onSetupPhase?.call('signStart');
        final name = selfName();
        final snapshot = List<Entry>.of(entries, growable: false);
        final bytes = _signedOffer(job, null, name);
        if (bytes.length <= 128 * 1024) {
          _prepared[job] = (
            peer: peer,
            name: name,
            entries: snapshot,
            bytes: bytes,
          );
        }
        onSetupPhase?.call('signReady');
      } on Exception {
        // Preparation is optional. Normal signing still has to succeed in run.
        _prepared[job] = null;
      } finally {
        await saved;
      }
    } else {
      await saved;
    }
    onSetupPhase?.call('created');
    return job;
  }

  /// Only a deliberate verification action calls this. Older receivers can
  /// still show the same code manually from My QR.
  Future<bool> requestVerification(Peer peer) async {
    if (!isLocal(peer.host) ||
        !isPin(peer.pin) ||
        peer.pin == identity.pin ||
        peer.invite != null) {
      return false;
    }
    final channels = _Channels(peer);
    try {
      final nonce = (await channels
          .request(verificationPath, method: 'GET')
          .timeout(_probeTimeout))['challenge'];
      if (nonce is! String || !isId(nonce)) return false;
      final body = identity.encodeSignedOffer(peer.pin, {
        'kind': verificationKind,
        'pin': identity.pin,
        'challenge': nonce,
      });
      final result = await channels
          .request(verificationPath, body: body)
          .timeout(_probeTimeout);
      return result['shown'] == true;
    } on Exception {
      return false;
    } on TypeError {
      return false;
    } finally {
      channels.close();
    }
  }

  // Never retry a message automatically after an ambiguous response.
  Future<Presence> chat(
    Peer peer, {
    required bool away,
    String? text,
    required bool Function() allowed,
  }) async {
    if (!allowed() ||
        !isLocal(peer.host) ||
        !isPin(peer.pin) ||
        (text != null && !validChatText(text))) {
      throw const TransferException('Check the device and message.');
    }
    final channels = _Channels(Peer(peer.name, peer.host, peer.port, peer.pin));
    const path = '/v1/chat';
    try {
      final challenge = (await channels
          .request(path, method: 'GET')
          .timeout(_probeTimeout))['challenge'];
      if (!allowed() || challenge is! String || !isId(challenge)) {
        throw const TransferException('Chat unavailable.');
      }
      final body = identity.encodeSignedOffer(peer.pin, {
        'kind': chatKind,
        'pin': identity.pin,
        'challenge': challenge,
        'away': away,
        'text': ?text,
      });
      final reply = await channels
          .request(path, body: body)
          .timeout(_probeTimeout);
      return switch (reply['presence']) {
        'online' => Presence.online,
        'away' => Presence.away,
        _ => throw const TransferException('Chat unavailable.'),
      };
    } finally {
      channels.close();
    }
  }

  bool isRunning(Job job) => _running.containsKey(job.id);

  Future<void> run(
    Job job, {
    Peer? endpoint,
    SecureSocket? connectedSocket,
    String? connectedInvite,
    bool reconnect = false,
  }) async {
    if (job.incoming || job.state.terminal || isRunning(job)) return;
    if (reconnect &&
        (!job.autoResume ||
            job.receiverConnects ||
            job.state != JobState.interrupted)) {
      return;
    }
    // Discovery can supply a fresh Peer object for the same address. Preserve
    // the exact verified object for the socket lookup, separate from the name
    // and invite stored in the job. Never carry a socket to a changed address.
    var transportPeer = job.peer;
    if (endpoint != null) {
      if (endpoint.pin != job.peer.pin) {
        throw const TransferException(
          'Resume requires the original receiving device.',
        );
      }
      if (endpoint.host != job.peer.host ||
          endpoint.port != job.peer.port ||
          _probed[endpoint] != null) {
        transportPeer = endpoint;
      }
      job.peer = Peer(
        job.peer.name,
        endpoint.host,
        endpoint.port,
        endpoint.pin,
        invite: endpoint.invite,
      );
    }
    if (job.receiverConnects && connectedSocket == null) {
      throw const TransferException(
        'Make a new connection code to resume this transfer.',
      );
    }
    final reuse = connectedSocket == null && _probed[transportPeer] != null;
    final channels = _Channels(transportPeer, connectedSocket: connectedSocket);
    _running[job.id] = channels;
    try {
      job.state = JobState.waiting;
      job.error = null;
      // Prepare the signed offer while the local durable state write is in
      // flight. Never send it before that write succeeds.
      final saved = journal.write(job);
      final Uint8List? envelope;
      try {
        final ready = _prepared[job];
        _prepared[job] = null;
        if (reconnect) {
          envelope = null;
        } else {
          final name = selfName();
          if (ready != null &&
              connectedSocket == null &&
              connectedInvite == null &&
              identical(ready.peer, job.peer) &&
              ready.name == name &&
              _sameEntries(ready.entries, job.entries)) {
            envelope = ready.bytes;
            onSetupPhase?.call('signReuse');
          } else {
            envelope = _signedOffer(job, connectedInvite, name);
          }
        }
        onSetupPhase?.call('signed');
      } finally {
        await saved;
      }
      onUpdate();
      if (channels.paused) return;
      ({int port, String ticket, String key})? plainBatch;
      onSetupPhase?.call('sendingOffer');
      var offer = reconnect
          // A missing checkpoint must not create a new offer automatically.
          ? await channels.request('/v1/status', headers: _credentials(job))
          : await channels.request(
              '/v1/offer',
              body: envelope!,
              timeout: const Duration(seconds: 115),
            );
      // A restarted sender can arrive before the previous TCP streams
      // have drained. Re-read the durable offsets after their owners exit.
      for (var attempt = 0; offer['activeRanges'] == true; attempt++) {
        if (channels.cancelling || channels.paused) return;
        if (attempt >= 32) {
          throw const TransferException('Receiver is saving a chunk', 409);
        }
        await Future<void>.delayed(const Duration(milliseconds: 250));
        offer = await channels.request(
          '/v1/status',
          headers: _credentials(job),
        );
      }
      if (channels.cancelling) return;
      job.state = JobState.values.byName(offer['state'] as String);
      final offsets = List<int>.from(offer['offsets'] as List);
      if (offsets.length != job.entries.length) {
        throw const TransferException(
          'Receiver returned an invalid checkpoint',
        );
      }
      for (var i = 0; i < offsets.length; i++) {
        if (offsets[i] < 0 || offsets[i] > job.entries[i].size) {
          throw const TransferException('Receiver returned an invalid offset');
        }
        job.offsets[i] = offsets[i];
      }
      job.completedChunks.clear();
      if (job.state.terminal) return;
      if (job.state == JobState.paused) {
        job.state = JobState.interrupted;
        throw const TransferException('The receiver paused this transfer.');
      }
      if (job.state != JobState.receiving &&
          job.state != JobState.interrupted) {
        throw const TransferException(
          'The receiver has not approved this transfer.',
        );
      }

      job.autoResume = !job.receiverConnects && !channels.paused;
      job.state = JobState.sending;
      if (job.autoResume) await journal.write(job);
      job.resetTransferMetrics();
      final advertisedLimit = offer['maxChunk'];
      final rangeLimit = advertisedLimit is int
          ? advertisedLimit.clamp(chunkSize, maxTransferRange).toInt()
          : chunkSize;
      final rangeFloor = min(2 * chunkSize, rangeLimit);
      final streamUploads = job.encrypted && offer['streamUploads'] == true;
      final files = [
        for (var i = 0; i < job.entries.length; i++)
          if (!job.entries[i].directory) i,
      ];
      final advertisedParallel = offer['parallelUploads'];
      final canStripe =
          connectedSocket == null &&
          advertisedParallel is int &&
          advertisedParallel >= 2;
      final limit =
          (Platform.isLinux ||
                  (Platform.isAndroid && Platform.numberOfProcessors >= 2)) &&
              hasRangeWorkers &&
              offer['rangeWorker'] == 1 &&
              job.encrypted &&
              job.entries.length == 1 &&
              job.total >= parallelFileMinimum
          ? wideParallelUploads
          : maxParallelUploads;
      final concurrency = min(
        parallelism ?? limit,
        connectedSocket != null
            ? 1
            : canStripe
            ? advertisedParallel.clamp(2, limit)
            : offer['parallelFiles'] == true
            ? 2
            : 1,
      );
      final remainingFiles = files
          .where((index) => job.offsets[index] < job.entries[index].size)
          .toList();
      if (concurrency > 1) {
        // Start larger files sooner so the second lane has work to overlap.
        files.sort(
          (a, b) => (job.entries[b].size - job.offsets[b]).compareTo(
            job.entries[a].size - job.offsets[a],
          ),
        );
      }
      // A single file can divide one checkpoint across authenticated sockets.
      final compactAndroid =
          Platform.isAndroid && job.encrypted && job.total <= compactChunkSize;
      // Prefer the existing verified HTTPS pool on phones. Explicit lane
      // counts also allow the portable path to be exercised on loopback.
      final shortHttps =
          job.shortRanges &&
          (Platform.isAndroid || parallelism != null) &&
          canStripe &&
          concurrency > 1 &&
          offer['shortParallelTls'] == shortChunkSize;
      var workers =
          !shortHttps &&
          hasRangeWorkers &&
          offer['rangeWorker'] == 1 &&
          canStripe &&
          (!compactAndroid ||
              (files.length == 1 && job.total >= smallWorkerMinimum));
      final workerMinimum = job.encrypted
          ? encryptedWorkerMinimum(
              offer,
              mobile: Platform.isAndroid,
              fileCount: files.length,
              total: job.total,
            )
          : compactParallelMinimum;
      final bundles = <List<int>>[];
      // Receivers that advertise plainBundles take bundles for plaintext jobs
      // too; they travel over TLS and save a request and hash per file.
      final bundleFiles = offer['bundleFiles'];
      final bundleLimit = bundleFiles is int
          ? bundleFiles.clamp(2, maxBundleFilesAdvertised).toInt()
          : maxBundleFiles;
      if (offer['bundleUploads'] == true &&
          (job.encrypted || (bundlePlain && offer['plainBundles'] == true))) {
        final small = [
          for (final i in files)
            if (job.offsets[i] == 0 &&
                job.entries[i].size > 0 &&
                job.entries[i].size <= maxBundleFileBytes &&
                (!workers ||
                    job.entries[i].size < workerMinimum ||
                    (Platform.isAndroid && job.encrypted)))
              i,
        ];
        if (small.length >= max(8, concurrency * 2)) {
          // A small selection that fits one buffered upload can use the
          // established connection without negotiating more TLS sessions.
          final oneBundle =
              ((compactAndroid || reuse) &&
                  job.encrypted &&
                  job.total <= maxBundleFileBytes) &&
              small.length == remainingFiles.length &&
              small.length <= bundleLimit;
          final fileLimit = min(
            bundleLimit,
            oneBundle
                ? small.length
                : max(2, (small.length + concurrency - 1) ~/ concurrency),
          );
          var bundle = <int>[];
          var bytes = 0;
          for (final index in small) {
            final size = job.entries[index].size;
            if (bundle.length == fileLimit || bytes + size > maxBundleBytes) {
              if (bundle.length > 1) bundles.add(bundle);
              bundle = [];
              bytes = 0;
            }
            bundle.add(index);
            bytes += size;
          }
          if (bundle.length > 1) bundles.add(bundle);
          final bundled = bundles.expand((items) => items).toSet();
          files.removeWhere(bundled.contains);
        }
      }
      final finishInBundle =
          job.encrypted &&
          offer['finishBundle'] == true &&
          bundles.length == 1 &&
          bundles.single.length == remainingFiles.length;
      var bundleFinished = false;
      final work = files.iterator;
      final bundleWork = bundles.iterator;
      final stopwatch = Stopwatch()..start();
      var lastJournal = 0;
      Future<void>? pendingJournal;
      // A batch may complete thousands of files per second. Only the
      // final job state needs an immediate full-screen update.
      Future<void> checkpointProgress({bool fileDone = false}) async {
        final now = stopwatch.elapsedMilliseconds;
        if (pendingJournal == null && now - lastJournal >= 1000) {
          lastJournal = now;
          pendingJournal = journal.write(job);
          try {
            await pendingJournal;
          } finally {
            pendingJournal = null;
          }
        }
        if (fileDone && onProgress == null) {
          onUpdate();
        } else {
          _progress();
        }
      }

      onUpdate();

      final workerPlain = workers && !job.encrypted;
      final storage = StorageWindow(concurrency);
      Future<void> sendRange(
        int index,
        File source,
        int offset,
        int end, {
        int? documentFd,
        bool stream = false,
        bool parallel = false,
        String? hash,
        Uint8List? bytes,
      }) async {
        final length = end - offset;
        final rangeHeaders = {
          'x-index': '$index',
          'x-offset': '$offset',
          'x-length': '$length',
        };
        var queued = 0;
        final waits = job.encrypted && onUploadTiming != null
            ? UploadWaits()
            : null;
        final upload = (
          length: length,
          data:
              (bytes == null
                      ? _fileBlocks(source, offset, end, waits)
                      : _bufferBlocks(bytes))
                  .map((block) {
                    queued += block.length;
                    if (job.addTransferBytes(index, block.length)) _progress();
                    return block;
                  }),
        );
        final Map<String, dynamic> result;
        try {
          if (workers &&
              (!source.path.startsWith('/proc/') ||
                  (job.encrypted &&
                      documentFd != null &&
                      hasDocumentWorkers)) &&
              (parallel ||
                  (job.entries[index].size >= workerMinimum &&
                      !stream &&
                      length <= maxTransferRange))) {
            final parts = offer['splitWorkerTls'] == 1 && concurrency >= 4
                ? rangeParts(job, length, parallel: parallel)
                : 1;
            final reply = await channels.request(
              '/v1/worker',
              headers: {
                ..._credentials(job),
                ...rangeHeaders,
                'x-striped': parallel ? '1' : '0',
                if (parts > 1) 'x-bytween-parts': '$parts',
              },
              worker: (response) async {
                final lanes = readLanes(response.headers, parts);
                if (channels.stopping) return false;
                if (lanes == null) {
                  onWorkerFailure?.call('noEndpoints');
                  return false;
                }
                final worker = await RangeGroup.open(
                  file: source,
                  documentFd: documentFd,
                  host: job.peer.host,
                  offset: offset,
                  length: length,
                  encrypted: job.encrypted,
                  peer: job.peer,
                  parts: parts,
                  targets: lanes,
                );
                if (worker == null) {
                  onWorkerFailure?.call('localOpen');
                  return false;
                }
                final sent = await worker.finish(() => channels.stopping, (n) {
                  queued += n;
                  if (job.addTransferBytes(index, n)) _progress();
                });
                if (sent && parallel && job.encrypted && !channels.stopping) {
                  storage.payloadSent(end);
                }
                return sent;
              },
            );
            // A fallback must count as an active payload again. The queue
            // also clears this marker if the control request throws.
            if (parallel) storage.replySettled(end);
            if (reply['unavailable'] == true && !channels.stopping) {
              onWorkerFailure?.call(
                workerFallbackCause(reply['deadline'], reply['deadlinePhase']),
              );
              workers = false;
              job.removeTransferBytes(index, queued);
              queued = 0;
              if (!job.encrypted &&
                  parallel &&
                  job.entries[index].size < parallelFileMinimum) {
                throw const TransferException('Bulk connection unavailable');
              }
              return await sendRange(
                index,
                source,
                offset,
                end,
                parallel: parallel,
                hash: job.encrypted
                    ? null
                    : await _hashRange(source.path, offset, end),
              );
            }
            result = reply;
          } else if (job.encrypted) {
            result = await channels.request(
              parallel
                  ? '/v1/parallel'
                  : stream
                  ? '/v1/stream'
                  : '/v1/chunk',
              headers: {..._credentials(job), ...rangeHeaders},
              upload: upload,
              waits: waits,
            );
          } else if (plainBatch case final setup?) {
            final proof = plaintextChunkProof(
              setup.key,
              setup.ticket,
              index,
              offset,
              length,
              hash!,
            );
            result = await channels.request(
              parallel ? '/v1/plain-parallel' : '/v1/plain-range',
              upload: upload,
              plainPort: setup.port,
              headers: {
                ...rangeHeaders,
                'x-bytween-id': job.id,
                'x-upload-ticket': setup.ticket,
                'x-sha256': hash,
                'x-chunk-proof': base64Url.encode(proof.bytes),
              },
            );
          } else {
            final permit = await channels.request(
              '/v1/permit',
              headers: {
                ..._credentials(job),
                ...rangeHeaders,
                'x-sha256': hash!,
              },
            );
            result = await channels.request(
              '/v1/plain',
              upload: upload,
              plainPort: permit['port'] as int,
              headers: {'x-bytween-permit': permit['permit'] as String},
            );
          }
        } finally {
          job.removeTransferBytes(index, queued);
        }
        if (result['offset'] != end) {
          throw const TransferException(
            'Receiver returned an invalid acknowledgement',
          );
        }
        if (parallel && job.encrypted && result['storageBusy'] is bool) {
          final busy = result['storageBusy'] as bool;
          storage.observe(busy);
          onStorageReply?.call(busy, storage.limit);
        }
        if (shortHttps && parallel) onUploadAcknowledged?.call('short');
        if (parallel) {
          job.recordChunk(index, end);
        } else {
          job.offsets[index] = end;
        }
        await checkpointProgress(
          fileDone: job.offsets[index] == job.entries[index].size,
        );
      }

      Future<void> sendBundle(List<int> indexes) async {
        final queued = <int, int>{};
        final length = indexes.fold<int>(
          0,
          (sum, i) => sum + job.entries[i].size,
        );
        final headers = {
          ..._credentials(job),
          'x-file-indexes': indexes.join(','),
        };
        void clearProgress() {
          for (final entry in queued.entries) {
            job.removeTransferBytes(entry.key, entry.value);
          }
          queued.clear();
        }

        Future<Map<String, dynamic>> portableBundle() async {
          final waits = onUploadTiming == null ? null : UploadWaits();
          var streaming = false;
          Future<Uint8List> load(int index) async {
            final entry = job.entries[index];
            final lease = await _open(entry.source!);
            final Uint8List bytes;
            try {
              bytes = await _readSmallSource(entry, lease.file);
            } finally {
              await lease.close?.call();
            }
            if (waits != null && !streaming) waits.readyFiles++;
            return bytes;
          }

          // Overlap the first bounded read window with HTTPS setup. This is
          // after approval and native selection. Only the request's stream
          // may publish progress or hand bytes to the transport.
          // Keep queued reads bounded even with four 16 MiB photo bundles.
          // Release each completed future instead of retaining its payload.
          final largest = indexes.map((i) => job.entries[i].size).reduce(max);
          // Start mobile bundle writes at the same boundary as Android
          // range reads. A larger file goes straight to TLS on its own.
          final blockSize = Platform.isIOS || Platform.isAndroid
              ? mobileUploadBlockSize
              : uploadBlockSize;
          // On iOS keep one extra read in flight while the socket drains.
          // Keep the prefetch budget independent of Android's output size.
          final readBudget = Platform.isIOS
              ? mobileUploadBlockSize
              : uploadBlockSize;
          final readAhead = (4 * readBudget ~/ largest).clamp(
            Platform.isIOS ? 2 : 1,
            Platform.isIOS ? 4 : 8,
          );
          final reads = <Future<Uint8List>>[];
          var nextRead = 0;
          void fillWindow(int i) {
            while (nextRead < indexes.length && nextRead < i + readAhead) {
              final read = load(indexes[nextRead++]);
              read.ignore();
              reads.add(read);
            }
          }

          Stream<List<int>> payload() async* {
            streaming = true;
            final block = BytesBuilder(copy: false);
            var blockFiles = <int, int>{};
            for (var i = 0; i < indexes.length; i++) {
              if (channels.stopping) {
                throw const TransferException('Transfer stopped');
              }
              fillWindow(i);
              waits?.source.start();
              final bytes = await reads.first;
              reads.removeAt(0);
              waits?.source.stop();
              block.add(bytes);
              blockFiles[indexes[i]] = bytes.length;
              if (block.length >= blockSize || i == indexes.length - 1) {
                for (final MapEntry(:key, :value) in blockFiles.entries) {
                  queued.update(
                    key,
                    (count) => count + value,
                    ifAbsent: () => value,
                  );
                  if (job.addTransferBytes(key, value)) _progress();
                }
                blockFiles = {};
                final data = block.takeBytes();
                waits?.consumer.start();
                yield data;
                waits?.consumer.stop();
              }
            }
          }

          try {
            fillWindow(0);
            return await channels.request(
              '/v1/bundle',
              headers: {...headers, if (finishInBundle) 'x-finish-bundle': '1'},
              upload: (length: length, data: payload()),
              waits: waits,
            );
          } finally {
            // Also drain if opening the request fails before it subscribes.
            await Future.wait(
              reads.map((read) => read.then<void>((_) {}, onError: (_) {})),
            );
          }
        }

        Future<Map<String, dynamic>> nativeBundle() async {
          final leases = <SourceLease>[];
          try {
            final sources = <Map<String, Object>>[];
            for (final i in indexes) {
              if (channels.stopping) {
                throw const TransferException('Transfer stopped');
              }
              final entry = job.entries[i];
              final lease = await _open(entry.source!);
              leases.add(lease);
              final path = lease.file.absolute.path;
              // Only the app's own document lease can supply a descriptor.
              final fd =
                  Platform.isAndroid &&
                      lease.close != null &&
                      path.startsWith('/proc/self/fd/')
                  ? int.tryParse(path.substring('/proc/self/fd/'.length))
                  : null;
              if (path.startsWith('/proc/') && (fd == null || fd < 3)) {
                return {'unavailable': true};
              }
              sources.add({
                if (fd == null) 'path': path else 'fd': fd,
                'modified': entry.modified!,
                'size': entry.size,
              });
            }
            return await channels.request(
              '/v1/worker-bundle',
              headers: headers,
              worker: (response) async {
                final lane = readLanes(response.headers, 1)?.single;
                if (lane == null || channels.stopping) return false;
                final worker = RangeWorker.open(
                  files: sources,
                  host: job.peer.host,
                  ticket: lane.ticket,
                  port: lane.port,
                  offset: 0,
                  length: length,
                  encrypted: true,
                  peer: job.peer,
                );
                if (worker == null) return false;
                var cursor = 0;
                return worker.finish(() => channels.stopping, (n) {
                  while (n > 0) {
                    final i = indexes[cursor];
                    final prior = queued[i] ?? 0;
                    final count = min(n, job.entries[i].size - prior);
                    queued[i] = prior + count;
                    if (job.addTransferBytes(i, count)) _progress();
                    if (queued[i] == job.entries[i].size) cursor++;
                    n -= count;
                  }
                });
              },
            );
          } finally {
            await Future.wait([
              for (final lease in leases)
                if (lease.close != null) lease.close!(),
            ]);
          }
        }

        final Map<String, dynamic> result;
        var native = false;
        try {
          final attempt =
              job.encrypted &&
              connectedSocket == null &&
              !finishInBundle &&
              hasBundleWorkers &&
              offer['bundleWorkerTls'] == 1 &&
              indexes.length <= maxBundleFiles &&
              job.total >=
                  (Platform.isAndroid ? maxBundleBytes : smallWorkerMinimum) &&
              indexes.every((i) => job.entries[i].modified != null);
          final reply = attempt ? await nativeBundle() : null;
          if (reply != null && reply['unavailable'] != true) {
            result = reply;
            native = true;
          } else {
            clearProgress();
            if (channels.stopping) {
              throw const TransferException('Transfer stopped');
            }
            result = await portableBundle();
          }
        } finally {
          clearProgress();
        }
        final saved = result['completed'];
        if (saved is! List || saved.length != indexes.length) {
          throw const TransferException(
            'Receiver returned an invalid file bundle',
          );
        }
        for (var i = 0; i < indexes.length; i++) {
          if (saved[i] != indexes[i]) {
            throw const TransferException(
              'Receiver returned an invalid file bundle',
            );
          }
        }
        for (final index in indexes) {
          job.offsets[index] = job.entries[index].size;
        }
        onUploadAcknowledged?.call(native ? 'workerBundle' : 'bundle');
        bundleFinished =
            finishInBundle && result['state'] == JobState.complete.name;
        if (!bundleFinished) await checkpointProgress(fileDone: true);
      }

      Future<void> sendLane() async {
        var rangeSize = compactAndroid
            ? min(compactChunkSize, rangeLimit)
            : chunkSize;
        try {
          while (!channels.stopping && work.moveNext()) {
            final i = work.current;
            final entry = job.entries[i];
            final lease = await _open(entry.source!);
            final source = lease.file;
            try {
              await _validateSource(entry, source);
              if (job.offsets[i] == entry.size) continue;
              final bulkFile = workers && entry.size >= workerMinimum;
              final stream =
                  !bulkFile &&
                  streamUploads &&
                  entry.size >= streamUploadMinimum;
              if (bulkFile) rangeSize = rangeLimit;
              ({int end, Future<String?> digest})? nextHash;
              try {
                while (job.offsets[i] < entry.size && !channels.stopping) {
                  final offset = job.offsets[i];
                  final remaining = entry.size - offset;
                  final end = stream
                      ? entry.size
                      : nextHash?.end ?? offset + min(rangeSize, remaining);
                  final length = end - offset;
                  final started = stopwatch.elapsedMilliseconds;
                  String? hash;
                  Uint8List? bytes;
                  if (!job.encrypted &&
                      !(bulkFile && workers) &&
                      nextHash == null &&
                      length <= _inlineHashBytes) {
                    final small = await _readSmallRange(source, offset, end);
                    bytes = small.bytes;
                    hash = small.hash;
                    if (channels.stopping) return;
                  } else if (!job.encrypted && !(bulkFile && workers)) {
                    hash =
                        await nextHash?.digest ??
                        await _hashRange(source.path, offset, end);
                    nextHash = null;
                    if (channels.stopping) return;
                    if (end < entry.size &&
                        (rangeSize != chunkSize || rangeLimit == chunkSize)) {
                      final nextEnd = min(end + rangeSize, entry.size);
                      // Use the first range to tune the size. Subsequent hashes
                      // can run while the current range gets its permit and sends.
                      nextHash = (
                        end: nextEnd,
                        digest: _hashRange(source.path, end, nextEnd)
                            .then<String?>(
                              (hash) => hash,
                              onError: (Object _) => null,
                            ),
                      );
                    }
                  }
                  await sendRange(
                    i,
                    source,
                    offset,
                    end,
                    stream: stream,
                    documentFd: _documentFd(lease),
                    hash: hash,
                    bytes: bytes,
                  );
                  final now = stopwatch.elapsedMilliseconds;
                  if (!stream && !bulkFile && end < entry.size) {
                    final nextSize = length * 1000 ~/ max(1, now - started);
                    rangeSize = nextSize.clamp(rangeFloor, rangeLimit);
                  }
                }
              } finally {
                // A pause can happen while a hash worker still has a source open.
                await nextHash?.digest;
              }
              if (!channels.stopping) await _validateSource(entry, source);
            } finally {
              await lease.close?.call();
            }
          }
          while (!channels.stopping && bundleWork.moveNext()) {
            await sendBundle(bundleWork.current);
          }
        } catch (_) {
          channels.failed = true;
          channels.abortUploads();
          rethrow;
        }
      }

      final stripeMinimum = shortHttps
          ? smallWorkerMinimum
          : workerPlain
          ? compactParallelMinimum
          : job.compactRanges && offer['compactParallelTls'] == compactChunkSize
          ? compactParallelMinimum
          : job.encrypted && offer['dualRangeTls'] == true
          ? dualRangeMinimum
          : job.encrypted && offer['mediumParallelTls'] == true
          ? mediumParallelMinimum
          : parallelFileMinimum;
      final stripe =
          remainingFiles.length == 1 &&
              canStripe &&
              concurrency > 1 &&
              job.entries[remainingFiles.single].size >= stripeMinimum
          ? remainingFiles.single
          : null;
      final staged = stripe == null
          ? const []
          : (offer['chunks'] as Map<String, dynamic>?)?['$stripe'] as List? ??
                const [];
      // Permit reuse pays back the setup request when there are multiple files.
      final plainRanges =
          !job.encrypted &&
          remainingFiles.length > 1 &&
          offer['plainRanges'] == true;
      var stripePlain = false;
      if (!job.encrypted && (stripe != null || plainRanges)) {
        final latency = Stopwatch()..start();
        final setup = await channels.request(
          '/v1/plain-setup',
          headers: _credentials(job),
        );
        stripePlain =
            stripe != null &&
            (workerPlain ||
                parallelism != null ||
                staged.isNotEmpty ||
                latency.elapsed >= _plainParallelLatency);
        if (plainRanges || stripePlain) {
          final ticket = setup['ticket'];
          final key = setup['key'];
          final port = setup['port'];
          if (ticket is! String ||
              !isId(ticket) ||
              key is! String ||
              !isId(key) ||
              port is! int ||
              port < 1 ||
              port > 65535) {
            throw const TransferException(
              'Receiver returned an invalid plaintext session',
            );
          }
          plainBatch = (port: port, ticket: ticket, key: key);
        }
      }
      if (stripe != null && (job.encrypted || stripePlain)) {
        final entry = job.entries[stripe];
        final lease = await _open(entry.source!);
        final source = lease.file;
        try {
          await _validateSource(entry, source);
          for (final value in staged) {
            if (value is! int ||
                value <= job.offsets[stripe] ||
                value > entry.size ||
                job.nextParallelChunkEnd(stripe, value - 1) != value) {
              throw const TransferException(
                'Receiver returned an invalid chunk checkpoint',
              );
            }
            job.recordChunk(stripe, value);
          }
          await ChunkQueue(job, stripe).drain(
            concurrency,
            () => channels.stopping,
            (start, end) async {
              try {
                final prepared = job.encrypted || workers
                    ? null
                    : await _readVerifiedChunk(source.path, start, end);
                if (channels.stopping) return;
                await sendRange(
                  stripe,
                  source,
                  start,
                  end,
                  parallel: true,
                  documentFd: _documentFd(lease),
                  hash:
                      prepared?.hash ??
                      (!job.encrypted && !workers
                          ? await _hashRange(source.path, start, end)
                          : null),
                  bytes: prepared?.bytes,
                );
              } catch (_) {
                channels.failed = true;
                channels.abortUploads();
                rethrow;
              }
            },
            storage: storage,
            onClaim: (active, limit) =>
                onRangeClaim?.call(active, limit, storage.waiting),
          );
          if (!channels.stopping) await _validateSource(entry, source);
        } finally {
          await lease.close?.call();
        }
      } else {
        await Future.wait([
          for (
            var i = 0;
            i < min(concurrency, files.length + bundles.length);
            i++
          )
            sendLane(),
        ]);
      }
      if (bundleFinished) {
        job.state = JobState.complete;
        return;
      }
      if (channels.paused) return;
      final finalState = await channels.request(
        '/v1/finish',
        headers: _credentials(job),
      );
      if (finalState['state'] != JobState.complete.name) {
        throw const TransferException(
          'Receiver did not confirm the completed transfer',
        );
      }
      job.state = JobState.complete;
    } catch (error) {
      // An interrupted upload may be a cancellation initiated by the other
      // user. Check status without re-offering the transfer or sending bytes.
      var stoppedByReceiver = false;
      if (!channels.paused && job.state == JobState.sending) {
        try {
          final status = await channels
              .request(
                '/v1/status',
                headers: _credentials(job),
                timeout: const Duration(seconds: 2),
              )
              .timeout(const Duration(seconds: 3));
          stoppedByReceiver = status['state'] == JobState.cancelled.name;
        } catch (_) {
          // Offline peers can only be queried on the next reconnect.
        }
      }
      if (channels.cancelling || stoppedByReceiver) {
        job.state = JobState.cancelled;
        job.error = null;
      } else {
        job.state = channels.paused ? JobState.paused : JobState.interrupted;
        job.error = channels.paused ? null : userError(error);
        job.autoResume =
            job.autoResume && !channels.paused && _retryable(error);
      }
    } finally {
      if (job.state.terminal || channels.paused) job.autoResume = false;
      job.resetTransferMetrics();
      if (channels.paused &&
          job.state != JobState.complete &&
          (!job.state.terminal || channels.cancelling)) {
        try {
          if (connectedSocket != null && channels.cancelling) {
            final remote = await _cancelRemote(
              job,
              channels,
            ).timeout(const Duration(seconds: 5));
            channels.cancelledRemotely = true;
            if (remote == JobState.complete) job.state = JobState.complete;
          } else if (!channels.cancelling) {
            await channels.request(
              '/v1/suspend',
              headers: _credentials(job),
              timeout: const Duration(seconds: 2),
            );
          }
        } catch (_) {
          // The receiver can resume at its last durable checkpoint.
        }
        if (channels.cancelling && job.state != JobState.complete) {
          job.state = JobState.cancelled;
        } else if (!job.state.terminal) {
          job.state = JobState.paused;
        }
      }
      if (job.state == JobState.complete) job.cancelNoticePending = false;
      // A new job still submits its own signed offer and requires approval.
      // Keep only direct, pinned Android sessions for the identical peer.
      if (Platform.isAndroid &&
          job.encrypted &&
          job.state == JobState.complete &&
          !channels.paused &&
          !channels.cancelling &&
          !job.receiverConnects &&
          connectedSocket == null &&
          transportPeer.invite == null &&
          job.peer.invite == null) {
        _retain(transportPeer, channels._tls, const Duration(seconds: 18));
      } else {
        channels.close();
      }
      try {
        await journal.write(job);
      } finally {
        _running.remove(job.id);
        channels.settled.complete();
        onUpdate();
      }
    }
  }

  // Entry fields are final, but callers can replace or reorder list items.
  static bool _sameEntries(List<Entry> before, List<Entry> now) {
    if (before.length != now.length) return false;
    for (var i = 0; i < before.length; i++) {
      if (!identical(before[i], now[i])) return false;
    }
    return true;
  }

  Uint8List _signedOffer(Job job, String? connectedInvite, String name) {
    final body = <String, dynamic>{
      'id': job.id,
      'token': job.token,
      'name': name,
      'pin': identity.pin,
      'encrypted': job.encrypted,
      if (job.chat) 'kind': chatFileKind,
      'invite': ?(connectedInvite ?? job.peer.invite),
      'entries': job.entries.map((entry) => entry.toJson()).toList(),
    };
    return identity.encodeSignedOffer(job.peer.pin, body);
  }

  Future<SourceLease> _open(String path) async =>
      await openSource?.call(path) ?? (file: File(path), close: null);

  void pause(Job job) {
    final channels = _running[job.id];
    if (channels == null) return;
    job.autoResume = false;
    channels.paused = true;
    if (job.state == JobState.waiting) {
      channels.close();
    } else {
      channels.abortUploads();
    }
  }

  final _notifying = <String>{};

  Future<void> cancel(Job job) async {
    if (job.state.terminal) return;
    final running = _running[job.id];
    final notify = !job.receiverConnects && job.state != JobState.queued;
    if (running != null) {
      running.cancelling = true;
      pause(job);
    }
    // Seal the local job before waiting for the network, even when offline.
    job.autoResume = false;
    job.state = JobState.cancelled;
    job.cancelNoticePending = notify;
    job.error = null;
    job.resetTransferMetrics();
    onUpdate();
    await journal.write(job);
    if (running != null) await running.settled.future;
    if (job.state == JobState.complete) return;
    if (notify) {
      await deliverCancellation(job);
    } else if (job.receiverConnects && running?.cancelledRemotely != true) {
      job.error = 'The connection closed. Cancel the remaining copy on the receiving device.';
      await journal.write(job);
      onUpdate();
    }
  }

  /// Only send a cancellation notice, never an offer or file content.
  Future<void> deliverCancellation(Job job, {Peer? endpoint}) async {
    if (!job.cancelNoticePending ||
        !job.state.isCancelled ||
        job.incoming ||
        job.receiverConnects ||
        isRunning(job) ||
        (endpoint != null && endpoint.pin != job.peer.pin) ||
        !_notifying.add(job.id)) {
      return;
    }
    final channels = _Channels(endpoint ?? job.peer);
    final oldError = job.error;
    try {
      try {
        final remote = await _cancelRemote(
          job,
          channels,
        ).timeout(const Duration(seconds: 5));
        job.cancelNoticePending = false;
        if (remote != null) job.error = null;
        if (remote == JobState.complete) {
          job.state = JobState.complete;
          for (final (index, entry) in job.entries.indexed) {
            job.offsets[index] = entry.size;
          }
        }
      } catch (error) {
        if (error is TransferException && error.status == 404) {
          job.cancelNoticePending = false;
          job.error = null;
        } else {
          job.error = 'Cancelled here. Waiting to notify the receiver.';
          if (job.error == oldError) return;
        }
      }
      await journal.write(job);
      onUpdate();
    } finally {
      channels.close();
      _notifying.remove(job.id);
    }
  }

  Future<JobState?> _cancelRemote(Job job, _Channels channels) async {
    {
      final status = await channels.request(
        '/v1/status',
        headers: _credentials(job),
      );
      if (status['keepCompletedOnCancel'] != true) {
        await channels.request('/v1/suspend', headers: _credentials(job));
        job.error = 'The receiver uses an older version. Manage its copy on that device.';
        return null;
      }
    }
    final result = await channels.request(
      '/v1/cancel',
      headers: {
        ..._credentials(job),
        // Preserve completed files on older receivers.
        'x-bytween-keep-completed': 'true',
      },
    );
    return result['state'] == JobState.complete.name
        ? JobState.complete
        : JobState.cancelled;
  }

  Map<String, String> _credentials(Job job) => {
    'x-bytween-id': job.id,
    'x-bytween-token': job.token,
  };
}

bool _retryable(Object error) => switch (error) {
  SocketException() || HttpException() || TimeoutException() => true,
  TransferException(status: 408 || 429) => true,
  TransferException(status: 409, message: final reason) =>
    reason == 'Receiver is saving a chunk' ||
        reason == 'Checkpoint changed. Resume to continue.' ||
        reason == 'Invalid or completed parallel chunk',
  _ => false,
};

Future<void> _validateSource(Entry entry, File source) async {
  final stat = await source.stat();
  if (stat.type != FileSystemEntityType.file ||
      stat.size != entry.size ||
      stat.modified.millisecondsSinceEpoch != entry.modified) {
    throw const TransferException(
      'A source file has moved or changed. Start a new transfer.',
    );
  }
}

Future<String> _hashRange(String path, int start, int end) =>
    Isolate.run(() async {
      final hash = await crypto.sha256
          .bind(File(path).openRead(start, end))
          .single;
      return hash.toString();
    });

Future<({Uint8List bytes, String hash})> _readVerifiedChunk(
  String path,
  int start,
  int end,
) => Isolate.run(() async {
  final handle = await File(path).open();
  try {
    final length = end - start;
    await handle.setPosition(start);
    final bytes = await handle.read(length);
    if (bytes.length != length) {
      throw const TransferException('The source file changed during transfer.');
    }
    return (bytes: bytes, hash: digest(bytes));
  } finally {
    await handle.close();
  }
});

Stream<Uint8List> _bufferBlocks(Uint8List bytes) async* {
  for (var start = 0; start < bytes.length; start += uploadBlockSize) {
    yield Uint8List.sublistView(
      bytes,
      start,
      min(start + uploadBlockSize, bytes.length),
    );
  }
}

/// Size of each disk read for an upload. Large reads keep the TLS filter and
/// the socket busy with few event-loop turns; 64 KiB reads cap a single
/// connection at well under half of what it can carry.
const uploadBlockSize = fileBlockSize;
const mobileUploadBlockSize = 256 * 1024;

/// Ranges up to this size in plaintext mode are read once and hashed on the
/// calling isolate instead of being read twice through a short-lived worker.
const _inlineHashBytes = 256 * 1024;

Stream<Uint8List> _fileBlocks(
  File source,
  int start,
  int end,
  UploadWaits? waits,
) => readFileBlocks(
  source,
  start,
  end,
  // Start feeding TLS before a full MiB has crossed Android's storage bridge.
  waits: waits,
  blockSize: Platform.isAndroid ? mobileUploadBlockSize : fileBlockSize,
  changed: () =>
      const TransferException('The source file changed during transfer.'),
);

/// Reads a whole small source file for a bundle and checks that it is still
/// the file that was offered.
Future<Uint8List> _readSmallSource(Entry entry, File source) async {
  final handle = await source.open();
  try {
    final bytes = await _readFully(handle, entry.size);
    if (bytes.length != entry.size) {
      throw const TransferException(
        'A source file has moved or changed. Start a new transfer.',
      );
    }
    // One check after the read covers a change before or during it.
    await _validateSource(entry, source);
    return bytes;
  } finally {
    await handle.close();
  }
}

/// Reads up to [length] bytes, looping over short reads (pipes, FUSE and
/// network files may return less than asked before the end of the file).
Future<Uint8List> _readFully(RandomAccessFile handle, int length) async {
  if (length == 0) return Uint8List(0);
  final first = await handle.read(length);
  if (first.length == length || first.isEmpty) return first;
  final bytes = Uint8List(length)..setRange(0, first.length, first);
  var filled = first.length;
  while (filled < length) {
    final read = await handle.readInto(bytes, filled, length);
    if (read == 0) return Uint8List.sublistView(bytes, 0, filled);
    filled += read;
  }
  return bytes;
}

/// Reads a small range once and hashes it on this isolate.
Future<({Uint8List bytes, String hash})> _readSmallRange(
  File source,
  int start,
  int end,
) async {
  final handle = await source.open();
  try {
    if (start > 0) await handle.setPosition(start);
    final bytes = await _readFully(handle, end - start);
    if (bytes.length != end - start) {
      throw const TransferException('The source file changed during transfer.');
    }
    return (bytes: bytes, hash: digest(bytes));
  } finally {
    await handle.close();
  }
}

class _Channels {
  _Channels(this.peer, {SecureSocket? connectedSocket})
    : _tls = _takeClient(peer, connectedSocket) {
    _tls.badCertificateCallback = (certificate, address, _) =>
        address == peer.host && digest(certificate.der) == peer.pin;
    if (Platform.isAndroid && connectedSocket == null) {
      _tls.connectionFactory = (uri, _, _) => connectMobile(peer, uri);
    }
    if (hasSystemTls && connectedSocket == null) {
      _pinnedTransport = true;
      _tls.connectionFactory = (uri, _, _) => connectPinned(peer, uri);
    }
    if (connectedSocket != null) {
      var used = false;
      _tls
        ..maxConnectionsPerHost = 1
        ..idleTimeout = const Duration(minutes: 2)
        ..connectionFactory = (_, _, _) async {
          if (used) {
            throw const TransferException(
              'The code connection closed. Make a new code to resume.',
            );
          }
          used = true;
          return ConnectionTask.fromSocket(
            Future.value(connectedSocket),
            connectedSocket.destroy,
          );
        };
    }
  }

  final Peer peer;
  final HttpClient _tls;
  bool _pinnedTransport = false;
  HttpClient? _plain;
  final _activeUploads = <HttpClientRequest>{};
  final settled = Completer<void>();
  bool cancelling = false;
  bool cancelledRemotely = false;
  bool paused = false;
  bool failed = false;
  bool get stopping => paused || failed;

  void abortUploads() {
    for (final request in _activeUploads) {
      request.abort();
    }
  }

  Future<Map<String, dynamic>> request(
    String path, {
    String method = 'POST',
    Map<String, String> headers = const {},
    List<int> body = const [],
    ({int length, Stream<List<int>> data})? upload,
    int? plainPort,
    UploadWaits? waits,
    Future<bool> Function(HttpClientResponse)? worker,
    Duration timeout = _requestTimeout,
  }) async {
    final isPlain = plainPort != null;
    final client = isPlain ? (_plain ??= _client(secure: false)) : _tls;
    if (isPlain && (plainPort < 1 || plainPort > 65535)) {
      throw const TransferException('Invalid bulk transfer address');
    }
    final uri = Uri(
      scheme: isPlain ? 'http' : 'https',
      host: peer.host,
      port: plainPort ?? peer.port,
      path: path,
    );
    final observe = waits == null ? null : onUploadTiming;
    final clock = observe == null ? null : (Stopwatch()..start());
    final request = await client.openUrl(method, uri).timeout(timeout);
    final openUs = clock?.elapsedMicroseconds ?? 0;
    request.followRedirects = false;
    headers.forEach(request.headers.set);
    if (upload != null && Platform.isAndroid) request.bufferOutput = false;
    request.contentLength = upload?.length ?? body.length;
    final HttpClientResponse response;
    clock?.reset();
    var blocks = 0, firstBytes = 0, firstUs = 0, sentUs = 0;
    if (upload == null) {
      if (body.isNotEmpty) request.add(body);
      response = await request.close().timeout(timeout);
    } else {
      _activeUploads.add(request);
      // An aborted request can finish before the body stream has unwound.
      unawaited(request.done.then<void>((_) {}, onError: (Object _) {}));
      final lastProgress = Stopwatch()..start();
      final idle = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (lastProgress.elapsed >= timeout) {
          timer.cancel();
          request.abort(TimeoutException('No upload progress', timeout));
        }
      });

      try {
        if (stopping) {
          request.abort();
          throw const TransferException('Transfer stopped');
        }
        await request.addStream(
          upload.data.map((block) {
            lastProgress.reset();
            if (clock != null && ++blocks == 1) {
              firstBytes = block.length;
              firstUs = clock.elapsedMicroseconds;
            }
            return block;
          }),
        );
        sentUs = clock?.elapsedMicroseconds ?? 0;
        idle.cancel();
        response = await request.close().timeout(timeout);
      } finally {
        idle.cancel();
        _activeUploads.remove(request);
      }
    }
    if (!isPlain &&
        !_pinnedTransport &&
        (response.certificate == null ||
            digest(response.certificate!.der) != peer.pin)) {
      throw const TransferException(
        'The receiving device identity could not be verified.',
        403,
      );
    }
    if (worker != null && response.statusCode == 200) {
      final sent = await worker(response);
      final result = await _decode(response);
      if (!sent && result['unavailable'] != true) {
        throw const TransferException('Bulk transfer failed.');
      }
      return result;
    }
    if (observe != null) {
      final reply = await _decode(response);
      observe(
        upload!.length,
        blocks,
        firstBytes,
        firstUs,
        sentUs,
        clock!.elapsedMicroseconds,
        openUs,
        waits!.source.elapsedMicroseconds,
        waits.consumer.elapsedMicroseconds,
        waits.readyFiles,
      );
      return reply;
    }
    return _decode(response);
  }

  void close() {
    _tls.close(force: true);
    _plain?.close(force: true);
  }
}

Future<Map<String, dynamic>> _decode(HttpClientResponse response) async {
  final bytes = <int>[];
  await for (final chunk in response.timeout(const Duration(seconds: 20))) {
    if (bytes.length + chunk.length > maxControlBytes) {
      throw const TransferException('Receiver response is too large.');
    }
    bytes.addAll(chunk);
  }
  final status = response.statusCode;
  final result = bytes.isEmpty
      ? <String, dynamic>{}
      : jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  if (status != 200) {
    throw TransferException(
      result['error'] as String? ?? 'Receiver returned HTTP $status.',
      status,
    );
  }
  return result;
}

String userError(Object e) => switch (e) {
  TransferException() => e.message,
  FormatException() => e.message,
  HandshakeException() =>
    'Device identity could not be verified. Check the device code.',
  SocketException() => 'Device is unreachable. Check that Receive is on in My QR, or use Add device → Add by address with its Wi-Fi address and port.',
  TimeoutException() =>
    'The connection timed out. Check both devices and try again.',
  FileSystemException() =>
    'File access failed. Check storage and source permissions.',
  _ => 'The action could not be completed. Try again.',
};
