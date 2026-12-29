import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import 'bundle_writes.dart';
import 'chat.dart';
import 'identity.dart';
import 'tls_transport.dart';
import 'writeback.dart';
import 'range_worker.dart';
import 'journal.dart';
import 'models.dart';
import 'verification.dart';
import 'peer_diagnostics.dart';

/// Optional local durations only. Report after the decision so observing
/// the request never delays the prompt or counts time waiting for a person.
void Function(int readUs, int verifyUs, int prepareUs)? onOfferTiming;

/// Optional local observer for native bundle checkpoint latency. Durations
/// include queueing, and may overlap other bundles or unfinished writes.
void Function(
  int files,
  int batches,
  int journalUs,
  int tailUs,
  int snapshots,
  int refreshed,
)?
onBundleCheckpoint;

// Optional HTTPS diagnostics. Count files that became durable while their
// prefix was waiting for a journal write, without exposing any file names.
void Function(int files, int batches, int added, int journalUs, int tailUs)?
onHttpsBundleCheckpoint;

/// Local diagnostic only. No device paths or identities.
void Function(int bytes, int mode, int elapsedUs)? onRangePreparation;

// Desktop diagnostics use the native monotonic clock to compare the
// actual flush call with writes on other threads.
int Function()? rangeClockMicros;

/// Timings of one successful single-file range. Parallel ranges overlap.
/// The worker interval includes negotiation, network I/O and native writes.
void Function(
  int parts,
  int bytes,
  int workerUs,
  int flushUs,
  int journalUs,
  int initialBytes,
  int startedUs,
  int flushGroup,
  int offset,
  int syncStart,
  int syncEnd,
)?
onRangeCheckpoint;

// Monotonic origin shared by this isolate's overlapping range traces.
final _rangeTimeline = Stopwatch()..start();

const maxBundleFileBytes = 2 * 1024 * 1024;
const maxBundleBytes = 16 * 1024 * 1024;
const maxBundleFiles = 32;

/// Files per bundle that this receiver accepts. Senders use it only when the
/// receiver advertises `bundleFiles`; older receivers get [maxBundleFiles].
const maxBundleFilesAdvertised = 256;

/// Bundle file handles that may wait for their flush at the same time.
int get _bundleFlushWindow => Platform.isLinux
    ? 32
    : Platform.isIOS
    ? 4
    : 16;

/// Requests in flight that read a body before the caller is authenticated
/// (offers): at most this many per
/// address, and in total. The rest of the 16 request slots stay free for
/// transfers, so slow or repeated control requests cannot block them.
const maxControlRequestsPerHost = 6;
const maxControlRequests = 10;

/// Total time allowed to receive a control request body. Each chunk must also
/// arrive within 20 s. Tests may shorten it.
Duration controlBodyDeadline = const Duration(seconds: 20);

class TransferException implements Exception {
  const TransferException(this.message, [this.status = 400]);
  final String message;
  final int status;
  @override
  String toString() => message;
}

class ReceiveOffer {
  ReceiveOffer(this.job);
  final Job job;
  final _decision = Completer<bool>();
  final _settled = Completer<void>();
  bool _explicitlyDeclined = false;
  bool get explicitlyDeclined => _explicitlyDeclined;
  void expire() {
    if (!_decision.isCompleted) _decision.complete(false);
  }

  void decide(bool accepted) {
    if (_decision.isCompleted) return;
    _explicitlyDeclined = !accepted;
    _decision.complete(accepted);
  }

  /// Completes once the offer is accepted, declined or timed out.
  Future<void> get settled => _settled.future;
  bool get decided => _decision.isCompleted;
  bool get isSettled => _settled.isCompleted;
}

typedef _Permit = ({
  String job,
  int index,
  int offset,
  int length,
  String hash,
  DateTime expires,
});

class _ConnectedSession {
  _ConnectedSession(this.pinPrefix, this.invite);

  final String pinPrefix;
  final ({String token, DateTime expires})? invite;
  String? jobId;
}

class Receiver {
  Receiver({
    required this.identity,
    required this.journal,
    required List<Job> jobs,
    required this.deviceName,
    required this.allowPlain,
    required this.onUpdate,
    this.onProgress,
    required this.onOffer,
    this.prepareCopy,
    bool Function(String)? diagnosticPeerAllowed,
  }) : jobs = {for (final job in jobs.where((j) => j.incoming)) job.id: job},
       _diagnostics = PeerDiagnosticsServer(
         identity,
         diagnosticPeerAllowed ?? (_) => false,
       );

  final Identity identity;
  final Journal journal;
  final Map<String, Job> jobs;
  final String Function() deviceName;
  final bool Function() allowPlain;
  final void Function() onUpdate;
  final void Function()? onProgress;
  final void Function(ReceiveOffer?) onOffer;
  // A public Android copy must never block or fail the network acknowledgement.
  final Future<void> Function()? Function(Job)? prepareCopy;
  bool acceptTransfers = true;
  ChatInbox? chat;

  // A user-initiated comparison only displays our existing public code.
  // It cannot mark a device as trusted, accept an offer or start a chat.
  final _comparisons = LocalChallenges();
  Timer? _noticeTimer;
  final _noticeClock = Stopwatch();
  String? _noticeHost;
  String? get verificationHost => _noticeHost;

  void dismissVerification() {
    _noticeTimer?.cancel();
    if (_noticeHost == null) return;
    _noticeHost = null;
    onUpdate();
  }

  Future<Map<String, Object?>> _compareDevice(
    HttpRequest request,
    String host,
  ) async {
    // Global cooldown also covers a sender rotating identities.
    if (_noticeHost != null ||
        (_noticeClock.isRunning &&
            _noticeClock.elapsed < const Duration(seconds: 30))) {
      throw const TransferException('Comparison already requested.', 429);
    }
    if (request.method == 'GET') {
      return {'challenge': _comparisons.challenge(host)};
    }
    if (request.method != 'POST') {
      throw const TransferException('Unknown request', 404);
    }
    final envelope = jsonDecode(
      utf8.decode(await readControlBody(request, 8192)),
    ) as Map<String, dynamic>;
    final body = envelope['offer'] as Map<String, dynamic>;
    final pin = body['pin'] as String;
    if (!acceptTransfers ||
        _noticeHost != null ||
        body['kind'] != verificationKind ||
        !isPin(pin) ||
        pin == identity.pin ||
        !_comparisons.consume(host, body['challenge']) ||
        !Identity.verify(
          envelope['certificate'] as String,
          envelope['signature'] as String,
          identity.pin,
          body,
          from: host,
        )) {
      throw const TransferException('Comparison unavailable.', 403);
    }
    _comparisons.reset();
    _noticeClock
      ..reset()
      ..start();
    _noticeHost = host;
    _noticeTimer = Timer(const Duration(seconds: 45), dismissVerification);
    onUpdate();
    return {'shown': true};
  }

  /// Called when an accepted offer used this device's own QR invite, so the
  /// sender scanned our screen and can be saved on this side as well.
  void Function(Peer peer)? onInvitePaired;
  final PeerDiagnosticsServer _diagnostics;
  final _permits = <String, _Permit>{};
  final _plainSessions = <String, ({String ticket, String key})>{};
  final _busy = <String>{};
  final _rangeFlushes = RangeFlushes();
  final _uploads = <String, Map<(int, int?), _FileUpload>>{};
  final _deadlines = <String, Timer>{};
  final _connected = <HttpServer>{};
  final _hashes = _HashPool();
  late final _progress = UpdateThrottle(onProgress ?? onUpdate);
  int _inflight = 0;
  final _controlByHost = <String, int>{};
  int _controlRequests = 0;
  HttpServer? _secure;
  SystemTlsServer? _listener;
  HttpServer? _plain;
  // v3 shell: several offers can wait for review at once.
  final _pending = <String, ReceiveOffer>{};
  static const maxPendingOffers = 4;
  ({String token, DateTime expires})? _invite;

  int? get port => _secure?.port;
  int? get plainPort => _plain?.port;
  bool get _active => _secure != null || _connected.isNotEmpty;

  Future<void> start({int port = defaultPort, String host = '0.0.0.0'}) async {
    if (_secure != null) return;
    if (hasSystemTls) {
      _listener = SystemTlsServer(
        await ServerSocket.bind(host, port),
        identity,
      );
      _secure = HttpServer.listenOn(_listener!);
    } else {
      _secure = await HttpServer.bindSecure(
        host,
        port,
        identity.context,
        shared: false,
      );
    }
    try {
      if (allowPlain()) _plain = await HttpServer.bind(host, 0, shared: false);
    } catch (_) {
      await stop();
      rethrow;
    }
    for (final server in [_secure!, ?_plain]) {
      server.idleTimeout = const Duration(seconds: 20);
      server.listen(
        (request) => unawaited(_respond(request, plain: server == _plain)),
      );
    }
  }

  // The receiving computer opened this TCP connection. TLS and the normal
  // signed offer still authenticate each peer in its application-level role.
  Future<void> receiveConnected(
    SecureSocket socket, {
    required String senderPinPrefix,
    ({String token, DateTime expires})? invite,
  }) async {
    final session = _ConnectedSession(senderPinPrefix, invite);
    final source = _ConnectedSocket(socket);
    final server = HttpServer.listenOn(source)
      ..idleTimeout = const Duration(minutes: 2);
    _connected.add(server);
    server.listen(
      (request) =>
          unawaited(_respond(request, plain: false, connected: session)),
    );
    try {
      // A peer half-close need not complete the local socket's write future.
      // Let the HTTP server account for the socket until its reader closes.
      await Future<void>.delayed(Duration.zero);
      while (server.connectionsInfo().total > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    } finally {
      _connected.remove(server);
      await server.close(force: true);
      await source.close();
    }
  }

  Future<void> stop() async {
    chat?.reset();
    _comparisons.reset();
    dismissVerification();
    for (final offer in _pending.values.toList()) {
      offer.expire();
    }
    _invite = null;
    _permits.clear();
    _plainSessions.clear();
    for (final timer in _deadlines.values) {
      timer.cancel();
    }
    _deadlines.clear();
    final servers = [_secure, _plain, ..._connected];
    _secure = null;
    _plain = null;
    for (final server in servers) {
      await server?.close(force: true);
    }
    await _listener?.close();
    _listener = null;
    final uploads = _uploads.values.expand((files) => files.values).toList();
    for (final upload in uploads) {
      upload.interrupt();
    }
    await Future.wait(uploads.map((upload) => upload.finished.future));
    _hashes.close();
    _progress.cancel();
    for (final job in jobs.values.toList()) {
      if (job.state == JobState.receiving && !_busy.contains(job.id)) {
        await _exclusive(job, () => _interrupted(job));
      }
    }
  }

  ({String value, DateTime expires}) invite(String host) {
    final token = secret();
    final expires = DateTime.now().add(const Duration(minutes: 2));
    _invite = (token: token, expires: expires);
    return (
      value: Peer(
        deviceName(),
        host,
        port!,
        identity.pin,
        invite: token,
      ).qr(expires),
      expires: expires,
    );
  }

  Future<void> _respond(
    HttpRequest request, {
    required bool plain,
    _ConnectedSession? connected,
  }) async {
    final response = request.response;
    // A killed sender can close the control stream while another range
    // is still writing. Handle an early asynchronous socket error too.
    response.done.ignore();
    _inflight++;
    String? control;
    // The control slot bounds unauthenticated body reads. An offer frees it
    // once its body is in, so offers waiting up to 90 s for the user do not
    // block other devices.
    void releaseControl() {
      final host = control;
      if (host == null) return;
      control = null;
      _controlRequests--;
      final left = _controlByHost[host]! - 1;
      if (left == 0) {
        _controlByHost.remove(host);
      } else {
        _controlByHost[host] = left;
      }
    }

    try {
      if (_inflight > 16) {
        throw const TransferException('Receiver is busy. Try again.', 429);
      }
      final address = request.connectionInfo?.remoteAddress.address;
      if (address == null || !isLocal(address)) {
        throw const TransferException('Local network only', 403);
      }
      if (!plain && _isControl(request)) {
        final count = _controlByHost[address] ?? 0;
        if (count >= maxControlRequestsPerHost ||
            _controlRequests >= maxControlRequests) {
          throw const TransferException('Receiver is busy. Try again.', 429);
        }
        _controlByHost[address] = count + 1;
        _controlRequests++;
        control = address;
        // Only offers wait long after their body (up to 90 s for the user),
        // and pending offers have their own cap. Other control requests
        // keep the slot, which also bounds the work they start.
        if (request.uri.path == '/v1/offer') {
          _bodyRead[request] = releaseControl;
        }
      }
      if (_diagnostics.handles(request.uri.path)) {
        if (plain || connected != null) {
          throw const TransferException('Unknown request.', 404);
        }
        await _diagnostics.respond(request, address);
        return;
      }
      if (request.uri.path == '/v1/worker' ||
          request.uri.path == '/v1/worker-bundle') {
        // A whitespace prefix sends the ticket headers before the data
        // connection opens. Only a completed journal write returns an offset.
        try {
          final reply = await _route(request, address, plain, connected);
          response.write(jsonEncode(reply));
        } catch (error) {
          if (response.headers.value('x-bytween-lane') == null) rethrow;
          try {
            response.write(jsonEncode({'error': 'Range did not finish'}));
          } catch (_) {
            // The peer closed an already-started response.
          }
        }
        return;
      }
      final result = await _route(request, address, plain, connected);
      response.headers.contentType = ContentType.json;
      // A complete control reply needs no chunk framing or trailing write.
      final payload = utf8.encode(jsonEncode(result));
      response.contentLength = payload.length;
      response.add(payload);
    } on TransferException catch (error) {
      response.statusCode = error.status;
      response.headers.contentType = ContentType.json;
      response.write(jsonEncode({'error': error.message}));
    } on FormatException {
      response.statusCode = HttpStatus.badRequest;
    } on TypeError {
      response.statusCode = HttpStatus.badRequest;
    } on TimeoutException {
      response.statusCode = HttpStatus.requestTimeout;
    } on FileSystemException {
      response.statusCode = 507;
      response.headers.contentType = ContentType.json;
      response.write(
        jsonEncode({
          'error': 'Could not save to the receiving device. Check storage.',
        }),
      );
    } catch (_) {
      response.statusCode = HttpStatus.internalServerError;
    } finally {
      _inflight--;
      releaseControl();
      try {
        await response.close();
      } catch (_) {
        // The sender can reconnect and query the durable checkpoint.
      }
    }
  }

  /// Whether [request] reads a body before its sender is authenticated.
  static bool _isControl(HttpRequest request) {
    if (request.method != 'POST') return false;
    final path = request.uri.path;
    return path == '/v1/offer' ||
        path == '/v1/chat' ||
        path == verificationPath;
  }

  Future<Map<String, Object?>> _route(
    HttpRequest request,
    String host,
    bool plain,
    _ConnectedSession? connected,
  ) async {
    final path = request.uri.path;
    if (path == verificationPath) {
      if (plain || connected != null || !acceptTransfers) {
        throw const TransferException('Comparison unavailable.', 403);
      }
      return _compareDevice(request, host);
    }
    if (path == '/v1/chat') {
      final inbox = chat;
      if (plain || connected != null || !acceptTransfers || inbox == null) {
        throw const TransferException('Chat unavailable', 403);
      }
      if (request.method == 'GET') {
        return {'challenge': inbox.challenge(host)};
      }
      if (request.method == 'POST') {
        final body = await readControlBody(request, 32 * 1024);
        final state = inbox.receive(host, readChatEnvelope(body));
        if (state == null) {
          throw const TransferException('Chat unavailable', 403);
        }
        return {'presence': state.name};
      }
      throw const TransferException('Unknown request', 404);
    }
    if (path == '/v1/device' && request.method == 'GET' && !plain) {
      return {'name': deviceName(), 'pin': identity.pin};
    }
    if (request.method != 'POST') {
      throw const TransferException('Unknown request', 404);
    }
    if (!acceptTransfers && connected == null) {
      throw const TransferException('Receive is off on this device.', 403);
    }
    if (plain) {
      if (!allowPlain()) {
        throw const TransferException('Receiver requires encryption', 403);
      }
      if (path == '/v1/plain-parallel' || path == '/v1/plain-range') {
        return _plainSessionUpload(
          request,
          parallel: path == '/v1/plain-parallel',
        );
      }
      if (path != '/v1/plain') {
        throw const TransferException('Unknown request', 404);
      }
      final permit = _permits.remove(request.headers.value('x-bytween-permit'));
      if (permit == null || permit.expires.isBefore(DateTime.now())) {
        throw const TransferException('Upload authorization expired', 403);
      }
      final job = jobs[permit.job]!;
      return _upload(
        request,
        job,
        permit.index,
        permit.offset,
        permit.length,
        hash: permit.hash,
      );
    }
    if (path == '/v1/plain' ||
        path == '/v1/plain-parallel' ||
        path == '/v1/plain-range') {
      throw const TransferException('Wrong transport', 400);
    }
    if (path == '/v1/offer') {
      final clock = onOfferTiming == null ? null : (Stopwatch()..start());
      final envelope = await _json(request);
      return _offer(envelope, host, connected: connected, clock: clock);
    }
    final id = request.headers.value('x-bytween-id');
    final token = request.headers.value('x-bytween-token');
    final pending = _pending[id];
    final job =
        jobs[id] ??
        ((path == '/v1/status' || path == '/v1/cancel') && pending?.job.id == id
            ? pending?.job
            : null);
    if (job == null ||
        token == null ||
        digestText(token) != job.token ||
        (connected != null &&
            (!job.encrypted ||
                !job.peer.pin.startsWith(connected.pinPrefix) ||
                (connected.invite != null && connected.jobId != id)))) {
      throw const TransferException('Transfer was not found', 404);
    }
    if (path == '/v1/status') return _status(job);
    if (path == '/v1/suspend') {
      await _exclusive(job, () => _interrupted(job), interruptUploads: true);
      return _status(job);
    }
    if (path == '/v1/cancel') {
      final policy = request.headers.value('x-bytween-keep-completed');
      if (policy != null && policy != 'true' && policy != 'false') {
        throw const TransferException('Invalid cancellation choice');
      }
      if (identical(pending?.job, job)) {
        pending!.expire();
        await pending._settled.future;
      }
      // A sender may stop the data, but only the recipient can discard
      // completed files. Ignore legacy senders' deletion preference.
      await cancel(job, fromSender: true);
      return _status(job);
    }
    if (path == '/v1/finish') return _exclusive(job, () => _finish(job));
    // Plaintext jobs may bundle small files too; the bundle travels over TLS,
    // which costs little for small files and saves a request per file.
    if (path == '/v1/worker-bundle') {
      if (!job.encrypted || connected != null || !hasBundleWorkers) {
        throw const TransferException('Unsupported bundle transport', 400);
      }
      return _uploadBundle(request, job, workerHost: host);
    }
    if (path == '/v1/bundle') {
      final finish =
          job.encrypted && request.headers.value('x-finish-bundle') == '1';
      final result = await _uploadBundle(request, job);
      if (!finish) return result;
      // The upload lock has been released. Recheck completion, pause and
      // cancellation under the same exclusive lock as a normal finish.
      final status = await _exclusive(job, () => _finish(job));
      return {...result, 'state': status['state']};
    }
    final index = int.tryParse(request.headers.value('x-index') ?? '') ?? -1;
    final offset = int.tryParse(request.headers.value('x-offset') ?? '') ?? -1;
    final length = int.tryParse(request.headers.value('x-length') ?? '') ?? -1;
    if (path == '/v1/worker' &&
        connected == null &&
        hasRangeWorkers &&
        (job.encrypted || allowPlain()) &&
        request.contentLength == 0) {
      return _upload(
        request,
        job,
        index,
        offset,
        length,
        parallel: request.headers.value('x-striped') == '1',
        workerHost: host,
      );
    }
    if (path == '/v1/chunk' && job.encrypted) {
      return _upload(request, job, index, offset, length);
    }
    if (path == '/v1/stream' && job.encrypted) {
      return _upload(request, job, index, offset, length, streaming: true);
    }
    if (path == '/v1/parallel' && job.encrypted && connected == null) {
      return _upload(request, job, index, offset, length, parallel: true);
    }
    if (path == '/v1/plain-setup' &&
        !job.encrypted &&
        allowPlain() &&
        !job.state.terminal &&
        job.state != JobState.paused) {
      final session = _plainSessions[job.id] = (
        ticket: secret(),
        key: secret(),
      );
      return {'ticket': session.ticket, 'key': session.key, 'port': plainPort};
    }
    if (path == '/v1/permit' && !job.encrypted && allowPlain()) {
      _validateRange(job, index, offset, length);
      final hash = request.headers.value('x-sha256') ?? '';
      if (!isPin(hash)) throw const TransferException('Invalid chunk digest');
      _permits.removeWhere(
        (_, permit) => permit.expires.isBefore(DateTime.now()),
      );
      if (_permits.length >= 64) {
        throw const TransferException('Too many pending uploads', 429);
      }
      final permit = secret();
      _permits[permit] = (
        job: job.id,
        index: index,
        offset: offset,
        length: length,
        hash: hash,
        expires: DateTime.now().add(const Duration(seconds: 30)),
      );
      return {'permit': permit, 'port': plainPort};
    }
    throw const TransferException('Transfer mode does not match', 403);
  }

  Future<Map<String, Object?>> _plainSessionUpload(
    HttpRequest request, {
    required bool parallel,
  }) {
    final headers = request.headers;
    final id = headers.value('x-bytween-id');
    final job = jobs[id];
    final session = _plainSessions[id];
    final ticket = headers.value('x-upload-ticket');
    final index = int.tryParse(headers.value('x-index') ?? '') ?? -1;
    final offset = int.tryParse(headers.value('x-offset') ?? '') ?? -1;
    final length = int.tryParse(headers.value('x-length') ?? '') ?? -1;
    final hash = headers.value('x-sha256') ?? '';
    final proof = headers.value('x-chunk-proof') ?? '';
    if (job == null ||
        job.encrypted ||
        session == null ||
        ticket != session.ticket ||
        !isPin(hash) ||
        proof.length != 44 ||
        crypto.Digest(base64Url.decode(proof)) !=
            plaintextChunkProof(
              session.key,
              session.ticket,
              index,
              offset,
              length,
              hash,
            )) {
      throw const TransferException(
        'Invalid plaintext chunk authorization',
        403,
      );
    }
    return _upload(
      request,
      job,
      index,
      offset,
      length,
      parallel: parallel,
      hash: hash,
    );
  }

  Future<Map<String, Object?>> _offer(
    Map<String, dynamic> envelope,
    String host, {
    _ConnectedSession? connected,
    Stopwatch? clock,
  }) async {
    final read = clock?.elapsedMicroseconds ?? 0;
    final body = envelope['offer'] as Map<String, dynamic>;
    final id = body['id'] as String;
    final token = body['token'] as String;
    final name = body['name'] as String;
    final pin = body['pin'] as String;
    final encrypted = body['encrypted'] as bool;
    final inChat = body['kind'] == chatFileKind;
    if (inChat &&
        (!encrypted ||
            connected != null ||
            body['invite'] != null ||
            chat?.allowed(pin) != true)) {
      throw const TransferException('Chat unavailable', 403);
    }
    if ((!inChat && body['kind'] != null && body['kind'] != 'files') ||
        body['sharedPull'] == true) {
      throw const TransferException('Only file transfers are supported.');
    }
    final invite = body['invite'] as String?;
    if (!isId(id) ||
        !isId(token) ||
        name.trim().isEmpty ||
        name.length > 80 ||
        !isPin(pin)) {
      throw const TransferException('Invalid transfer offer');
    }
    if (!Identity.verify(
      envelope['certificate'] as String,
      envelope['signature'] as String,
      identity.pin,
      body,
      from: host,
    )) {
      throw const TransferException(
        'Sender identity could not be verified',
        403,
      );
    }
    final verified = clock?.elapsedMicroseconds ?? 0;
    if (connected != null &&
        (!encrypted || !pin.startsWith(connected.pinPrefix))) {
      throw const TransferException(
        'This offer does not match the phone’s connection code.',
        403,
      );
    }
    if (connected?.invite case final ticket?) {
      if (invite != ticket.token ||
          (connected!.jobId != null && connected.jobId != id) ||
          (connected.jobId == null &&
              !ticket.expires.isAfter(DateTime.now()))) {
        throw const TransferException(
          'Pairing QR expired or did not match.',
          403,
        );
      }
    }
    final previous = jobs[id];
    if (previous != null) {
      if (previous.token != digestText(token) || previous.peer.pin != pin) {
        throw const TransferException('Transfer was not found', 404);
      }
      if (previous.encrypted != encrypted || previous.chat != inChat) {
        throw const TransferException('Transfer type changed.', 409);
      }
      connected?.jobId = id;
      return _status(previous);
    }
    if ((_pending.containsKey(id) || _pending.length >= maxPendingOffers)) {
      throw const TransferException('Receiver is reviewing another offer', 409);
    }
    if (!encrypted && !allowPlain()) {
      throw const TransferException('Receiver requires encryption', 403);
    }
    final currentInvite = _invite;
    if (connected?.invite == null &&
        invite != null &&
        (currentInvite == null ||
            currentInvite.expires.isBefore(DateTime.now()) ||
            invite != currentInvite.token)) {
      throw const TransferException(
        'Pairing code expired. Scan a new code.',
        403,
      );
    }
    final values = body['entries'] as List;
    if (values.isEmpty || values.length > maxEntries) {
      throw const FormatException('Invalid batch size');
    }
    final entries = values
        .map((e) => Entry.fromJson(e as Map<String, dynamic>))
        .toList();
    Entry.validate(entries);
    final job = Job(
      id: id,
      token: digestText(token),
      peer: Peer(name, host, defaultPort, pin),
      entries: entries,
      encrypted: encrypted,
      incoming: true,
      chat: inChat,
      receiverConnects: connected != null,
      created: DateTime.now(),
      state: JobState.waiting,
    );
    final offer = ReceiveOffer(job);
    _pending[id] = offer;
    clock?.stop();
    onOffer(offer);
    try {
      final accepted = await offer._decision.future.timeout(
        const Duration(seconds: 90),
        onTimeout: () {
          offer.expire();
          return false;
        },
      );
      final observe = onOfferTiming;
      if (clock != null && observe != null) {
        Zone.current.runGuarded(
          () => observe(
            read,
            verified - read,
            clock.elapsedMicroseconds - verified,
          ),
        );
      }
      return await _recordOffer(
        job,
        accepted,
        invite: invite,
        connected: connected,
      );
    } finally {
      _pending.remove(id);
      offer._settled.complete();
      onOffer(null);
    }
  }

  Future<Map<String, Object?>> _recordOffer(
    Job job,
    bool accepted, {
    String? invite,
    _ConnectedSession? connected,
    bool Function()? stillAllowed,
  }) async {
    job.state = accepted ? JobState.receiving : JobState.declined;
    if (accepted) {
      await journal.selectDestination(job);
      await _stage(job);
      if (invite != null && _invite?.token == invite) {
        _invite = null;
        onInvitePaired?.call(job.peer);
      }
    }
    await journal.write(job);
    if (stillAllowed?.call() == false) {
      await journal.remove(job);
      await journal.partial(job).delete(recursive: true);
      throw const TransferException(
        'This file request expired. Request the file again.',
        403,
      );
    }
    jobs[job.id] = job;
    if (accepted) connected?.jobId = job.id;
    if (accepted) _watch(job);
    onUpdate();
    return _status(job);
  }

  Future<void> _stage(Job job) async {
    final folder = journal.partial(job);
    if (job.localBatch != null) {
      if (await FileSystemEntity.type(folder.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw const TransferException('Save folder already exists.', 409);
      }
      await folder.create();
    } else {
      if (await folder.exists()) await folder.delete(recursive: true);
      await folder.create(recursive: true);
    }
    try {
      for (final entry in job.entries) {
        final path = safePath(folder.path, entry.path);
        if (entry.directory) {
          if (await FileSystemEntity.type(path, followLinks: false) !=
              FileSystemEntityType.notFound) {
            throw const TransferException(
              'Two folder names conflict on the receiving device.',
              409,
            );
          }
          await Directory(path).create();
        } else if (entry.size == 0) {
          await File(path).create(exclusive: true);
        } else if (hasRangeWorkers &&
            job.encrypted &&
            job.entries.length == 1) {
          final bytes = newRangeBytes(entry.size);
          if (bytes > 0) {
            final observe = onRangePreparation;
            final clock = observe == null ? null : (Stopwatch()..start());
            final mode = await sizeNewRangeFile(
              File(path).absolute.path,
              bytes,
            );
            if (observe != null) {
              Zone.current.runGuarded(
                () => observe(bytes, mode, clock!.elapsedMicroseconds),
              );
            }
          }
        }
      }
    } catch (_) {
      await folder.delete(recursive: true);
      rethrow;
    }
  }

  int _uploadLimit(Job job) =>
      Platform.isLinux &&
          hasRangeWorkers &&
          job.encrypted &&
          job.entries.length == 1 &&
          job.total >= parallelFileMinimum
      ? wideParallelUploads
      : maxParallelUploads;

  Map<String, Object?> _status(Job job) => {
    'state': _cancelling.contains(job.id) || job.state == JobState.cancelledKept
        ? JobState.cancelled.name
        : job.state.name,
    'keepCompletedOnCancel': true,
    if (_uploads.containsKey(job.id)) 'activeRanges': true,
    'offsets': job.offsets,
    'maxChunk': maxTransferRange,
    'parallelFiles': true,
    'streamUploads': true,
    'bundleUploads': true,
    if (job.encrypted && hasBundleWorkers) 'bundleWorkerTls': 1,
    if (job.encrypted) 'finishBundle': true,
    'bundleFiles': maxBundleFilesAdvertised,
    'plainBundles': true,
    'plainRanges': true,
    'parallelUploads': _uploadLimit(job),
    if (job.encrypted && hasRangeWorkers) 'splitWorkerTls': 1,
    'mediumParallelTls': true,
    if (job.encrypted) 'dualRangeTls': true,
    if (job.encrypted && hasRangeWorkers) 'smallWorkerTls': true,
    if (job.encrypted && hasRangeWorkers && job.entries.length > 1)
      'batchWorkerTls': batchWorkerMinimum,
    if (hasRangeWorkers && (job.encrypted || allowPlain())) 'rangeWorker': 1,
    if (job.shortRanges) 'shortParallelTls': shortChunkSize,
    if (job.compactRanges) 'compactParallelTls': compactChunkSize,
    if (job.completedChunks.isNotEmpty)
      'chunks': {
        for (final entry in job.completedChunks.entries)
          '${entry.key}': entry.value.toList(),
      },
  };

  Future<T> _exclusive<T>(
    Job job,
    Future<T> Function() action, {
    bool interruptUploads = false,
  }) async {
    final active = _uploads[job.id];
    if ((active != null && !interruptUploads) || !_busy.add(job.id)) {
      throw const TransferException('Receiver is saving a chunk', 409);
    }
    try {
      if (active != null) {
        final uploads = active.values.toList();
        for (final upload in uploads) {
          upload.interrupt();
        }
        await Future.wait(uploads.map((upload) => upload.finished.future));
      }
      return await action();
    } finally {
      _busy.remove(job.id);
    }
  }

  Future<T> _exclusiveFile<T>(
    Job job,
    int index,
    int? chunkEnd,
    Future<T> Function(_FileUpload) action, {
    Set<int>? bundle,
  }) async {
    final key = (index, chunkEnd);
    final current = _uploads[job.id];
    if (_busy.contains(job.id) ||
        (current != null &&
            (current.length >= _uploadLimit(job) ||
                current.containsKey(key) ||
                current.entries.any(
                  (active) =>
                      active.value.bundle?.contains(index) == true ||
                      bundle?.contains(active.key.$1) == true ||
                      (bundle != null &&
                          active.value.bundle?.any(bundle.contains) == true) ||
                      (active.key.$1 == index &&
                          (chunkEnd == null || active.key.$2 == null)),
                )))) {
      throw const TransferException('Receiver is saving a chunk', 409);
    }
    final active = _uploads.putIfAbsent(job.id, () => {});
    final upload = _FileUpload(bundle: bundle);
    active[key] = upload;
    try {
      return await action(upload);
    } finally {
      active.remove(key);
      if (active.isEmpty) _uploads.remove(job.id);
      upload.finished.complete();
    }
  }

  Future<Map<String, Object?>> _uploadBundle(
    HttpRequest request,
    Job job, {
    String? workerHost,
  }) {
    final header = request.headers.value('x-file-indexes') ?? '';
    if (header.length > maxBundleFilesAdvertised * 5) {
      throw const TransferException('Invalid file bundle');
    }
    final bundle = <int>{};
    var length = 0;
    for (final value in header.split(',')) {
      final index = int.tryParse(value) ?? -1;
      if (index < 0 || index >= job.entries.length || !bundle.add(index)) {
        throw const TransferException('Invalid file bundle');
      }
      final size = job.entries[index].size;
      if (size > maxBundleFileBytes) {
        throw const TransferException('Invalid file bundle');
      }
      _validateRange(job, index, 0, size);
      length += size;
    }
    if (bundle.length < 2 ||
        bundle.length >
            (workerHost == null ? maxBundleFilesAdvertised : maxBundleFiles) ||
        length > maxBundleBytes ||
        request.contentLength != (workerHost == null ? length : 0)) {
      throw const TransferException('Invalid file bundle');
    }
    return _exclusiveFile(job, bundle.first, null, (upload) async {
      _beginUpload(job);
      final folder = journal.partial(job).path;
      // Overlap file opens, writes and flushes with network reads. Files
      // are acknowledged in bundle order as their flushes complete; every
      // file whose flush is done shares one journal append. A pause keeps
      // the files acknowledged so far, as before.
      final order = bundle.toList();
      final flushed = <int>{};
      var acked = 0;
      Future<void>? acking;
      Object? ackError;
      final written = <int, int>{};

      final observe = workerHost == null ? null : onBundleCheckpoint;
      final observeHttps = workerHost == null ? onHttpsBundleCheckpoint : null;
      var added = 0;
      var journalUs = 0;
      var batches = 0;

      void acknowledgeReady({bool sharing = false}) {
        if (acking != null || ackError != null || upload.interrupted) return;
        final batch = readyFiles(order, acked, flushed);
        if (batch.isEmpty) return;
        // Avoid opening and syncing the journal for each tiny file. Bound
        // the checkpoint lag by both file count and bytes. Larger desktop
        // groups can share a journal sync across a full MiB of file data.
        final goal = min(Platform.isLinux ? 16 : 8, max(1, order.length ~/ 2));
        if (!sharing &&
            batch.length < goal &&
            acked + batch.length < order.length &&
            batch.fold<int>(0, (sum, i) => sum + job.entries[i].size) <
                (Platform.isLinux ? 1024 : 512) * 1024) {
          return;
        }
        final clock = observe == null && observeHttps == null
            ? null
            : (Stopwatch()..start());
        // One submission per synced prefix for both transports. Only native
        // Windows bundles coordinate with sibling uploads before sealing.
        final coordinate = workerHost != null && Platform.isWindows;
        acking = journal
            .acknowledgeBundle(
              job,
              batch,
              beforeSeal: coordinate && !sharing
                  ? () {
                      for (final sibling in _uploads[job.id]!.values) {
                        sibling.sharePrefix?.call();
                      }
                    }
                  : null,
              activeBundles: coordinate
                  ? _uploads[job.id]!.values
                        .where(
                          (item) => item.bundle != null && !item.interrupted,
                        )
                        .length
                  : 1,
              // There is just one pending submission per bundle. While
              // queued, only its contiguous synced prefix can grow.
              additional: () => upload.interrupted
                  ? const []
                  : readyFiles(order, acked + batch.length, flushed),
            )
            .then<void>(
              (saved) {
                if (clock != null) {
                  journalUs += clock.elapsedMicroseconds;
                  added += saved.length - batch.length;
                  batches++;
                }
                acked += saved.length;
                for (final index in saved) {
                  job.offsets[index] = job.entries[index].size;
                  job.removeTransferBytes(index, written.remove(index) ?? 0);
                }
                job.state = JobState.receiving;
                if (_active) _watch(job);
                if (onProgress == null) {
                  onUpdate();
                } else {
                  _progress();
                }
              },
              onError: (Object error) {
                ackError = error;
              },
            )
            .whenComplete(() {
              acking = null;
              acknowledgeReady();
            });
      }

      if (workerHost != null) {
        final ticket = secret();
        final worker = RangeWorker.open(
          files: [
            for (final i in order)
              {
                'path': File(safePath(folder, job.entries[i].path))
                    .absolute
                    .path,
                'size': job.entries[i].size,
              },
          ],
          host: workerHost,
          ticket: ticket,
          offset: 0,
          length: length,
          encrypted: true,
          receiver: identity,
        );
        if (worker == null) return {'unavailable': true};
        var abort = false;
        final prefix = SyncedBundlePrefix(
          order,
          (i) => job.entries[i].size,
          flushed,
        );
        var snapshots = 0, refreshed = 0;
        void advance(int bytes) {
          if (prefix.progress(bytes) > 0) acknowledgeReady();
        }

        // A timer may not yet have reported a file that finished during
        // the previous journal flush. Take one nonblocking snapshot even
        // for queued uploads so their additional() sees the same prefix.
        if (Platform.isWindows) {
          upload.sharePrefix = () {
            if (abort || upload.interrupted || ackError != null) return;
            if (!prefix.complete) {
              snapshots++;
              refreshed += prefix.include(worker.syncedBundleBytes);
            }
            acknowledgeReady(sharing: true);
          };
        }
        final task = worker.finish(
          () => abort || upload.interrupted || ackError != null,
          advance,
        );
        try {
          final response = request.response;
          response.headers.contentType = ContentType.json;
          response.headers.set('x-bytween-lane', worker.port);
          response.headers.set('x-bytween-ticket', ticket);
          response.write(' ');
          await response.flush();
          final success = await task;
          upload.sharePrefix = null;
          final tail = observe == null ? null : (Stopwatch()..start());
          if (success) {
            prefix.include(length);
            acknowledgeReady();
          }
          while (acking != null) {
            await acking;
          }
          if (ackError case final error?) throw error;
          upload.checkInterrupted();
          // A partial durable prefix requires resuming from receiver status.
          if (!success && !worker.bundleFailed && acked == 0) {
            return {'unavailable': true};
          }
          if (!success || acked != order.length) {
            throw const TransferException('Incomplete file bundle');
          }
          observe?.call(
            order.length,
            batches,
            journalUs,
            tail!.elapsedMicroseconds,
            snapshots,
            refreshed,
          );
          return {'completed': order};
        } finally {
          upload.sharePrefix = null;
          abort = true;
          try {
            await task;
          } finally {
            while (acking != null) {
              await acking;
            }
          }
        }
      }

      final body = upload.body = StreamIterator(
        request.timeout(const Duration(seconds: 25)),
      );
      var block = Uint8List(0);
      var blockOffset = 0;
      // Launch opens and writes immediately. On Linux, let a bounded group
      // reach the disk queue before submitting the individual fsyncs. Never
      // wait for a file while holding the barrier it needs to finish.
      Completer<void>? wave;
      var waveCount = 0;
      var waveBytes = 0;
      Timer? deadline;
      void releaseWrites() {
        deadline?.cancel();
        deadline = null;
        wave?.complete();
        wave = null;
        waveCount = waveBytes = 0;
      }

      Future<void>? flushGate(int size) {
        if (!Platform.isLinux || size >= 256 * 1024) return null;
        final gate = wave ??= Completer<void>();
        deadline ??= Timer(const Duration(milliseconds: 3), releaseWrites);
        waveBytes += size;
        if (++waveCount >= 16 || waveBytes >= 1024 * 1024) releaseWrites();
        return gate.future;
      }

      Future<void> save(int index, Uint8List bytes, Future<void>? gate) async {
        final file = File(safePath(folder, job.entries[index].path));
        final handle = await file.open(mode: FileMode.write);
        try {
          upload.checkInterrupted();
          await handle.writeFrom(bytes);
          written[index] = bytes.length;
          if (job.addTransferBytes(index, bytes.length)) _progress();
          if (gate != null) await gate;
          await handle.flush();
        } finally {
          await handle.close();
        }
        flushed.add(index);
        acknowledgeReady();
      }

      // Permit the next iOS photo to arrive while the previous one is
      // flushing. Keep the byte budget fixed per connection and wait for
      // both sync and close before advancing the acknowledged prefix.
      final writes = BundleWrites(
        _bundleFlushWindow,
        Platform.isIOS ? 2 * maxBundleFileBytes : maxBundleFileBytes,
      );
      try {
        for (final index in order) {
          upload.checkInterrupted();
          if (ackError case final error?) throw error;
          final size = job.entries[index].size;
          // Bound both open files and their combined payload per connection.
          while (!writes.fits(size)) {
            releaseWrites();
            await writes.changed;
            upload.checkInterrupted();
            if (ackError case final error?) throw error;
          }
          final pending = BundleBuffer(size);
          while (pending.length < size) {
            upload.checkInterrupted();
            if (blockOffset == block.length) {
              if (!await body.moveNext()) {
                throw const TransferException('Incomplete file bundle');
              }
              block = body.current;
              blockOffset = 0;
            }
            blockOffset += pending.append(block, blockOffset);
          }
          upload.checkInterrupted();
          writes.start(
            size,
            () => save(index, pending.takeBytes(), flushGate(size)),
          );
        }
        releaseWrites();
        if (blockOffset != block.length || await body.moveNext()) {
          throw const TransferException('Incorrect upload length');
        }
        final tail = observeHttps == null ? null : (Stopwatch()..start());
        await writes.settle();
        writes.check();
        while (acking != null) {
          await acking;
        }
        if (ackError case final error?) throw error;
        upload.checkInterrupted();
        if (acked != order.length) {
          throw const TransferException('Incomplete file bundle');
        }
        observeHttps?.call(
          order.length,
          batches,
          added,
          journalUs,
          tail!.elapsedMicroseconds,
        );
        return {'completed': order};
      } finally {
        releaseWrites();
        await writes.settle();
        while (acking != null) {
          await acking;
        }
        for (final entry in written.entries) {
          job.removeTransferBytes(entry.key, entry.value);
        }
        upload.body = null;
        await body.cancel();
      }
    }, bundle: bundle);
  }

  void _beginUpload(Job job) {
    if (job.state == JobState.receiving) return;
    job.state = JobState.receiving;
    if (_active) _watch(job);
    onUpdate();
  }

  void _validateRange(
    Job job,
    int index,
    int offset,
    int length, {
    bool streaming = false,
    bool parallel = false,
    bool workerPlain = false,
  }) {
    if (job.state.terminal || job.state == JobState.paused) {
      throw TransferException('Receiver: ${job.state.name}', 409);
    }
    if (index < 0 ||
        index >= job.entries.length ||
        job.entries[index].directory ||
        offset < 0 ||
        length < 1) {
      throw const TransferException('Invalid file range');
    }
    final size = job.entries[index].size;
    final remaining = size - offset;
    if (length > remaining) {
      throw const TransferException('Invalid file range');
    }
    if (parallel) {
      final end = offset + length;
      final prefix = job.offsets[index];
      final start = job.parallelChunkStart(end);
      if (size <
              (job.shortRanges
                  ? smallWorkerMinimum
                  : job.compactRanges
                  ? compactParallelMinimum
                  : job.encrypted
                  ? dualRangeMinimum
                  : workerPlain
                  ? compactParallelMinimum
                  : parallelFileMinimum) ||
          start > prefix + job.parallelChunkBytes * parallelChunkWindow ||
          end != job.nextParallelChunkEnd(index, offset) ||
          offset != (start < prefix ? prefix : start) ||
          job.completedChunks[index]?.contains(end) == true) {
        throw const TransferException(
          'Invalid or completed parallel chunk',
          409,
        );
      }
      return;
    }
    if (streaming
        ? size < streamUploadMinimum || length != remaining
        : length > maxTransferRange) {
      throw const TransferException('Invalid file range');
    }
    if (job.offsets[index] != offset) {
      throw const TransferException(
        'Checkpoint changed. Resume to continue.',
        409,
      );
    }
  }

  Future<Map<String, Object?>> _upload(
    HttpRequest request,
    Job job,
    int index,
    int offset,
    int length, {
    String? hash,
    bool streaming = false,
    bool parallel = false,
    String? workerHost,
  }) => _exclusiveFile(job, index, parallel ? offset + length : null, (
    upload,
  ) async {
    _validateRange(
      job,
      index,
      offset,
      length,
      streaming: streaming,
      parallel: parallel,
      workerPlain: workerHost != null && !job.encrypted,
    );
    if (workerHost != null &&
        (!parallel &&
                job.entries[index].size <
                    (!job.encrypted
                        ? compactParallelMinimum
                        : job.entries.length > 1
                        ? batchWorkerMinimum
                        : smallWorkerMinimum) ||
            request.headers.value('x-striped') == null)) {
      throw const TransferException('Invalid worker range');
    }
    if (workerHost == null && request.contentLength != length) {
      throw const TransferException('Incorrect upload length');
    }
    _beginUpload(job);
    final file = File(
      safePath(journal.partial(job).path, job.entries[index].path),
    );
    final handle = await file.open(mode: FileMode.append);
    var inFlight = 0;
    final writeback =
        workerHost == null && job.encrypted && length >= compactChunkSize
        ? Writeback.start(file, offset)
        : null;
    var durable = offset;
    final observe = workerHost != null && job.entries.length == 1
        ? onRangeCheckpoint
        : null;
    // Only a pressure indication goes on the authenticated control channel.
    // Do not send disk timings, paths or device information to the peer.
    final feedback =
        Platform.isWindows &&
        workerHost != null &&
        parallel &&
        job.encrypted &&
        job.entries.length == 1 &&
        length >= parallelChunkSize;
    final clock = observe == null && !feedback ? null : Stopwatch();
    var workerUs = 0, flushUs = 0, journalUs = 0;
    final coordinate =
        feedback &&
        job.total >= dualRangeMinimum &&
        fixedRangeDrive(file.absolute.path);
    var flushGroup = 0, syncStart = 0, syncEnd = 0;
    Future<void> syncFile() async {
      final tick = observe == null ? null : rangeClockMicros;
      if (tick != null) syncStart = tick();
      await handle.flush();
      if (tick != null) syncEnd = tick();
    }

    Future<void> checkpoint(int cursor) async {
      if (coordinate) {
        flushGroup = await _rangeFlushes.submit(
          job,
          file.absolute.path,
          syncFile,
        );
        upload.checkInterrupted();
      } else {
        await syncFile();
      }
      if (clock != null) flushUs = clock.elapsedMicroseconds - workerUs;
      if (parallel) {
        await journal.acknowledgeChunk(job, index, cursor);
        job.recordChunk(index, cursor);
      } else {
        await journal.acknowledge(job, index, cursor);
        job.offsets[index] = cursor;
      }
      if (clock != null) {
        journalUs = clock.elapsedMicroseconds - workerUs - flushUs;
      }
      final committed = cursor - durable;
      job.removeTransferBytes(index, committed);
      inFlight -= committed;
      durable = cursor;
      job.state = JobState.receiving;
      if (_active) _watch(job);
      // Coalesce per-file completions on the progress channel.
      if (onProgress == null && job.offsets[index] == job.entries[index].size) {
        onUpdate();
      } else {
        _progress();
      }
    }

    try {
      final requiredPrefix = parallel ? job.offsets[index] : offset;
      final stored = await handle.length();
      if (stored < requiredPrefix) {
        throw const TransferException('Checkpoint file is missing data', 409);
      }
      if (!parallel) {
        if (job.completedChunks.containsKey(index)) {
          await journal.discardChunks(job, index);
        }
        if (stored > offset) await handle.truncate(offset);
      }
      await handle.setPosition(offset);
      if (workerHost != null) {
        final requested = request.headers.value('x-bytween-parts');
        final parts = requested == null ? 1 : int.tryParse(requested);
        if (parts == null ||
            (parts != 1 &&
                parts != rangeParts(job, length, parallel: parallel))) {
          throw const TransferException('Invalid worker count');
        }
        final startedUs = observe == null
            ? 0
            : _rangeTimeline.elapsedMicroseconds;
        clock?.start();
        final worker = await RangeGroup.open(
          file: file,
          host: workerHost,
          offset: offset,
          length: length,
          encrypted: job.encrypted,
          receiver: identity,
          parts: parts,
        );
        if (worker == null) return {'unavailable': true};
        final response = request.response;
        var abort = false;
        final task = worker.finish(() => abort || upload.interrupted, (n) {
          inFlight += n;
          if (job.addTransferBytes(index, n)) _progress();
        }, cadence: coordinate ? _rangeFlushes : null);
        try {
          response.headers.contentType = ContentType.json;
          for (var i = 0; i < parts; i++) {
            final suffix = i == 0 ? '' : '-$i';
            final lane = worker.endpoints[i];
            response.headers.set('x-bytween-lane$suffix', lane.port);
            response.headers.set('x-bytween-ticket$suffix', lane.ticket);
          }
          response.write(' ');
          await response.flush();
          if (!await task) {
            final deadline = worker.deadline;
            return {
              'unavailable': true,
              if (deadline != null) 'deadline': true,
              if (deadline != null && deadline != WorkerDeadline.unknown)
                'deadlinePhase': deadline.name,
            };
          }
        } finally {
          abort = true;
          await task;
        }
        upload.checkInterrupted();
        if (!job.encrypted && !allowPlain()) {
          throw const TransferException('Encryption required');
        }
        if (inFlight < length) job.addTransferBytes(index, length - inFlight);
        inFlight = length;
        workerUs = clock?.elapsedMicroseconds ?? 0;
        await checkpoint(offset + length);
        if (observe != null) {
          Zone.current.runGuarded(
            () => observe(
              parts,
              length,
              workerUs,
              flushUs,
              journalUs,
              stored,
              startedUs,
              flushGroup,
              offset,
              syncStart,
              syncEnd,
            ),
          );
        }
        return {
          'offset': offset + length,
          if (feedback)
            'storageBusy': flushUs >= 80000 && flushUs * 3 >= workerUs,
        };
      }
      try {
        // Plaintext ranges are verified on a worker isolate, so hashing
        // neither blocks the UI isolate nor serializes parallel uploads.
        final hasher = hash == null ? null : await _hashes.session();
        try {
          final interval = Stopwatch()..start();
          var cursor = offset;
          await for (final block in _writeRange(
            request,
            handle,
            length,
            upload,
          )) {
            inFlight += block.length;
            if (job.addTransferBytes(index, block.length)) _progress();
            cursor += block.length;
            writeback?.submitted(cursor);
            await hasher?.add(block);
            final pending = cursor - job.offsets[index];
            if (streaming &&
                cursor < offset + length &&
                (pending >= maxTransferRange ||
                    (pending >= 512 * 1024 &&
                        interval.elapsed >= const Duration(seconds: 2)))) {
              await checkpoint(cursor);
              interval.reset();
            }
          }
          if (hasher != null && await hasher.close() != hash) {
            throw const TransferException(
              'Chunk did not pass verification',
              422,
            );
          }
        } finally {
          hasher?.abort();
        }
        upload.checkInterrupted();
        await checkpoint(offset + length);
      } catch (_) {
        try {
          if (!parallel) await handle.truncate(job.offsets[index]);
        } on FileSystemException {
          // The next attempt will discard any bytes beyond the checkpoint.
        }
        rethrow;
      }
    } finally {
      writeback?.close();
      job.removeTransferBytes(index, inFlight);
      await handle.close();
    }
    return {'offset': parallel ? offset + length : job.offsets[index]};
  });

  Future<Map<String, Object?>> _finish(Job job) async {
    if (job.state == JobState.complete) return _status(job);
    if (job.state.terminal ||
        job.state == JobState.paused ||
        job.done != job.total) {
      throw const TransferException('Transfer is not ready to finish', 409);
    }
    final destination = journal.destination(job);
    if (!await destination.exists()) {
      final partial = journal.partial(job);
      // Several timestamps are set at once; one at a time costs a disk
      // round trip per file, which dominates the finish of many small files.
      final stamps = job.entries
          .where((entry) => !entry.directory && entry.modified != null)
          .iterator;
      Future<void> stamp() async {
        while (stamps.moveNext()) {
          final entry = stamps.current;
          await File(safePath(partial.path, entry.path)).setLastModified(
            DateTime.fromMillisecondsSinceEpoch(entry.modified!),
          );
        }
      }

      await Future.wait([for (var i = 0; i < 8; i++) stamp()]);
      await partial.rename(destination.path);
    }
    job.state = JobState.complete;
    job.resetTransferMetrics();
    _plainSessions.remove(job.id);
    _deadlines.remove(job.id)?.cancel();
    final copy = prepareCopy?.call(job);
    await journal.write(job);
    if (copy != null) unawaited(copy());
    await journal.clearCheckpoints(job);
    onUpdate();
    return _status(job);
  }

  final _cancelling = <String>{};

  Future<void> cancel(
    Job job, {
    bool keepCompleted = true,
    bool fromSender = false,
  }) async {
    if (!_cancelling.add(job.id)) return;
    try {
      await _exclusive(job, () async {
        if (job.state.terminal && (!job.fileChoicePending || fromSender)) {
          if (job.state.isCancelled) await journal.finishCancellation(job);
          return;
        }
        final previousChoice = job.fileChoicePending;
        final ask = fromSender && job.completedFiles > 0;
        final recovered = !fromSender && keepCompleted
            ? await journal.copyCompletedFiles(job, recovering: true)
            : null;
        final previous = job.state;
        job.fileChoicePending = ask;
        job.autoResume = false;
        job.state = recovered == null
            ? JobState.cancelled
            : JobState.cancelledKept;
        try {
          await journal.write(job);
        } catch (_) {
          job.state = previous;
          job.fileChoicePending = previousChoice;
          try {
            await journal.discardStagedRecovery(job);
          } on FileSystemException {
            // Reopening the journal retries cleanup if the copy is locked.
          }
          rethrow;
        }
        job.resetTransferMetrics();
        _plainSessions.remove(job.id);
        _permits.removeWhere((_, permit) => permit.job == job.id);
        _deadlines.remove(job.id)?.cancel();
        try {
          await journal.finishCancellation(job);
        } finally {
          onUpdate();
        }
      }, interruptUploads: true);
    } finally {
      _cancelling.remove(job.id);
    }
  }

  Future<Directory> exportCompleted(Job job) => _exclusive(job, () async {
    final folder = switch (job.state) {
      JobState.paused ||
      JobState.interrupted => await journal.copyCompletedFiles(job),
      JobState.cancelledKept => await journal.publishRecovery(job),
      JobState.complete => journal.destination(job),
      _ => throw const TransferException(
        'Pause the receive before exporting.',
        409,
      ),
    };
    if (folder == null || !await folder.exists()) {
      throw const TransferException(
        'No completed files are available to export.',
      );
    }
    return folder;
  });

  Future<void> forget(Job job) => _exclusive(job, () async {
    if (!job.state.terminal || job.fileChoicePending) return;
    if (job.state.isCancelled) await journal.finishCancellation(job);
    await journal.remove(job);
    _permits.removeWhere((_, permit) => permit.job == job.id);
    jobs.remove(job.id);
  });

  Future<void> setPaused(Job job, bool paused) {
    return _setPaused(job, paused);
  }

  Future<void> _setPaused(Job job, bool paused) => _exclusive(job, () async {
    if (job.state.terminal) return;
    job.state = paused ? JobState.paused : JobState.interrupted;
    job.resetTransferMetrics();
    _plainSessions.remove(job.id);
    _deadlines.remove(job.id)?.cancel();
    await journal.write(job);
    onUpdate();
  }, interruptUploads: paused);

  void _watch(Job job) {
    _deadlines.remove(job.id)?.cancel();
    _deadlines[job.id] = Timer(const Duration(seconds: 65), () async {
      _deadlines.remove(job.id);
      try {
        await _exclusive(job, () => _interrupted(job));
      } catch (_) {
        if (_active && job.state == JobState.receiving) _watch(job);
      }
    });
  }

  Future<void> _interrupted(Job job) async {
    if (job.state != JobState.receiving) return;
    job.state = JobState.interrupted;
    job.resetTransferMetrics();
    _plainSessions.remove(job.id);
    _deadlines.remove(job.id)?.cancel();
    await journal.write(job);
    onUpdate();
  }
}

class _FileUpload {
  _FileUpload({this.bundle});

  final Set<int>? bundle;
  void Function()? sharePrefix;
  final finished = Completer<void>();
  StreamIterator<Uint8List>? body;
  bool interrupted = false;

  void interrupt() {
    interrupted = true;
    unawaited(body?.cancel().catchError((Object _) {}));
  }

  void checkInterrupted() {
    if (interrupted) {
      throw const TransferException('The receiver stopped this upload.', 409);
    }
  }
}

class _ConnectedSocket extends Stream<Socket> implements ServerSocket {
  _ConnectedSocket(this.socket) {
    _source.add(socket);
  }

  final Socket socket;
  final _source = StreamController<Socket>();

  @override
  InternetAddress get address => socket.address;

  @override
  int get port => socket.port;

  @override
  Future<ServerSocket> close() async {
    await _source.close();
    return this;
  }

  @override
  StreamSubscription<Socket> listen(
    void Function(Socket)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _source.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
}

const _writeSize = 1024 * 1024;

/// Receives [expected] bytes into [target] in [_writeSize] blocks and yields
/// each block once it is written. The next block is read from the network
/// while the previous one is being written, and no write is pending while
/// the consumer runs, so it may flush or checkpoint the file.
Stream<Uint8List> _writeRange(
  HttpRequest request,
  RandomAccessFile target,
  int expected,
  _FileUpload upload,
) async* {
  final pending = BytesBuilder(copy: false);
  var received = 0;
  upload.checkInterrupted();
  final body = upload.body = StreamIterator(
    request.timeout(const Duration(seconds: 25)),
  );
  Uint8List? writing;
  Future<void>? written;
  try {
    while (true) {
      final more = await body.moveNext();
      upload.checkInterrupted();
      if (more) {
        final data = body.current;
        received += data.length;
        if (received > expected) {
          throw const TransferException('Incorrect upload length');
        }
        pending.add(data);
        if (pending.length < _writeSize) continue;
      } else if (received != expected) {
        throw const TransferException(
          'Upload ended before the full range arrived',
        );
      }
      if (written != null) {
        await written;
        written = null;
        yield writing!;
        writing = null;
        upload.checkInterrupted();
      }
      if (pending.isNotEmpty) {
        final block = writing = pending.takeBytes();
        written = target.writeFrom(block);
      }
      if (!more) break;
    }
    if (written != null) {
      await written;
      written = null;
      yield writing!;
    }
  } finally {
    // A failed upload must not leave a write pending on the shared handle.
    await written?.catchError((Object _) {});
    upload.body = null;
    await body.cancel();
  }
}

/// SHA-256 on long-lived worker isolates, one session per upload.
class _HashPool {
  final _workers = <Future<_HashWorker>>[];
  var _next = 0;
  final int _size = min(4, max(1, Platform.numberOfProcessors - 1));

  Future<_HashSession> session() async {
    if (_workers.length < _size) _workers.add(_HashWorker.spawn());
    final slot = _next++ % _workers.length;
    var worker = await _workers[slot];
    if (worker.stopped) {
      // Replace a worker that exited unexpectedly.
      final replacement = _HashWorker.spawn();
      if (slot < _workers.length) _workers[slot] = replacement;
      worker = await replacement;
    }
    return worker.session();
  }

  void close() {
    final workers = _workers.toList();
    _workers.clear();
    for (final worker in workers) {
      unawaited(worker.then((w) => w.close(), onError: (Object _) {}));
    }
  }
}

class _HashWorker {
  _HashWorker._(this._isolate, this._commands, this._replies);

  static Future<_HashWorker> spawn() async {
    final replies = ReceivePort();
    final commands = Completer<SendPort>();
    _HashWorker? worker;
    replies.listen((message) {
      if (message is SendPort) {
        commands.complete(message);
      } else if (message is (int, Object)) {
        worker?._sessions[message.$1]?._reply(message.$2);
      } else {
        // The isolate exited.
        worker?.close();
      }
    });
    final isolate = await Isolate.spawn(
      _run,
      replies.sendPort,
      onExit: replies.sendPort,
    );
    return worker = _HashWorker._(isolate, await commands.future, replies);
  }

  final Isolate _isolate;
  final SendPort _commands;
  final ReceivePort _replies;
  final _sessions = <int, _HashSession>{};
  var _ids = 0;
  var stopped = false;

  _HashSession session() {
    final id = _ids++;
    return _sessions[id] = _HashSession(this, id);
  }

  void close() {
    if (stopped) return;
    stopped = true;
    _replies.close();
    _isolate.kill(priority: Isolate.immediate);
    for (final session in _sessions.values.toList()) {
      session._reply(StateError('Hash worker stopped'));
    }
  }

  static void _run(SendPort replies) {
    final commands = ReceivePort();
    replies.send(commands.sendPort);
    final sinks = <int, (ByteConversionSink, List<crypto.Digest>)>{};
    (ByteConversionSink, List<crypto.Digest>) start() {
      final digests = <crypto.Digest>[];
      return (
        crypto.sha256.startChunkedConversion(
          ChunkedConversionSink.withCallback(digests.addAll),
        ),
        digests,
      );
    }

    commands.listen((message) {
      final (id, data) = message as (int, Object);
      if (data is TransferableTypedData) {
        final bytes = data.materialize().asUint8List();
        (sinks[id] ??= start()).$1.add(bytes);
        replies.send((id, bytes.length));
        return;
      }
      final sink = sinks.remove(id) ?? start();
      sink.$1.close();
      if (data == true) replies.send((id, sink.$2.single.toString()));
    });
  }
}

class _HashSession {
  _HashSession(this._worker, this._id) {
    _result.future.ignore();
  }

  static const _window = 8 * 1024 * 1024;
  final _HashWorker _worker;
  final int _id;
  var _queued = 0;
  Completer<void>? _drained;
  final _result = Completer<String>();
  var _done = false;

  /// Queues [block]; waits while too much data is waiting to be hashed.
  Future<void> add(Uint8List block) async {
    if (_done || _worker.stopped) throw StateError('Hash session closed');
    _queued += block.length;
    _worker._commands.send((_id, TransferableTypedData.fromList([block])));
    while (_queued > _window && !_result.isCompleted) {
      await (_drained ??= Completer<void>()).future;
    }
    if (_result.isCompleted) await _result.future;
  }

  Future<String> close() {
    if (!_done) {
      _done = true;
      _worker._commands.send((_id, true));
    }
    return _result.future;
  }

  void abort() {
    if (_done) return;
    _done = true;
    _worker._commands.send((_id, false));
    _finish();
  }

  void _reply(Object value) {
    if (value is int) {
      _queued -= value;
      if (_queued <= _window) {
        _drained?.complete();
        _drained = null;
      }
      return;
    }
    if (!_result.isCompleted) {
      if (value is String) {
        _result.complete(value);
      } else {
        _result.completeError(value);
      }
    }
    _finish();
  }

  void _finish() {
    _worker._sessions.remove(_id);
    _drained?.complete();
    _drained = null;
  }
}

Future<Map<String, dynamic>> _json(HttpRequest request) async {
  final bytes = await readControlBody(request, maxControlBytes);
  return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
}

/// Reads a request body of at most [limit] bytes. The whole body must arrive
/// within [controlBodyDeadline], so a client that trickles bytes cannot hold
/// a request slot. On timeout the caller answers 408 and, because the body
/// was not read to the end, the server drops the connection, which also ends
/// the abandoned read.
Future<Uint8List> readControlBody(HttpRequest request, int limit) {
  if (request.contentLength > limit) {
    return Future.error(const TransferException('Request is too large', 413));
  }
  return request
      .timeout(const Duration(seconds: 20))
      .fold(BytesBuilder(copy: false), (builder, data) {
        if (builder.length + data.length > limit) {
          throw const TransferException('Request is too large', 413);
        }
        return builder..add(data);
      })
      .then((builder) => builder.takeBytes())
      .timeout(controlBodyDeadline)
      .then((bytes) {
        _bodyRead[request]?.call();
        return bytes;
      });
}

/// Frees a request's control slot once its body has arrived.
final _bodyRead = Expando<void Function()>();
