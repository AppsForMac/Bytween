import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import 'models.dart';
import 'file_staging.dart';

// Keep JSON parsing and path validation off the UI isolate for large
// manifests. Pass only the bytes, never the journal or its pending writes.
Job _decodeRecord(Uint8List bytes) {
  final job = Job.fromJson(
    jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
  );
  if (!isId(job.id) || job.offsets.length != job.entries.length) {
    throw const FormatException('Invalid checkpoint');
  }
  if (job.receiveRoot != null || job.localBatch != null) {
    if (!job.incoming ||
        !p.isAbsolute(job.receiveRoot ?? '') ||
        !isId(job.localBatch ?? '')) {
      throw const FormatException('Invalid receive location');
    }
  }
  Entry.validate(job.entries);
  for (var i = 0; i < job.offsets.length; i++) {
    if (job.offsets[i] < 0 || job.offsets[i] > job.entries[i].size) {
      throw const FormatException('Invalid checkpoint offset');
    }
  }
  return job;
}

Future<Job> _decodeLargeRecord(Uint8List bytes) =>
    Isolate.run(() => _decodeRecord(bytes), debugName: 'Restore transfer');

// Isolate.run snapshots the job when dispatching it. The per-file queue
// still waits for the flushed, atomic rename before starting another save.
Future<void> _writeLargeRecord(String path, Job job) => Isolate.run(
  () => saveJson(File(path), job.toJson()),
  debugName: 'Save transfer',
);

// Lab only. No paths, file contents or transfer identifiers are exposed.
int Function()? journalClockMicros;

// An unavailable diagnostic clock must never turn a durable save into an
// error. A zero timestamp invalidates the lab trace instead.
int _journalStamp() {
  try {
    return journalClockMicros?.call() ?? 0;
  } catch (_) {
    return 0;
  }
}

void Function(
  int records,
  int waitUs,
  int flushUs,
  int elapsedUs,
  int added,
  int shared,
  int syncStart,
  int syncEnd,
)?
onJournalBatch;

final _queueClock = Stopwatch()..start();

// Only the first write on an idle queue may wait. A stalled or cancelled
// sibling cannot extend the original deadline. Opening this gate only starts
// the append, never the acknowledgement.
class _BundleJoin {
  _BundleJoin() {
    _deadline = Timer(const Duration(milliseconds: 2), () => ready.complete());
  }

  final ready = Completer<void>();
  late final Timer _deadline;
  int _arrivals = 1;

  void arrive(int activeBundles) {
    if (!ready.isCompleted && ++_arrivals >= activeBundles) {
      _deadline.cancel();
      ready.complete();
    }
  }
}

// A single queue entry may cover one range or a whole bundle.
// Freeze the prefix before encoding. No later completion can enter that write.
typedef _PendingCheckpoint = ({
  List<(int, int)> records,
  List<int> Function()? additional,
  void Function()? beforeSeal,
  int queued,
  Completer<void> result,
});

class Journal {
  Journal(this.root, this.received);

  final Directory root;
  final Directory received;
  Directory? selectedFolder;
  Directory? _downloads;
  Directory get defaultFolder => _downloads ?? received;
  Directory get saveFolder => selectedFolder ?? defaultFolder;

  // Resolve the system Downloads location (including redirected folders)
  // without creating a public folder until the first acceptance or Open.
  Future<void> configureDownloads(Directory? downloads) async {
    _downloads = null;
    if (downloads == null || !p.isAbsolute(downloads.path)) return;
    try {
      if (!await downloads.exists()) return;
      final folder = Directory(
        p.join(await downloads.resolveSymbolicLinks(), 'Bytween'),
      );
      final type = await FileSystemEntity.type(folder.path, followLinks: false);
      if (type == FileSystemEntityType.notFound ||
          type == FileSystemEntityType.directory) {
        _downloads = folder;
      }
    } on FileSystemException {
      // Keep the private inbox when the system folder cannot be resolved.
    }
  }

  Future<Directory> prepareSaveFolder() async {
    final folder = saveFolder;
    if (identical(folder, _downloads)) {
      await folder.create();
      if (await FileSystemEntity.type(folder.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw FileSystemException('Unsafe download folder.', folder.path);
      }
    } else if (identical(folder, received)) {
      await received.create(recursive: true);
    } else if (!await folder.exists()) {
      throw FileSystemException('Save folder unavailable.', folder.path);
    }
    return folder;
  }

  String _root(Job job) => job.receiveRoot ?? received.path;

  // Keep both the staging folder and the final batch on the selected volume.
  // A sender must never choose the name of a directory we may remove.
  Future<void> selectDestination(Job job) async {
    if (identical(saveFolder, received)) return;
    final folder = await prepareSaveFolder();
    job.receiveRoot = folder.path;
    job.localBatch = secret();
  }

  final _checkpointWrites = <String, List<_PendingCheckpoint>>{};

  Directory get _records => Directory(p.join(root.path, 'transfers'));
  Directory get imports => Directory(p.join(root.path, 'imports'));
  Directory get documents => Directory(p.join(root.path, 'document-sources'));
  Directory partial(Job job) => job.localBatch == null
      ? Directory(p.join(received.path, '.incoming', job.id))
      : Directory(p.join(_root(job), '.bytween-${job.localBatch}'));
  Directory completedPartial(Job job) =>
      Directory(p.join(_root(job), 'Recovered [${job.localBatch ?? job.id}]'));
  Directory _stagedRecovery(Job job) => Directory(
    p.join(
      p.dirname(partial(job).path),
      job.localBatch == null
          ? 'recovery-${job.id}'
          : '.bytween-recovery-${job.localBatch}',
    ),
  );

  Future<Directory?> copyCompletedFiles(
    Job job, {
    bool recovering = false,
  }) async {
    final source = partial(job);
    if (!await source.exists()) return null;
    final entries = [
      for (final (index, entry) in job.entries.indexed)
        if (job.fileComplete(index)) entry,
    ];
    if (entries.isEmpty) return null;

    final target = recovering
        ? _stagedRecovery(job)
        : Directory(
            p.join(
              _root(job),
              '${cleanName(job.title)} (completed) [${secret(6)}]',
            ),
          );
    final temporary = await Directory(p.dirname(source.path))
        .createTemp('export-');
    try {
      for (final entry in entries) {
        final original = File(safePath(source.path, entry.path));
        final copy = File(safePath(temporary.path, entry.path));
        if (await original.length() != entry.size) {
          throw FileSystemException(
            'A completed file is missing data.',
            entry.path,
          );
        }
        await copy.parent.create(recursive: true);
        if (recovering && linkRecovery(original.path, copy.path)) continue;
        await original.copy(copy.path);
        if (entry.modified != null) {
          await copy.setLastModified(
            DateTime.fromMillisecondsSinceEpoch(entry.modified!),
          );
        }
      }
      if (recovering && await target.exists()) {
        await target.delete(recursive: true);
      }
      return await temporary.rename(target.path);
    } finally {
      if (await temporary.exists()) await temporary.delete(recursive: true);
    }
  }

  Future<Directory> publishRecovery(Job job) async {
    final stage = _stagedRecovery(job);
    final target = completedPartial(job);
    // An earlier version may have published a snapshot before saving the job.
    final updated = Directory(
      p.join(_root(job), 'Recovered (updated) [${job.localBatch ?? job.id}]'),
    );
    if (!await stage.exists()) return await updated.exists() ? updated : target;
    return stage.rename(await target.exists() ? updated.path : target.path);
  }

  Future<void> finishCancellation(Job job) async {
    if (job.fileChoicePending) return;
    if (job.state == JobState.cancelledKept) {
      await publishRecovery(job);
    } else {
      await discardStagedRecovery(job);
    }
    final folder = partial(job);
    if (await folder.exists()) await folder.delete(recursive: true);
    await clearCheckpoints(job);
  }

  Future<void> discardStagedRecovery(Job job) async {
    final stage = _stagedRecovery(job);
    if (await stage.exists()) await stage.delete(recursive: true);
  }

  Directory destination(Job job) => Directory(
    p.join(_root(job), '${cleanName(job.title)} [${job.localBatch ?? job.id}]'),
  );

  Future<void> initialize() async {
    // The three paths can share a missing parent. Recursive creation is
    // idempotent. Drain every operation, including when one path is blocked.
    await Future.wait([
      _records.create(recursive: true),
      received.create(recursive: true),
      imports.create(recursive: true),
    ]);
  }

  /// Overlap an independent, read-only startup lookup with the directory
  /// checks. Never create or replace an identity until both have succeeded.
  Future<T> initializeWith<T>(FutureOr<T> Function() readExisting) async {
    late final T result;
    await Future.wait<void>([
      initialize(),
      Future<T>.sync(readExisting).then<void>((value) {
        result = value;
      }),
    ]);
    return result;
  }

  File _record(Job job) => File(
    p.join(_records.path, '${job.incoming ? 'in' : 'out'}-${job.id}.json'),
  );

  // Keep deletion in the same queue as saves. Otherwise the atomic rename
  // of a pending save could bring a cleared history item back on restart.
  final _writes = <String, Future<void>>{};
  Future<void> _inOrder(Job job, Future<void> Function(File) action) async {
    final file = _record(job);
    final previous = _writes[file.path];
    final next = () async {
      if (previous != null) await previous.catchError((Object _) {});
      await action(file);
    }();
    _writes[file.path] = next;
    try {
      await next;
    } finally {
      if (identical(_writes[file.path], next)) _writes.remove(file.path);
    }
  }

  // create() and run() can request the identical outgoing waiting record.
  // Only reuse our own successful flush, once, within the per-file queue.
  // Never infer a durable checkpoint from the path or job id alone.
  final _waiting = Expando<Uint8List>();

  Future<void> write(Job job) => _inOrder(job, (file) async {
    final prior = _waiting[job];
    _waiting[job] = null;
    if (job.entries.length >= 1500) {
      return _writeLargeRecord(file.path, job);
    }
    if (job.incoming || job.state != JobState.waiting || job.autoResume) {
      return saveJson(file, job.toJson());
    }
    final bytes = utf8.encode(jsonEncode(job.toJson()));
    if (prior != null &&
        _equalBytes(prior, bytes) &&
        await _matchesRecord(file, bytes)) {
      return;
    }
    await _saveBytes(file, bytes);
    if (bytes.length <= 128 * 1024) _waiting[job] = bytes;
  });

  static bool _equalBytes(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static Future<bool> _matchesRecord(File file, Uint8List bytes) async {
    try {
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return false;
      }
      final handle = await file.open();
      try {
        return _equalBytes(bytes, await handle.read(bytes.length + 1));
      } finally {
        await handle.close();
      }
    } on FileSystemException {
      // The regular atomic save must succeed before an offer can leave.
      return false;
    }
  }

  Future<void> remove(Job job) => _inOrder(job, (file) async {
    _waiting[job] = null;
    await clearCheckpoints(job);
    await file.delete();
  });

  File _checkpoints(Job job) =>
      File(p.join(_records.path, 'in-${job.id}.offsets'));

  static const _chunkRecord = 1 << 31;
  // A previous reader sees an out-of-bounds index and stops safely. It must
  // never interpret an 8 MiB tail as a complete 32 MiB range after downgrade.
  static const _compact = 1 << 30;
  // A separate marker keeps older readers from interpreting a 2 MiB tail
  // as an entire file. They stop at the unfamiliar record instead.
  static const _short = 1 << 29;
  int _layout(Job job) => job.shortRanges
      ? _short
      : job.compactRanges
      ? _compact
      : 0;

  // The receiver flushes the file data before appending this fixed-size record.
  // Validation during replay discards an incomplete final record after a crash.
  Future<void> acknowledge(Job job, int index, int offset) =>
      _recordCheckpoint(job, index, offset);

  // A bundle submits its entire synced and closed prefix together.
  // Each upload has only one such submission outstanding. Count submissions,
  // not files, so a single large batch cannot open the gate by itself.
  final _joining = <String, _BundleJoin>{};

  Future<List<int>> acknowledgeBundle(
    Job job,
    List<int> batch, {
    required int activeBundles,
    // Synchronously invite other ready bundles on this job. A callback
    // must enqueue immediately or leave its prefix for a later write.
    void Function()? beforeSeal,
    List<int> Function()? additional,
  }) async {
    if (batch.isEmpty) return const [];
    final records = [for (final i in batch) (i, job.entries[i].size)];
    _joining[job.id]?.arrive(activeBundles);
    await _enqueue(
      job,
      records,
      join: activeBundles > 1,
      beforeSeal: beforeSeal,
      additional: additional,
    );
    return [for (final record in records) record.$1];
  }

  Future<void> acknowledgeChunk(Job job, int index, int end) =>
      _recordCheckpoint(job, index | _chunkRecord | _layout(job), end);

  Future<void> discardChunks(Job job, int index) async {
    // Preserve the contiguous prefix before recording that a legacy upload
    // may truncate and overwrite the out-of-order data beyond it.
    await acknowledge(job, index, job.offsets[index]);
    await _recordCheckpoint(job, index | _chunkRecord, 0);
    job.completedChunks.remove(index);
  }

  Future<void> _recordCheckpoint(Job job, int index, int offset) =>
      _enqueue(job, [(index, offset)]);

  Future<void> _enqueue(
    Job job,
    List<(int, int)> records, {
    bool join = false,
    void Function()? beforeSeal,
    List<int> Function()? additional,
  }) {
    final queue = _checkpointWrites.putIfAbsent(job.id, () => []);
    final result = Completer<void>();
    queue.add((
      records: records,
      beforeSeal: beforeSeal,
      additional: additional,
      queued: onJournalBatch == null ? 0 : _queueClock.elapsedMicroseconds,
      result: result,
    ));
    if (queue.length == 1) {
      unawaited(_flushCheckpoints(job, queue, join));
    }
    return result.future;
  }

  Future<void> _flushCheckpoints(
    Job job,
    List<_PendingCheckpoint> queue,
    bool join,
  ) async {
    final file = _checkpoints(job);
    final observe = job.entries.length > 1 ? onJournalBatch : null;
    final clock = observe == null ? null : (Stopwatch()..start());

    if (join) {
      final group = _joining[job.id] = _BundleJoin();
      await group.ready.future;
      _joining.remove(job.id);
    }
    while (queue.isNotEmpty) {
      var count = queue.length;
      final start = clock?.elapsedMicroseconds ?? 0;
      final waitUs = observe == null
          ? 0
          : _queueClock.elapsedMicroseconds - queue.first.queued;
      var syncStart = 0, syncEnd = 0;
      var syncUs = 0, recordCount = 0, added = 0, shared = 0;
      try {
        final handle = await file.open(mode: FileMode.append);
        try {
          final previousLength = await handle.length();
          // A sibling may have a short, durable prefix below its normal
          // threshold. Take one snapshot, with no wait and no recursive
          // invitations. Every new submission shares this write's outcome.
          final pending = queue.length;
          try {
            for (var i = 0; i < pending; i++) {
              final invite = queue[i].beforeSeal;
              if (invite != null) {
                invite();
                break;
              }
            }
          } finally {
            count = queue.length;
          }
          for (var i = pending; i < count; i++) {
            shared += queue[i].records.length;
          }

          // Files can finish syncing while another batch is flushing or
          // this file is opening. Include only newly closed, gap-free files.
          // Never wait for another payload or grow a write once submitted.
          for (final item in queue.take(count)) {
            final more = item.additional?.call();
            if (more != null) {
              for (final i in more) {
                item.records.add((i, job.entries[i].size));
              }
              added += more.length;
            }
            recordCount += item.records.length;
          }
          final bytes = Uint8List(recordCount * 16);
          var cursor = 0;
          for (final item in queue.take(count)) {
            for (final (index, offset) in item.records) {
              final payload = Uint8List.sublistView(bytes, cursor, cursor + 16);
              final record = ByteData.sublistView(payload)
                ..setUint32(0, index)
                ..setUint64(4, offset);
              record.setUint32(12, _checksum(payload));
              cursor += 16;
            }
          }
          try {
            await handle.writeFrom(bytes);
            final before = clock?.elapsedMicroseconds ?? 0;
            syncStart = observe == null ? 0 : _journalStamp();
            await handle.flush();
            syncEnd = observe == null ? 0 : _journalStamp();
            syncUs = (clock?.elapsedMicroseconds ?? 0) - before;
          } catch (_) {
            await handle.truncate(previousLength);
            rethrow;
          }
        } finally {
          await handle.close();
        }
        for (final checkpoint in queue.take(count)) {
          checkpoint.result.complete();
        }
      } catch (error, stack) {
        for (final checkpoint in queue.take(count)) {
          checkpoint.result.completeError(error, stack);
        }
      }
      queue.removeRange(0, count);
      if (observe != null && clock != null) {
        final elapsed = clock.elapsedMicroseconds - start;
        // Diagnostics must never strand pending checkpoint completions.
        Zone.current.runGuarded(
          () => observe(
            recordCount,
            waitUs,
            syncUs,
            elapsed,
            added,
            shared,
            syncStart,
            syncEnd,
          ),
        );
      }
    }
    _checkpointWrites.remove(job.id);
  }

  Future<void> clearCheckpoints(Job job) async {
    if (!job.incoming) return;
    final file = _checkpoints(job);
    if (await file.exists()) await file.delete();
  }

  Future<void> _replay(Job job) async {
    final file = _checkpoints(job);
    if (!await file.exists()) return;
    final handle = await file.open(mode: FileMode.append);
    try {
      await handle.setPosition(0);
      var validLength = 0;
      final length = await handle.length();
      while (validLength + 16 <= length) {
        final bytes = await handle.read(16);
        if (bytes.length != 16) break;
        final record = ByteData.sublistView(bytes);
        final tag = record.getUint32(0);
        final chunk = (tag & _chunkRecord) != 0;
        final layout = tag & (_compact | _short);
        final index = tag & ~(_chunkRecord | _compact | _short);
        final offset = record.getUint64(4);
        if (layout != (chunk && offset != 0 ? _layout(job) : 0) ||
            record.getUint32(12) != _checksum(bytes) ||
            index >= job.entries.length ||
            offset < 0 ||
            offset > job.entries[index].size) {
          break;
        }
        if (!chunk) {
          if (offset > job.offsets[index]) job.offsets[index] = offset;
        } else if (offset == 0) {
          job.completedChunks.remove(index);
        } else if (job.nextParallelChunkEnd(index, offset - 1) != offset) {
          break;
        } else {
          job.completedChunks.putIfAbsent(index, () => {}).add(offset);
        }
        validLength += 16;
      }
      if (length != validLength) await handle.truncate(validLength);
      for (final index in job.completedChunks.keys.toList()) {
        job.completedChunks[index]!.removeWhere(
          (end) => end <= job.offsets[index],
        );
        job.advanceChunks(index);
      }
    } finally {
      await handle.close();
    }
  }

  int _checksum(Uint8List bytes) => ByteData.sublistView(
    Uint8List.fromList(
      crypto.sha256.convert(Uint8List.sublistView(bytes, 0, 12)).bytes,
    ),
  ).getUint32(0);

  // Run only before the first draft can be created. Never follow links or
  // discard data when a transfer record might be missing or unreadable.
  Future<void> _cleanDrafts(List<Job> jobs) async {
    final used = <String>{};
    for (final job in jobs.where((j) => !j.incoming && !j.state.terminal)) {
      for (final entry in job.entries) {
        final source = entry.source;
        if (source == null || !p.isWithin(imports.path, source)) continue;
        used.add(p.split(p.relative(source, from: imports.path)).first);
      }
    }
    final uuid = RegExp(
      r'^[a-fA-F0-9]{8}(-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}$',
    );
    try {
      if (await FileSystemEntity.type(imports.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        return;
      }
      await for (final dir in imports.list(followLinks: false)) {
        final id = p.basename(dir.path);
        if (dir is! Directory ||
            used.contains(id) ||
            !(isId(id) || uuid.hasMatch(id))) {
          continue;
        }
        try {
          await dir.delete(recursive: true);
        } on FileSystemException {
          // A locked file can be retried at next launch.
        }
      }
    } on FileSystemException {
      return;
    }
  }

  Future<List<Job>> read({
    bool cleanDrafts = false,
    Future<void> Function(Set<String>)? cleanDocuments,
  }) async {
    final jobs = <Job>[];
    final unreadable = <String>[];
    await for (final entity in _records.list(followLinks: false)) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      Job job;
      try {
        // Reading bytes keeps malformed UTF-8 distinct from storage errors.
        final bytes = await entity.readAsBytes();
        job = bytes.length < 128 * 1024
            ? _decodeRecord(bytes)
            : await _decodeLargeRecord(bytes);
      } on FormatException {
        unreadable.add(p.basename(entity.path));
        continue;
      } on TypeError {
        unreadable.add(p.basename(entity.path));
        continue;
      } on ArgumentError {
        unreadable.add(p.basename(entity.path));
        continue;
      }
      if (job.incoming) {
        try {
          if (job.state.isCancelled) {
            await finishCancellation(job);
          } else {
            await discardStagedRecovery(job);
          }
        } on FileSystemException {
          // Keep the history available if the operating system blocks cleanup.
        }
      }
      if (job.incoming && !job.state.terminal) await _replay(job);
      if (!job.state.terminal &&
          job.incoming &&
          await destination(job).exists()) {
        job.state = JobState.complete;
        job.error = null;
        await write(job);
      } else if (job.state == JobState.waiting ||
          job.state == JobState.sending ||
          job.state == JobState.receiving) {
        job.state = JobState.interrupted;
        await write(job);
      }
      jobs.add(job);
    }
    if (unreadable.isEmpty) {
      if (cleanDrafts) await _cleanDrafts(jobs);
      if (cleanDocuments != null) {
        final retained = <String>{};
        for (final job in jobs.where((j) => !j.incoming && !j.state.terminal)) {
          for (final entry in job.entries) {
            final source = entry.source;
            if (source != null && p.isWithin(documents.path, source)) {
              retained.add(
                p.split(p.relative(source, from: documents.path)).first,
              );
            }
          }
        }
        await cleanDocuments(retained);
      }
    }
    if (unreadable.isNotEmpty) {
      // Keep unrelated transfers available and preserve the unreadable records.
      stderr.writeln(
        'Bytween could not read ${unreadable.length} transfer records.',
      );
    }
    return jobs..sort((a, b) => b.created.compareTo(a.created));
  }
}

/// Rate-limits progress callbacks to about ten per second. A call inside the
/// interval schedules one trailing call, so the last progress always shows.
class UpdateThrottle {
  UpdateThrottle(
    this.callback, {
    this.interval = const Duration(milliseconds: 100),
  });

  final void Function() callback;
  final Duration interval;
  final _clock = Stopwatch()..start();
  int? _last;
  Timer? _trailing;

  void call() {
    if (_trailing != null) return;
    final now = _clock.elapsedMilliseconds;
    final last = _last;
    final wait = last == null ? 0 : interval.inMilliseconds - (now - last);
    if (wait <= 0) {
      _last = now;
      callback();
      return;
    }
    _trailing = Timer(Duration(milliseconds: wait), () {
      _trailing = null;
      _last = _clock.elapsedMilliseconds;
      callback();
    });
  }

  /// Drops a scheduled trailing call (the caller reports the state itself).
  void cancel() {
    _trailing?.cancel();
    _trailing = null;
  }
}

Future<void> saveJson(File target, Object? data) async =>
    _saveBytes(target, utf8.encode(jsonEncode(data)));

Future<void> _saveBytes(File target, Uint8List bytes) async {
  final temporary = File('${target.path}.tmp');
  await temporary.writeAsBytes(bytes, flush: true);
  await temporary.rename(target.path);
}
