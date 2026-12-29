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
    // Closing a gap can advance the durable prefix across several saved
    // ranges and remove them from completedChunks before the next claim.
    final prefix = job.offsets[index];
    if (_next < prefix) _next = prefix;
    final limit = prefix + parallelChunkWindow * job.parallelChunkBytes;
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
    void wake() {
      changed?.complete();
      changed = null;
    }

    Future<void> worker() async {
      while (!failed && !stopped()) {
        final admission = storage?._admission(active) ?? concurrency;
        if (active >= admission) {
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
          onClaim?.call(active, admission);
          await transfer(range.start, range.end);
        } catch (_) {
          failed = true;
          rethrow;
        } finally {
          storage?.replySettled(range.end);
          active--;
          wake();
        }
      }
    }

    storage?._wake = wake;
    try {
      await Future.wait([for (var i = 0; i < concurrency; i++) worker()]);
    } finally {
      storage?._wake = null;
    }
  }
}

/// Reduces new work when storage falls behind. Already issued requests run
/// to completion. A missing hint preserves the original negotiated limit.
class StorageWindow {
  StorageWindow(this.maximum) : limit = maximum, assert(maximum > 0);
  final int maximum;
  int limit;
  int _fast = 0;
  final _waiting = <int>{};
  void Function()? _wake;

  int get waiting => _waiting.length;

  // A completed native send frees the local payload worker, not its
  // request slot. Only the durable reply can move the resume window.
  void payloadSent(int end) {
    if (_waiting.add(end) && limit < maximum) _wake?.call();
  }

  void replySettled(int end) {
    _waiting.remove(end);
  }

  // Under storage pressure, allow just one more payload when every
  // active request is waiting for its reply. Keep the negotiated cap,
  // even if the receiver is still writing the last bytes.
  int _admission(int active) =>
      limit < maximum && active == limit && waiting == active
      ? limit + 1
      : limit;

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
