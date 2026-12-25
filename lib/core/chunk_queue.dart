import 'dart:async';

import 'models.dart';

// Like croc's requestedChunkQueue, workers claim offsets on demand. All
// claims run synchronously on the sender isolate. Keep the receiver's bound
// on uncommitted ranges, but slide it on each contiguous acknowledgement.
class ChunkQueue {
  ChunkQueue(this.job, this.index) : _next = job.offsets[index];

  final Job job;
  final int index;
  int _next;

  ({int start, int end})? claim() {
    final limit =
        job.offsets[index] + parallelChunkWindow * job.parallelChunkBytes;
    final size = job.entries[index].size;
    while (_next < size && _next < limit) {
      final start = _next;
      final end = job.nextParallelChunkEnd(index, start);
      _next = end;
      if (job.completedChunks[index]?.contains(end) != true) {
        return (start: start, end: end);
      }
    }
    return null;
  }

  Future<void> drain(
    int concurrency,
    bool Function() stopped,
    Future<void> Function(int start, int end) transfer,
  ) async {
    Completer<void>? changed;
    var failed = false;
    var active = 0;
    Future<void> worker() async {
      while (!failed && !stopped()) {
        final range = claim();
        if (range == null) {
          if (_next >= job.entries[index].size) return;
          if (active == 0) throw StateError('Missing range acknowledgement');
          await (changed ??= Completer<void>()).future;
          continue;
        }
        active++;
        try {
          await transfer(range.start, range.end);
        } catch (_) {
          failed = true;
          rethrow;
        } finally {
          active--;
          changed?.complete();
          changed = null;
        }
      }
    }

    await Future.wait([for (var i = 0; i < concurrency; i++) worker()]);
  }
}
