import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'compact_qr.dart';

const serviceType = '_bytween._tcp';
const defaultPort = 47437;
const maxDiscoveryAddresses = 8;
const chunkSize = 4 * 1024 * 1024;
const maxTransferRange = 32 * 1024 * 1024;
const streamUploadMinimum = 64 * 1024 * 1024;
const shortChunkSize = 2 * 1024 * 1024;
const compactChunkSize = 8 * 1024 * 1024;
const compactParallelMinimum = 3 * compactChunkSize;
const parallelChunkSize = 32 * 1024 * 1024;
const plainParallelChunkSize = 8 * 1024 * 1024;
// Earlier receivers reject parallel ranges below 256 MiB.
// Two existing 32 MiB checkpoint ranges. Only new receivers accept this.
const dualRangeMinimum = 2 * parallelChunkSize;
// Only negotiated for multi-file jobs with both native transports.
const batchWorkerMinimum = 1024 * 1024;
const smallWorkerMinimum = 8 * 1024 * 1024;
const mediumParallelMinimum = 3 * parallelChunkSize;
const parallelFileMinimum = 256 * 1024 * 1024;
const maxParallelUploads = 4;
const wideParallelUploads = 8;
const parallelChunkWindow = 16;
const maxEntries = 10000;
const maxControlBytes = 8 * 1024 * 1024;

String secret([int bytes = 24]) {
  final random = Random.secure();
  return base64Url
      .encode(List.generate(bytes, (_) => random.nextInt(256)))
      .replaceAll('=', '');
}

String digest(List<int> bytes) => sha256.convert(bytes).toString();
String digestText(String text) => digest(utf8.encode(text));

Digest plaintextChunkProof(
  String transferKey,
  String ticket,
  int index,
  int offset,
  int length,
  String hash,
) => Hmac(sha256, ascii.encode(transferKey)).convert(
  ascii.encode(
    jsonEncode(['bytween:plain-chunk:1', ticket, index, offset, length, hash]),
  ),
);

bool isPin(String value) => RegExp(r'^[a-f0-9]{64}$').hasMatch(value);
bool isId(String value) => RegExp(r'^[a-zA-Z0-9_-]{32}$').hasMatch(value);
bool isLocal(String value) {
  final address = InternetAddress.tryParse(value);
  if (address == null || address.type != InternetAddressType.IPv4) {
    return false;
  }
  final b = address.rawAddress;
  return b[0] == 10 ||
      b[0] == 127 ||
      (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
      (b[0] == 192 && b[1] == 168) ||
      (b[0] == 169 && b[1] == 254);
}

final _invalidNameChars = RegExp(r'[<>:"/\\|?*\x00-\x1f]');
final _deviceName = RegExp(
  r'^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(?:\.|$)',
  caseSensitive: false,
);

// One UTF-16 code unit needs at most three UTF-8 bytes. For longer
// components, stop at the first rune that would exceed the byte budget.
String _fitName(String name, int budget) {
  if (name.length * 3 <= budget) return name;
  var end = 0;
  for (final rune in name.runes) {
    budget -= switch (rune) {
      <= 0x7f => 1,
      <= 0x7ff => 2,
      <= 0xffff => 3,
      _ => 4,
    };
    if (budget < 0) return name.substring(0, end);
    end += rune > 0xffff ? 2 : 1;
  }
  return name;
}

String _trimNameEnd(String value) {
  var end = value.length;
  while (end > 0) {
    final c = value.codeUnitAt(end - 1);
    if (c != 0x2e && c != 0x20) break;
    end--;
  }
  if (end == 0) return '_';
  return end == value.length ? value : value.substring(0, end);
}

String cleanName(String value) {
  var name = _trimNameEnd(value);
  if (_invalidNameChars.hasMatch(name)) {
    name = name.replaceAll(_invalidNameChars, '_');
  }
  if (_deviceName.hasMatch(name)) name = '_$name';
  final fitted = _fitName(name, 180);
  // Cutting can expose a trailing dot or space, which Windows drops.
  return fitted.length == name.length ? name : _trimNameEnd(fitted);
}

String safePath(String root, String relative) =>
    p.joinAll([root, ...relative.split('/')]);

String readableSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  var n = bytes / 1024;
  for (final unit in ['KB', 'MB', 'GB', 'TB']) {
    if (n < 1024 || unit == 'TB') {
      return '${n.toStringAsFixed(n >= 100 ? 0 : 1)} $unit';
    }
    n /= 1024;
  }
  throw StateError('Size out of bounds');
}

class Peer {
  const Peer(this.name, this.host, this.port, this.pin, {this.invite});

  final String name;
  final String host;
  final int port;
  final String pin;
  final String? invite;

  String get code => pin
      .substring(0, 16)
      .toUpperCase()
      .replaceAllMapped(RegExp('.{4}(?=.)'), (match) => '${match[0]} ');

  Map<String, Object?> toJson() => {
    'name': name,
    'host': host,
    'port': port,
    'pin': pin,
    if (invite != null) 'invite': invite,
  };

  static Peer fromJson(Map<String, dynamic> data) {
    final name = data['name'] as String;
    final host = data['host'] as String;
    final port = data['port'] as int;
    final pin = data['pin'] as String;
    final invite = data['invite'] as String?;
    if (name.isEmpty ||
        name.length > 80 ||
        !isLocal(host) ||
        port < 1 ||
        port > 65535 ||
        !isPin(pin) ||
        (invite != null && !isId(invite))) {
      throw const FormatException('Invalid Bytween device');
    }
    return Peer(name, host, port, pin, invite: invite);
  }

  String qr(DateTime expiry) {
    // v3: compact payload (short QR); legacy JSON only when it cannot pack.
    if (compactPeerQr(this, expiry) case final compact?) return compact;
    return 'bytween:1:${base64Url.encode(utf8.encode(jsonEncode({...toJson(), 'expires': expiry.millisecondsSinceEpoch})))}';
  }

  static Peer parseQr(String value, {DateTime? now}) {
    if (isCompactPeerQr(value)) return parseCompactPeerQr(value, now: now);
    const prefix = 'bytween:1:';
    if (!value.startsWith(prefix) || value.length > 2048) {
      throw const FormatException('This is not a Bytween QR code');
    }
    final data = jsonDecode(
      utf8.decode(
        base64Url.decode(base64Url.normalize(value.substring(prefix.length))),
      ),
    ) as Map<String, dynamic>;
    final expires = DateTime.fromMillisecondsSinceEpoch(data['expires'] as int);
    if (!expires.isAfter(now ?? DateTime.now()) || data['invite'] == null) {
      throw const FormatException('This QR code has expired');
    }
    final peer = fromJson(data);
    if (peer.host.startsWith('127.')) {
      throw const FormatException('This QR code uses a loopback address');
    }
    return peer;
  }
}

class Entry {
  const Entry(
    this.path,
    this.size, {
    this.directory = false,
    this.modified,
    this.source,
  });

  final String path;
  final int size;
  final bool directory;
  final int? modified;
  final String? source;

  Map<String, Object?> toJson({bool local = false}) => {
    'path': path,
    'size': size,
    'directory': directory,
    if (modified != null) 'modified': modified,
    if (local && source != null) 'source': source,
  };

  static Entry fromJson(Map<String, dynamic> data, {bool local = false}) {
    return Entry(
      data['path'] as String,
      data['size'] as int,
      directory: data['directory'] as bool,
      modified: data['modified'] as int?,
      source: local ? data['source'] as String? : null,
    ).._validateFields();
  }

  void _validateFields() {
    final modified = this.modified;
    final parts = path.split('/');
    if (path.length > 1024 ||
        parts.length > 32 ||
        parts.any((part) => part.isEmpty || part != cleanName(part)) ||
        size < 0 ||
        size > (1 << 50) ||
        (directory && size != 0) ||
        (modified != null &&
            (modified < -8640000000000000 || modified > 8640000000000000))) {
      throw const FormatException('Invalid file manifest');
    }
  }

  static void validate(List<Entry> entries) {
    if (entries.isEmpty || entries.length > maxEntries) {
      throw const FormatException('Invalid batch size');
    }
    final kinds = <String, bool>{};
    var bytes = 0;
    for (final entry in entries) {
      bytes += entry.size;
      if (bytes > (1 << 50)) throw const FormatException('Batch is too large');
      final key = entry.path.toLowerCase();
      if (kinds.containsKey(key)) throw const FormatException('Duplicate path');
      final parent = key.lastIndexOf('/');
      if (parent >= 0 && kinds[key.substring(0, parent)] != true) {
        throw const FormatException('Parent folder is missing');
      }
      kinds[key] = entry.directory;
    }
  }
}

Future<List<Entry>> buildManifest(
  List<String> roots, {
  Future<FileStat> Function(String)? statSource,
}) async {
  // Keep provider handles and filesystem overrides on their owning isolate.
  final desktop = Platform.isLinux || Platform.isMacOS || Platform.isWindows;
  if (desktop && statSource == null && IOOverrides.current == null) {
    if (roots.length == 1) {
      final path = roots.single;
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type != FileSystemEntityType.directory) {
        // A single file needs neither a worker nor a directory stream.
        final name = cleanName(p.basename(p.normalize(path)));
        final entry = await _localEntry(path, name, type, null, false);
        return _checkedManifest([?entry]);
      }
      return _scanOnWorker([path]);
    }
    if (roots.length >= 8) {
      return _scanOnWorker(List<String>.of(roots));
    }
  }
  return _scanManifest(roots, statSource, false);
}

// Run one bounded, streaming walk per selection. Each no-follow type check
// and stat stays on the worker instead of queuing two async requests per
// file. Recheck the root there too before descending into a directory.
Future<List<Entry>> _scanOnWorker(List<String> roots) => Isolate.run(
  () => _scanManifest(roots, null, true),
  debugName: 'Read selected file details',
);

Future<Entry?> _localEntry(
  String source,
  String relative,
  FileSystemEntityType type,
  Future<FileStat> Function(String)? statSource,
  bool worker,
) async {
  if (type == FileSystemEntityType.link) return null;
  if (type == FileSystemEntityType.directory) {
    return Entry(relative, 0, directory: true, source: source);
  }
  if (type != FileSystemEntityType.file) {
    throw FileSystemException('Source is unavailable', source);
  }
  final info = worker
      ? FileStat.statSync(source)
      : await (statSource?.call(source) ?? File(source).stat());
  if (info.type != FileSystemEntityType.file) {
    throw const FileSystemException('A selected file is unavailable.');
  }
  return Entry(
    relative,
    info.size,
    source: source,
    modified: info.modified.millisecondsSinceEpoch,
  );
}

Future<List<Entry>> _scanManifest(
  List<String> roots,
  Future<FileStat> Function(String)? statSource,
  bool onWorker,
) async {
  final entries = <Entry>[];
  Future<Entry?> inspect(String source, String relative) async {
    final type = onWorker
        ? FileSystemEntity.typeSync(source, followLinks: false)
        : await FileSystemEntity.type(source, followLinks: false);
    return _localEntry(source, relative, type, statSource, onWorker);
  }

  Future<void> walk(Stream<String> paths, String prefix) async {
    final names = <String>{};
    final window = <(String, String)>[];
    Future<void> drain() async {
      // A slow metadata lookup needn't stall all eight workers. The
      // window bounds lookahead, while indexed results preserve input order.
      final items = List<Entry?>.filled(window.length, null);
      var next = 0;
      Future<void> worker() async {
        while (next < window.length) {
          final index = next++;
          final pair = window[index];
          try {
            items[index] = await inspect(pair.$1, pair.$2);
          } catch (_) {
            // Stop assigning new paths and settle outstanding inspections.
            next = window.length;
            rethrow;
          }
        }
      }

      if (onWorker) {
        await worker();
      } else {
        await Future.wait(
          List.generate(min(8, window.length), (_) => worker()),
        );
      }
      window.clear();
      for (final item in items.whereType<Entry>()) {
        if (entries.length >= maxEntries) {
          throw const FormatException('A batch supports up to 10,000 entries');
        }
        entries.add(item);
        if (item.directory) {
          final children = Directory(item.source!).list(followLinks: false);
          await walk(children.map((child) => child.path), '${item.path}/');
        }
      }
    }

    await for (final path in paths) {
      final name = uniqueName(cleanName(p.basename(p.normalize(path))), names);
      window.add((path, '$prefix$name'));
      if (window.length == 32) await drain();
    }
    if (window.isNotEmpty) await drain();
  }

  await walk(Stream.fromIterable(roots), '');
  return _checkedManifest(entries);
}

List<Entry> _checkedManifest(List<Entry> entries) {
  for (final entry in entries) {
    entry._validateFields();
  }
  Entry.validate(entries);
  return entries;
}

String uniqueName(String name, Set<String> used) {
  if (used.add(name.toLowerCase())) return name;
  final stem = p.basenameWithoutExtension(name);
  final extension = p.extension(name);
  final extensionBytes = utf8.encode(extension).length;
  for (var n = 2; ; n++) {
    final suffix = ' ($n)';
    final keepExtension = suffix.length + extensionBytes <= 150;
    final budget = 180 - suffix.length - (keepExtension ? extensionBytes : 0);
    final prefix = _fitName(stem, budget);
    final candidate = keepExtension
        ? '$prefix$suffix$extension'
        : '$prefix$suffix';
    if (used.add(candidate.toLowerCase())) return candidate;
  }
}

enum JobState {
  queued,
  waiting,
  sending,
  receiving,
  paused,
  interrupted,
  complete,
  declined,
  cancelledKept,
  cancelled;

  bool get isCancelled => this == cancelledKept || this == cancelled;

  bool get terminal => this == complete || this == declined || isCancelled;
}

class Job {
  Job({
    required this.id,
    required this.token,
    required this.peer,
    required this.entries,
    required this.encrypted,
    required this.incoming,
    this.receiverConnects = false,
    required this.state,
    required this.created,
    List<int>? offsets,
    this.error,
    this.receiveRoot,
    this.localBatch,
    this.copyStatus,
    this.autoResume = false,
    this.cancelNoticePending = false,
    this.fileChoicePending = false,
  }) : offsets = offsets ?? List.filled(entries.length, 0);

  final String id;
  final String token;
  Peer peer;
  final List<Entry> entries;
  final bool encrypted;
  final bool incoming;
  final bool receiverConnects;
  JobState state;
  final DateTime created;
  final List<int> offsets;
  // Completed chunks beyond the contiguous offset. The receiver journals them
  // independently, so a crash never turns a hole in the file into progress.
  final completedChunks = <int, Set<int>>{};
  String? error;
  // Local-only destinations are never read from a sender's manifest.
  String? receiveRoot;
  String? localBatch;
  String? copyStatus;
  bool autoResume;
  // Both flags refer to terminal jobs. Neither ever authorizes a data retry.
  bool cancelNoticePending;
  bool fileChoicePending;

  double speed = 0;
  int _inFlightBytes = 0;
  final _inFlightByFile = <int, int>{};
  final _sampleBytesByFile = <int, int>{};
  final _fileRates = <int, ({double rate, int timestamp})>{};
  final _metricsClock = Stopwatch();
  int _lastSample = 0;

  late final int total = entries.fold(0, (sum, entry) => sum + entry.size);
  int get done => offsets.fold(0, (sum, offset) => sum + offset);
  bool get transferring =>
      state == JobState.sending || state == JobState.receiving;
  bool fileComplete(int index) {
    final entry = entries[index];
    if (entry.directory) return false;
    if (entry.size > 0) return offsets[index] == entry.size;
    if (fileChoicePending) return true;
    return switch (state) {
      JobState.sending ||
      JobState.receiving ||
      JobState.paused ||
      JobState.interrupted ||
      JobState.complete ||
      JobState.cancelledKept => true,
      _ => false,
    };
  }

  int get completedFiles {
    var count = 0;
    for (var i = 0; i < entries.length; i++) {
      if (fileComplete(i)) count++;
    }
    return count;
  }

  int get remainingBytes => max(0, total - progress);
  Duration? get eta => etaAtProgress();

  // Reuse the bytes already counted for this frame. Never retain a snapshot
  // across frames since incoming chunks and offsets can change independently.
  Duration? etaAtProgress([int? transferred]) =>
      transferring && _metricsClock.elapsedMilliseconds - _lastSample <= 3000
      ? _eta(total - (transferred ?? progress), speed)
      : null;

  Duration? etaForEntry(int index) {
    if (!transferring || _fileRates[index] == null) return null;
    final sample = _fileRates[index]!;
    if (_metricsClock.elapsedMilliseconds - sample.timestamp > 3000) {
      return null;
    }
    return _eta(entries[index].size - fileProgress(index), sample.rate);
  }

  Duration? _eta(int bytes, double rate) =>
      bytes > 0 && rate > 0 ? Duration(seconds: (bytes / rate).ceil()) : null;

  bool addTransferBytes(int index, int bytes) {
    _inFlightBytes += bytes;
    _inFlightByFile.update(
      index,
      (value) => value + bytes,
      ifAbsent: () => bytes,
    );
    _sampleBytesByFile.update(
      index,
      (value) => value + bytes,
      ifAbsent: () => bytes,
    );
    if (!_metricsClock.isRunning) _metricsClock.start();
    final now = _metricsClock.elapsedMilliseconds;
    final elapsed = now - _lastSample;
    if (elapsed < 250) return false;
    var aggregate = 0;
    for (final sample in _sampleBytesByFile.entries) {
      aggregate += sample.value;
      final previous = _fileRates[sample.key];
      final rate = sample.value * 1000 / elapsed;
      _fileRates[sample.key] = (
        rate: _smooth(previous?.rate ?? 0, rate, elapsed),
        timestamp: now,
      );
    }
    speed = _smooth(speed, aggregate * 1000 / elapsed, elapsed);
    _sampleBytesByFile.clear();
    _lastSample = now;
    return true;
  }

  double _smooth(double previous, double next, int elapsed) =>
      previous == 0 || elapsed >= 2000
      ? next
      : previous + (next - previous) * (1 - exp(-elapsed / 1000));

  void removeTransferBytes(int index, int bytes) {
    final recorded = _inFlightByFile[index] ?? 0;
    final remaining = max(0, recorded - bytes);
    _inFlightBytes -= recorded - remaining;
    if (remaining == 0) {
      _inFlightByFile.remove(index);
    } else {
      _inFlightByFile[index] = remaining;
    }
  }

  void resetTransferMetrics() {
    _metricsClock
      ..stop()
      ..reset();
    _lastSample = 0;
    _inFlightBytes = 0;
    _inFlightByFile.clear();
    _sampleBytesByFile.clear();
    _fileRates.clear();
    speed = 0;
  }

  int _savedAhead(int index, Set<int> ends) => ends.fold(0, (bytes, end) {
    final start = max(offsets[index], parallelChunkStart(end));
    return bytes + max(0, end - start);
  });

  int fileProgress(int index) => min(
    entries[index].size,
    offsets[index] +
        (_inFlightByFile[index] ?? 0) +
        _savedAhead(index, completedChunks[index] ?? const <int>{}),
  );

  // Only batches too small for legacy parallel uploads can use the new
  // geometry. The manifest is immutable, including across a restart.
  // This size band never supported striped encrypted uploads in older builds.
  bool get shortRanges =>
      encrypted &&
      entries.length == 1 &&
      total >= smallWorkerMinimum &&
      total < compactParallelMinimum;

  bool get compactRanges =>
      encrypted &&
      total >= compactParallelMinimum &&
      total < streamUploadMinimum;

  int get parallelChunkBytes {
    if (shortRanges) return shortChunkSize;
    if (compactRanges) return compactChunkSize;
    return encrypted ? parallelChunkSize : plainParallelChunkSize;
  }

  int get progress => min(
    total,
    done +
        _inFlightBytes +
        completedChunks.entries.fold(
          0,
          (sum, entry) => sum + _savedAhead(entry.key, entry.value),
        ),
  );

  void recordChunk(int index, int end) {
    if (end <= offsets[index]) return;
    completedChunks.putIfAbsent(index, () => {}).add(end);
    advanceChunks(index);
  }

  void advanceChunks(int index) {
    final chunks = completedChunks[index];
    if (chunks == null) return;
    while (offsets[index] < entries[index].size) {
      final end = nextParallelChunkEnd(index, offsets[index]);
      if (!chunks.remove(end)) break;
      offsets[index] = end;
    }
    if (chunks.isEmpty) completedChunks.remove(index);
  }

  int nextParallelChunkEnd(int index, int start) {
    final boundary = (start ~/ parallelChunkBytes + 1) * parallelChunkBytes;
    final size = entries[index].size;
    return boundary < size ? boundary : size;
  }

  int parallelChunkStart(int end) =>
      (end - 1) ~/ parallelChunkBytes * parallelChunkBytes;

  late final int fileCount = entries.where((entry) => !entry.directory).length;
  // The manifest is fixed for a job, just like total and fileCount.
  // Dock, title and tooltip refresh frequently even for a 10,000-file batch.
  late final _roots = _describeRoots();
  ({int count, String? single}) _describeRoots() {
    var count = 0;
    String? name;
    for (final entry in entries) {
      if (entry.path.contains('/')) continue;
      count++;
      name = entry.path;
    }
    return (count: count, single: count == 1 ? name : null);
  }

  String? get singleRoot => _roots.single;
  late final String title = singleRoot ?? '${_roots.count} items';

  Map<String, Object?> toJson() => {
    'id': id,
    'token': token,
    'peer': peer.toJson(),
    'encrypted': encrypted,
    'incoming': incoming,
    if (receiverConnects) 'receiverConnects': true,
    if (autoResume && !state.terminal) 'autoResume': true,
    if (cancelNoticePending) 'cancelNoticePending': true,
    if (fileChoicePending) 'fileChoicePending': true,
    'state': state.name,
    'created': created.toIso8601String(),
    'entries': entries.map((entry) => entry.toJson(local: true)).toList(),
    'offsets': offsets,
    'error': error,
    if (receiveRoot != null) 'receiveRoot': receiveRoot,
    if (localBatch != null) 'localBatch': localBatch,
    if (copyStatus != null) 'copyStatus': copyStatus,
  };

  static Job fromJson(Map<String, dynamic> json) => Job(
    id: json['id'] as String,
    token: json['token'] as String,
    peer: Peer.fromJson(json['peer'] as Map<String, dynamic>),
    entries: (json['entries'] as List)
        .map(
          (entry) => Entry.fromJson(entry as Map<String, dynamic>, local: true),
        )
        .toList(),
    encrypted: json['encrypted'] as bool,
    incoming: json['incoming'] as bool,
    receiverConnects: json['receiverConnects'] == true,
    state: JobState.values.byName(json['state'] as String),
    created: DateTime.parse(json['created'] as String),
    offsets: List<int>.from(json['offsets'] as List),
    error: json['error'] as String?,
    receiveRoot: json['receiveRoot'] as String?,
    localBatch: json['localBatch'] as String?,
    copyStatus: json['copyStatus'] == 'Saving a copy…'
        ? 'Copy interrupted. Export the files from the inbox.'
        : json['copyStatus'] as String?,
    autoResume:
        // A preview used a separate offer type. Never resend it automatically
        // as a regular file transfer after an upgrade.
        json['chat'] != true &&
        json['autoResume'] == true &&
        !JobState.values.byName(json['state'] as String).terminal,
    cancelNoticePending:
        json['cancelNoticePending'] == true &&
        json['incoming'] == false &&
        json['state'] == 'cancelled',
    fileChoicePending:
        json['fileChoicePending'] == true &&
        json['incoming'] == true &&
        json['state'] == 'cancelled',
  );
}
