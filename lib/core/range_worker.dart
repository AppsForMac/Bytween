// Range workers return byte progress. Bundle receivers report only synced
// file prefixes. Neither becomes a checkpoint until the Dart journal commits.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'identity.dart';
import 'models.dart';
import 'native_transport.dart';

class _Bindings {
  _Bindings(DynamicLibrary lib)
    : startBundle = lib.providesSymbol('BytweenStartBundle')
          ? lib.lookupFunction<
              Int64 Function(Pointer<Utf8>),
              int Function(Pointer<Utf8>)
            >('BytweenStartBundle')
          : null,
      bundleSynced = lib.providesSymbol('BytweenBundleSynced')
          ? lib.lookupFunction<Int64 Function(Int64), int Function(int)>(
              'BytweenBundleSynced',
            )
          : null,
      start = lib
          .lookupFunction<
            Int64 Function(Pointer<Utf8>),
            int Function(Pointer<Utf8>)
          >('BytweenStart'),
      poll = lib
          .lookupFunction<Int64 Function(Int64, Int32), int Function(int, int)>(
            'BytweenPoll',
          );
  final int Function(Pointer<Utf8>) start;
  final int Function(Pointer<Utf8>)? startBundle;
  final int Function(int, int) poll;
  final int Function(int)? bundleSynced;
}

_Bindings? _load() {
  final lib = nativeTransport;
  if (lib == null) return null;
  try {
    return _Bindings(lib);
  } on ArgumentError {
    return null;
  }
}

final _bindings = _load();
int completedWorkerRanges = 0;
// Optional diagnostics contain only a stage and a result, never a ticket.
void Function(String cause)? onWorkerFailure;
bool get hasRangeWorkers => _bindings != null;

bool get hasDocumentWorkers =>
    nativeTransport?.providesSymbol('BytweenDocumentRanges') == true;

bool get hasBundleWorkers => _bindings?.startBundle != null;

// Only for fresh, approved staging files on supported local platforms.
// Never infer a completed range from the initial length.
int initialRangeBytes({
  required bool windows,
  required bool linuxX64,
  required int size,
}) {
  if (!windows && !linuxX64) return 0;
  if (size < (windows ? dualRangeMinimum : parallelFileMinimum)) return 0;
  const window = parallelChunkWindow * parallelChunkSize;
  return size < window ? size : window;
}

int newRangeBytes(int size) => initialRangeBytes(
  windows: Platform.isWindows,
  linuxX64: Platform.isLinux && Abi.current() == Abi.linuxX64,
  size: size,
);

bool isDrivePath(String path) => RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(path);

final _driveType = DynamicLibrary.open('kernel32.dll')
    .lookupFunction<
      Uint32 Function(Pointer<Utf16>),
      int Function(Pointer<Utf16>)
    >('GetDriveTypeW');

// Use independent flushes for shares, removable media and unknown drives.
bool fixedRangeDrive(String path) {
  if (!Platform.isWindows || !isDrivePath(path)) return false;
  try {
    final root = '${path.substring(0, 2)}\\';
    return using(
      (arena) =>
          _driveType(root.toNativeUtf16(allocator: arena)) ==
          3 /* DRIVE_FIXED */,
    );
  } on ArgumentError {
    return false;
  }
}

typedef _FlushRequest = ({Future<void> Function() sync, Completer<int> done});

/// Per receiver, only for disjoint native writes to one Windows staging file.
/// Callers keep their writable handles open from before worker startup until
/// the returned future settles. The receiver excludes replacement or restart
/// during that interval. A new Job never inherits a previous session's flush.
class RangeFlushes {
  final _active = <(Job, String), List<_FlushRequest>>{};
  int _serial = 0;
  Future<void>? _tick;

  // Share the existing polling interval. Each worker still checks its own
  // stop flag and result, and never waits for another worker to finish.
  Future<void> nextPoll() =>
      _tick ??= Future<void>.delayed(const Duration(milliseconds: 3), () {
        _tick = null;
      });

  Future<int> submit(Job job, String path, Future<void> Function() sync) {
    final key = (job, path);
    final queue = _active.putIfAbsent(key, () => []);
    final done = Completer<int>();
    queue.add((sync: sync, done: done));
    // Let all the ready listeners on this tick report their completions
    // before sealing the first group. Never wait for the next tick.
    if (queue.length == 1) {
      scheduleMicrotask(() => unawaited(_drain(key, queue)));
    }
    return done.future;
  }

  Future<void> _drain((Job, String) key, List<_FlushRequest> queue) async {
    while (queue.isNotEmpty) {
      // FlushFileBuffers covers buffered writes to the file. Seal the
      // group BEFORE submission. Later completions need a fresh barrier.
      final count = queue.length;
      final group = ++_serial;
      try {
        await queue.first.sync();
      } catch (error, stack) {
        // A writeback error can affect other ranges on this same file.
        // Fail all waiting requests. Never acknowledge a failed barrier.
        for (final request in queue) {
          request.done.completeError(error, stack);
        }
        break;
      }
      for (final request in queue.take(count)) {
        request.done.complete(group);
      }
      queue.removeRange(0, count);
    }
    _active.remove(key);
  }
}

Future<int> sizeNewRangeFile(String path, int bytes) async {
  if (bytes <= 0 ||
      newRangeBytes(bytes) != bytes ||
      (Platform.isWindows && !isDrivePath(path))) {
    return 0;
  }
  const prepare = 'BytweenPrepareNewOutput';
  const legacy = 'BytweenSizeNewOutput';
  final symbol = nativeTransport?.providesSymbol(prepare) == true
      ? prepare
      : legacy;
  if (symbol == legacy &&
      (!Platform.isWindows ||
          nativeTransport?.providesSymbol(legacy) != true)) {
    return 0;
  }
  return Isolate.run(() => _sizeNew(path, bytes, symbol));
}

int _sizeNew(String path, int bytes, String symbol) {
  final create = nativeTransport!
      .lookupFunction<
        Int32 Function(Pointer<Utf8>, Int64),
        int Function(Pointer<Utf8>, int)
      >(symbol);
  final mode = using(
    (arena) => create(path.toNativeUtf8(allocator: arena), bytes),
  );
  if (mode != 1 && mode != 2) {
    throw FileSystemException('Could not prepare new receiving file.', path);
  }
  return mode;
}

// Native poll results. Older libraries only distinguish a generic timeout.
// Keep the wire field optional and diagnostics restricted to known labels.
enum WorkerDeadline {
  unknown(-4),
  accept(-5),
  auth(-6),
  payload(-7);

  const WorkerDeadline(this.code);
  final int code;

  static WorkerDeadline? decode(int status) {
    for (final stage in values) {
      if (stage.code == status) return stage;
    }
    return null;
  }
}

String workerFallbackCause(Object? deadline, Object? phase) {
  if (deadline != true) return 'fallback';
  for (final stage in WorkerDeadline.values) {
    if (stage != WorkerDeadline.unknown && stage.name == phase) {
      return 'receiverDeadlineFallback.${stage.name}';
    }
  }
  return 'receiverDeadlineFallback';
}

class RangeWorker {
  RangeWorker._(this.id);
  final int id;
  bool bundleFailed = false;
  WorkerDeadline? deadline;
  int get port => id & 65535;

  // This optional snapshot leaves the normal terminal poll to finish().
  int get syncedBundleBytes => _bindings?.bundleSynced?.call(id) ?? 0;

  static int _next = 0;
  static RangeWorker? open({
    File? file,
    int? documentFd,
    List<Map<String, Object>>? files,
    required String host,
    required String ticket,
    required int offset,
    required int length,
    required bool encrypted,
    Identity? receiver,
    Peer? peer,
    int port = 0,
  }) {
    if (documentFd != null &&
        (documentFd < 3 ||
            !encrypted ||
            receiver != null ||
            file == null ||
            !hasDocumentWorkers)) {
      return null;
    }
    if ((file == null) == (files == null)) return null;
    if (Platform.isWindows) {
      // Network shares and device paths use the existing Dart transport.
      if (file != null && !isDrivePath(file.absolute.path)) return null;
      if (files != null &&
          files.any((item) => !isDrivePath(item['path'] as String? ?? ''))) {
        return null;
      }
    }
    if (files != null && (!encrypted || !hasBundleWorkers)) return null;
    if (!hasRangeWorkers || !isLocal(host) || !isId(ticket)) return null;
    if (receiver == null &&
        (peer == null ||
            peer.host != host ||
            !isPin(peer.pin) ||
            port < 1024 ||
            port > 65535)) {
      return null;
    }
    const tvLab = bool.fromEnvironment('TV_LAB');
    for (var i = 0; i < (tvLab && receiver != null ? 12 : 1); i++) {
      final bytes = utf8.encode(
        jsonEncode({
          if (documentFd != null)
            'fd': documentFd
          else if (file != null)
            'path': file.absolute.path,
          'files': ?files,
          'host': host,
          'offset': offset,
          'length': length,
          'ticket': ticket,
          'plain': !encrypted,
          'port': receiver != null && tvLab ? 47500 + (_next++ % 12) : port,
          if (receiver != null) ...{
            'cert': receiver.certificate,
            'key': receiver.privateKey,
          },
          if (peer != null) 'pin': peer.pin,
        }),
      );
      final raw = calloc<Uint8>(bytes.length + 1);
      try {
        raw.asTypedList(bytes.length).setAll(0, bytes);
        final start = files == null
            ? _bindings!.start
            : _bindings!.startBundle!;
        final id = start(raw.cast());
        if (id > 0) return RangeWorker._(id);
      } finally {
        raw.asTypedList(bytes.length).fillRange(0, bytes.length, 0);
        calloc.free(raw);
      }
    }
    return null;
  }

  Future<bool> finish(
    bool Function() stopped,
    void Function(int) progress, {
    RangeFlushes? cadence,
  }) async {
    var previous = 0;
    var done = false;
    try {
      while (true) {
        final n = _bindings!.poll(id, stopped() ? 1 : 0);
        if (n < 0) {
          done = true;
          bundleFailed = n == -3;
          deadline = WorkerDeadline.decode(n);
          if (n == -1) {
            completedWorkerRanges++;
          } else {
            onWorkerFailure?.call(
              deadline != null
                  ? 'deadline'
                  : n == -3
                  ? 'bundle'
                  : 'lane',
            );
          }
          return n == -1;
        }
        if (n > previous) {
          progress(n - previous);
          previous = n;
        }
        await (cadence?.nextPoll() ??
            Future<void>.delayed(const Duration(milliseconds: 3)));
      }
    } finally {
      if (!done) {
        while (_bindings!.poll(id, 1) >= 0) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      }
    }
  }
}

// One logical range still has exactly one durable acknowledgement. Helpers
// own disjoint slices of it and never create independent resume records.
int rangeParts(Job job, int length, {required bool parallel}) {
  if (!job.encrypted ||
      job.entries.length != 1 ||
      length < smallWorkerMinimum) {
    return 1;
  }
  if (!parallel) return job.total < compactParallelMinimum ? 4 : 1;
  if (job.compactRanges || job.total < mediumParallelMinimum) return 2;
  return 1;
}

({int offset, int length}) rangeSlice(
  int offset,
  int length,
  int i,
  int parts,
) {
  if ((parts != 1 && parts != 2 && parts != 4) ||
      i < 0 ||
      i >= parts ||
      length < parts ||
      offset < 0 ||
      length > maxTransferRange) {
    throw ArgumentError('Invalid worker slice');
  }
  final start = length * i ~/ parts;
  return (offset: offset + start, length: length * (i + 1) ~/ parts - start);
}

typedef LaneEndpoint = ({int port, String ticket});

List<LaneEndpoint>? readLanes(HttpHeaders headers, int parts) {
  final result = <LaneEndpoint>[];
  final used = <String>{};
  for (var i = 0; i < parts; i++) {
    final suffix = i == 0 ? '' : '-$i';
    final port = int.tryParse(headers.value('x-bytween-lane$suffix') ?? '');
    final ticket = headers.value('x-bytween-ticket$suffix');
    if (port == null ||
        port < 1024 ||
        port > 65535 ||
        ticket == null ||
        !isId(ticket) ||
        !used.add(ticket)) {
      return null;
    }
    result.add((port: port, ticket: ticket));
  }
  return result;
}

// All workers must have exited before fallback, retry or checkpoint. On
// partial allocation failure cancel already-open listeners before returning.
class RangeGroup {
  final _workers = <RangeWorker>[];
  WorkerDeadline? get deadline =>
      _workers.map((w) => w.deadline).nonNulls.firstOrNull;
  final endpoints = <LaneEndpoint>[];
  static Future<RangeGroup?> open({
    required File file,
    int? documentFd,
    required String host,
    required int offset,
    required int length,
    required bool encrypted,
    required int parts,
    Identity? receiver,
    Peer? peer,
    List<LaneEndpoint>? targets,
  }) async {
    if ((parts != 1 && parts != 2 && parts != 4) ||
        (!encrypted && parts != 1) ||
        (receiver == null) == (peer == null) ||
        (receiver != null && targets != null) ||
        (peer != null && targets?.length != parts)) {
      return null;
    }
    final group = RangeGroup();
    var complete = false;
    try {
      for (var i = 0; i < parts; i++) {
        final slice = rangeSlice(offset, length, i, parts);
        final ticket = targets == null ? secret() : targets[i].ticket;
        final worker = RangeWorker.open(
          file: file,
          documentFd: documentFd,
          host: host,
          ticket: ticket,
          offset: slice.offset,
          length: slice.length,
          encrypted: encrypted,
          receiver: receiver,
          peer: peer,
          port: targets?[i].port ?? 0,
        );
        if (worker == null) return null;
        group._workers.add(worker);
        group.endpoints.add((port: worker.port, ticket: ticket));
      }
      complete = true;
      return group;
    } finally {
      if (!complete) await group.finish(() => true, (_) {});
    }
  }

  Future<bool> finish(
    bool Function() stopped,
    void Function(int) progress, {
    RangeFlushes? cadence,
  }) async {
    var failed = false;
    Future<void> run(RangeWorker w) async {
      var ok = false;
      try {
        ok = await w.finish(
          () => failed || stopped(),
          progress,
          cadence: cadence,
        );
      } finally {
        if (!ok) failed = true;
      }
    }

    await Future.wait(_workers.map(run));
    return !failed;
  }
}
