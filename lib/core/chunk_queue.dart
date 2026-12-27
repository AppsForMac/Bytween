import 'dart:async';

import 'models.dart';

// Workers claim offsets synchronously on the sender isolate. Only a
// contiguous acknowledgement moves the window of uncommitted ranges.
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
    Future<void> Function(int start, int end) transfer, {
    StorageWindow? storage,
    void Function(int active, int limit)? onClaim,
  }) async {
    Completer<void>? changed;
    var failed = false;
    var active = 0;
    Future<void> worker() async {
      while (!failed && !stopped()) {
        if (storage != null && active >= storage.limit) {
          await (changed ??= Completer<void>()).future;
          continue;
        }
        final range = claim();
        if (range == null) {
          if (_next >= job.entries[index].size) return;
          if (active == 0) throw StateError('Missing range acknowledgement');
          await (changed ??= Completer<void>()).future;
          continue;
        }
        active++;
        try {
          onClaim?.call(active, storage?.limit ?? concurrency);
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

/// Reduces new work when storage falls behind. Already issued requests run
/// to completion. A missing hint preserves the original negotiated limit.
class StorageWindow {
  StorageWindow(this.maximum) : limit = maximum, assert(maximum > 0);
  final int maximum;
  int limit;
  int _fast = 0;

  void observe(Object? busy) {
    if (busy is! bool || maximum <= 2) return;
    if (busy) {
      _fast = 0;
      limit = (limit ~/ 2).clamp(2, maximum);
    } else if (limit < maximum && ++_fast >= limit) {
      _fast = 0;
      limit++;
    }
  }
}
