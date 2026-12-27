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
}
