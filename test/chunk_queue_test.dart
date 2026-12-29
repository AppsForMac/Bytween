import 'dart:async';

import 'package:bytween/core/chunk_queue.dart';
import 'package:bytween/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const chunk = parallelChunkSize;
  Job fresh() => Job(
    id: secret(),
    token: secret(),
    peer: Peer('peer', '127.0.0.1', defaultPort, 'a' * 64),
    entries: [const Entry('file', 36 * chunk + 13)],
    encrypted: true,
    incoming: false,
    state: JobState.sending,
    created: DateTime.now(),
  );
  test('sliding window refills before a slower range finishes and skips durable ranges', () async {
    final job = fresh();
    job.offsets[0] = 32;
    job.recordChunk(0, chunk * 5);
    final seen = <int>{};
    final unblock = Completer<void>();
    final queue = ChunkQueue(job, 0);
    await queue.drain(4, () => false, (start, end) async {
      expect(seen.add(start), isTrue);
      expect(start, lessThan(job.offsets[0] + parallelChunkWindow * chunk));
      if (start == 3 * chunk) {
        await unblock.future.timeout(const Duration(seconds: 2));
      }
      if (start == 16 * chunk) unblock.complete();
      job.recordChunk(0, end);
    });
    expect(seen, contains(32));
    expect(seen, isNot(contains(4 * chunk)));
    expect(seen.length, 36);
    expect(job.offsets[0], job.total);
  });
  test(
    'failed range wakes blocked workers and drains in-flight writes',
    () async {
      final job = fresh();
      var active = 0;
      final full = Completer<void>();
      await expectLater(
        ChunkQueue(job, 0).drain(4, () => false, (start, end) async {
          active++;
          try {
            if (start == 0) {
              await full.future.timeout(const Duration(seconds: 2));
              throw StateError('disk');
            }
            if (end == parallelChunkWindow * chunk) full.complete();
            job.recordChunk(0, end);
          } finally {
            active--;
          }
        }),
        throwsStateError,
      );
      expect(active, 0);
      expect(job.offsets[0], 0);
    },
  );
  test('pause does not claim more work', () async {
    var count = 0;
    final job = fresh();
    await ChunkQueue(job, 0).drain(4, () => count >= 2, (start, end) async {
      count++;
      job.recordChunk(0, end);
    });
    expect(count, 2);
  });

  test('storage feedback backs off and recovers within negotiated limits', () {
    final pressure = StorageWindow(4);
    for (final value in [null, 1, 'true']) {
      pressure.observe(value);
    }
    expect(pressure.limit, 4);
    pressure.observe(true);
    pressure.observe(true);
    expect(pressure.limit, 2);
    pressure.observe(false);
    expect(pressure.limit, 2);
    pressure.observe(false);
    expect(pressure.limit, 3);
    for (var i = 0; i < 10; i++) {
      pressure.observe(false);
    }
    expect(pressure.limit, 4);
    final single = StorageWindow(1)..observe(true);
    expect(single.limit, 1);
  });

  test(
    'slow storage drains started ranges and throttles only new work',
    () async {
      final job = fresh();
      final storage = StorageWindow(4);
      final claims = <(int, int)>[];
      var active = 0, peak = 0;
      final seen = <int>{};
      await ChunkQueue(job, 0)
          .drain(
            4,
            () => false,
            (start, end) async {
              expect(seen.add(start), isTrue);
              active++;
              if (start >= 4 * chunk) expect(active, lessThanOrEqualTo(2));
              if (active > peak) peak = active;
              await Future<void>.delayed(Duration.zero);
              storage.observe(true);
              job.recordChunk(0, end);
              active--;
            },
            storage: storage,
            onClaim: (a, l) => claims.add((a, l)),
          )
          .timeout(const Duration(seconds: 3));
      expect(peak, 4);
      expect(active, 0);
      expect(seen.length, 37);
      expect(claims.length, seen.length);
      expect(claims.take(4), [(1, 4), (2, 4), (3, 4), (4, 4)]);
      expect(claims.skip(4).every((c) => c.$1 <= 2 && c.$2 == 2), isTrue);
      expect(job.offsets[0], job.total);
    },
  );

  test(
    'storage pressure permits one payload while all replies are pending',
    () async {
      final job = fresh();
      final storage = StorageWindow(4)..observe(true);
      final release = Completer<void>();
      final refill = Completer<void>();
      final claims = <(int, int, int)>[];
      final seen = <int>{};
      final done = ChunkQueue(job, 0).drain(
        4,
        () => false,
        (start, end) async {
          expect(seen.add(start), isTrue);
          storage.payloadSent(end);
          if (start == 2 * chunk) refill.complete();
          await release.future;
          storage.replySettled(end);
          job.recordChunk(0, end);
        },
        storage: storage,
        onClaim: (a, l) => claims.add((a, l, storage.waiting)),
      );
      await refill.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(Duration.zero);
      expect(claims, [(1, 2, 0), (2, 2, 1), (3, 3, 2)]);
      expect(storage.limit, 2);
      expect(job.offsets[0], 0);
      expect(job.completedChunks, isEmpty);
      release.complete();
      await done;
      expect(storage.waiting, 0);
      expect(seen.length, 37);
      expect(job.offsets[0], job.total);
      expect(claims.every((r) => r.$1 <= 3), isTrue);
    },
  );

  test('storage pressure waits for the last payload and respects fallback and pause', () async {
    final job = fresh();
    final storage = StorageWindow(4)..observe(true);
    final release = Completer<void>();
    var paused = false;
    var started = 0;
    final done = ChunkQueue(job, 0).drain(4, () => paused, (start, end) async {
      started++;
      if (start == 0) {
        storage.payloadSent(end);
        storage.replySettled(end);
      } else {
        storage.payloadSent(end);
      }
      await release.future;
    }, storage: storage);
    await Future<void>.delayed(Duration.zero);
    expect(started, 2);
    expect(storage.waiting, 1);
    paused = true;
    storage.payloadSent(chunk);
    release.complete();
    await done;
    expect(started, 2);
    expect(job.offsets[0], 0);
    expect(storage.waiting, 0);
  });

  test(
    'failed durable reply drains the extra range and resumes from the gap',
    () async {
      final job = fresh();
      final storage = StorageWindow(4)..observe(true);
      final third = Completer<void>();
      final siblings = Completer<void>();
      var count = 0;
      final done = ChunkQueue(job, 0).drain(4, () => false, (start, end) async {
        count++;
        storage.payloadSent(end);
        if (start == 2 * chunk) third.complete();
        if (start == 0) {
          await third.future;
          throw StateError('failed sync');
        }
        await siblings.future;
        job.recordChunk(0, end);
      }, storage: storage);
      final failed = expectLater(done, throwsStateError);
      await third.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(Duration.zero);
      expect(count, 3);
      siblings.complete();
      await failed;
      expect(storage.waiting, 0);
      expect(job.offsets[0], 0);
      final retried = <int>[];
      await ChunkQueue(job, 0).drain(4, () => false, (start, end) async {
        retried.add(start);
        job.recordChunk(0, end);
      }, storage: storage);
      expect(retried.length, 35);
      expect(retried.first, 0);
      expect(retried, isNot(contains(chunk)));
      expect(retried, isNot(contains(2 * chunk)));
      expect(job.offsets[0], job.total);
    },
  );

  test(
    'payload completion alone cannot expand the negotiated window',
    () async {
      final job = fresh();
      final storage = StorageWindow(2)..observe(true);
      final release = Completer<void>();
      var count = 0;
      final done = ChunkQueue(job, 0).drain(2, () => count >= 2, (
        start,
        end,
      ) async {
        count++;
        storage.payloadSent(end);
        await release.future;
        job.recordChunk(0, end);
      }, storage: storage);
      await Future<void>.delayed(Duration.zero);
      expect(count, 2);
      expect(job.offsets[0], 0);
      release.complete();
      await done;
      expect(storage.waiting, 0);
      expect(job.offsets[0], 2 * chunk);
    },
  );

  test(
    'delayed payload completion wakes blocked senders before a reply',
    () async {
      final job = fresh();
      final storage = StorageWindow(4)..observe(true);
      final replies = Completer<void>();
      final extra = Completer<void>();
      var started = 0;
      final done = ChunkQueue(job, 0).drain(4, () => started >= 3, (
        start,
        end,
      ) async {
        if (++started == 3) extra.complete();
        await replies.future;
        job.recordChunk(0, end);
      }, storage: storage);
      await Future<void>.delayed(Duration.zero);
      expect(started, 2);
      storage.payloadSent(chunk);
      await Future<void>.delayed(Duration.zero);
      expect(started, 2);
      storage.payloadSent(2 * chunk);
      await extra.future.timeout(const Duration(seconds: 2));
      expect(job.offsets[0], 0);
      replies.complete();
      await done;
      expect(storage.waiting, 0);
      expect(job.offsets[0], 3 * chunk);
    },
  );
}
