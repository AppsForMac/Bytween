import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import 'models.dart';

class Journal {
  Journal(this.root, this.received);

  final Directory root;
  final Directory received;
  final _checkpointWrites =
      <String, List<({int index, int offset, Completer<void> result})>>{};

  Directory get _records => Directory(p.join(root.path, 'transfers'));
  Directory get imports => Directory(p.join(root.path, 'imports'));
  Directory get documents => Directory(p.join(root.path, 'document-sources'));
  Directory partial(Job job) =>
      Directory(p.join(received.path, '.incoming', job.id));
  Directory completedPartial(Job job) =>
      Directory(p.join(received.path, 'Recovered [${job.id}]'));
  Directory _stagedRecovery(Job job) =>
      Directory(p.join(p.dirname(partial(job).path), 'recovery-${job.id}'));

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
              received.path,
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
      p.join(received.path, 'Recovered (updated) [${job.id}]'),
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

  Directory destination(Job job) =>
      Directory(p.join(received.path, '${cleanName(job.title)} [${job.id}]'));

  Future<void> initialize() async {
    await _records.create(recursive: true);
    await received.create(recursive: true);
    await imports.create(recursive: true);
  }

  File _record(Job job) => File(
    p.join(_records.path, '${job.incoming ? 'in' : 'out'}-${job.id}.json'),
  );

  // A cancel can land while the sender is saving its last progress.
  // Serialize writes per record so an older snapshot cannot win at restart.
  final _writes = <String, Future<void>>{};
  Future<void> write(Job job) async {
    final file = _record(job);
    final previous = _writes[file.path];
    final next = () async {
      if (previous != null) await previous.catchError((Object _) {});
      await saveJson(file, job.toJson());
    }();
    _writes[file.path] = next;
    try {
      await next;
    } finally {
      if (identical(_writes[file.path], next)) _writes.remove(file.path);
    }
  }

  Future<void> remove(Job job) async {
    await clearCheckpoints(job);
    await _record(job).delete();
  }

  File _checkpoints(Job job) =>
      File(p.join(_records.path, 'in-${job.id}.offsets'));

  static const _chunkRecord = 1 << 31;
  // A previous reader sees an out-of-bounds index and stops safely. It must
  // never interpret an 8 MiB tail as a complete 32 MiB range after downgrade.
  static const _compact = 1 << 30;

  // The receiver flushes the file data before appending this fixed-size record.
  // Validation during replay discards an incomplete final record after a crash.
  Future<void> acknowledge(Job job, int index, int offset) =>
      _recordCheckpoint(job, index, offset);

  Future<void> acknowledgeChunk(Job job, int index, int end) =>
      _recordCheckpoint(
        job,
        index | _chunkRecord | (job.compactRanges ? _compact : 0),
        end,
      );

  Future<void> discardChunks(Job job, int index) async {
    // Preserve the contiguous prefix before recording that a legacy upload
    // may truncate and overwrite the out-of-order data beyond it.
    await acknowledge(job, index, job.offsets[index]);
    await _recordCheckpoint(job, index | _chunkRecord, 0);
    job.completedChunks.remove(index);
  }

  Future<void> _recordCheckpoint(Job job, int index, int offset) {
    final queue = _checkpointWrites.putIfAbsent(job.id, () => []);
    final result = Completer<void>();
    queue.add((index: index, offset: offset, result: result));
    if (queue.length == 1) unawaited(_flushCheckpoints(job, queue));
    return result.future;
  }

  Future<void> _flushCheckpoints(
    Job job,
    List<({int index, int offset, Completer<void> result})> queue,
  ) async {
    final file = _checkpoints(job);
    while (queue.isNotEmpty) {
      var count = queue.length;
      try {
        final handle = await file.open(mode: FileMode.append);
        try {
          final previousLength = await handle.length();
          // Concurrent uploads share one flush after each payload is durable.
          count = queue.length;
          final bytes = Uint8List(count * 16);
          for (var i = 0; i < count; i++) {
            final payload = Uint8List.sublistView(bytes, i * 16, (i + 1) * 16);
            final record = ByteData.sublistView(payload)
              ..setUint32(0, queue[i].index)
              ..setUint64(4, queue[i].offset);
            record.setUint32(12, _checksum(payload));
          }
          try {
            await handle.writeFrom(bytes);
            await handle.flush();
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
        final compact = (tag & _compact) != 0;
        final index = tag & ~(_chunkRecord | _compact);
        final offset = record.getUint64(4);
        if ((compact && (!chunk || !job.compactRanges)) ||
            (chunk && offset != 0 && compact != job.compactRanges) ||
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

  Future<List<Job>> read() async {
    final jobs = <Job>[];
    final unreadable = <String>[];
    await for (final entity in _records.list(followLinks: false)) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      Job job;
      try {
        job = Job.fromJson(
          jsonDecode(await entity.readAsString()) as Map<String, dynamic>,
        );
        if (!isId(job.id) || job.offsets.length != job.entries.length) {
          throw const FormatException('Invalid checkpoint');
        }
        Entry.validate(job.entries);
        for (var i = 0; i < job.offsets.length; i++) {
          if (job.offsets[i] < 0 || job.offsets[i] > job.entries[i].size) {
            throw const FormatException('Invalid checkpoint offset');
          }
        }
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

Future<void> saveJson(File target, Object? data) async {
  final temporary = File('${target.path}.tmp');
  await temporary.writeAsString(jsonEncode(data), flush: true);
  await temporary.rename(target.path);
}
