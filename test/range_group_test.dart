import 'package:bytween/core/models.dart';
import 'package:bytween/core/range_worker.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'deadline diagnostics preserve fallback and reject untrusted labels',
    () {
      for (final code in [0, 1024, -1, -2, -3, -8]) {
        expect(WorkerDeadline.decode(code), isNull);
      }
      expect(WorkerDeadline.decode(-4), WorkerDeadline.unknown);
      for (final (code, phase) in [
        (-5, 'accept'),
        (-6, 'auth'),
        (-7, 'payload'),
      ]) {
        expect(WorkerDeadline.decode(code)?.name, phase);
        expect(
          workerFallbackCause(true, phase),
          'receiverDeadlineFallback.$phase',
        );
        expect(workerFallbackCause(null, phase), 'fallback');
      }
      for (final phase in [
        null,
        'unknown',
        'other',
        123,
        ['payload'],
      ]) {
        expect(workerFallbackCause(true, phase), 'receiverDeadlineFallback');
      }
    },
  );
  test('only eligible encrypted single files split, bounded by range size', () {
    int parts(
      int size, {
      bool encrypted = true,
      bool batch = false,
      int? length,
    }) {
      final job = Job(
        id: secret(),
        token: secret(),
        peer: Peer('Peer', '127.0.0.1', defaultPort, 'a' * 64),
        entries: [Entry('src', size), if (batch) const Entry('other', 1)],
        encrypted: encrypted,
        incoming: false,
        state: JobState.sending,
        created: DateTime.now(),
      );
      return rangeParts(
        job,
        length ?? job.parallelChunkBytes,
        parallel: size >= compactParallelMinimum,
      );
    }

    expect(parts(8 << 20, length: 8 << 20), 4);
    expect(parts(8 << 20, length: (8 << 20) - 1), 1);
    expect(parts(8 << 20, length: 8 << 20, batch: true), 1);
    expect(parts(8 << 20, length: 8 << 20, encrypted: false), 1);
    expect(parts(32 << 20), 2);
    expect(parts(64 << 20), 2);
    expect(parts(96 << 20), 1);
    expect(parts(256 << 20), 1);
  });

  test('subranges cover the exact resumed interval including uneven tails', () {
    for (final count in [1, 2, 4]) {
      for (final size in [
        smallWorkerMinimum,
        smallWorkerMinimum + 3,
        maxTransferRange - 1,
        maxTransferRange,
      ]) {
        var cursor = 713;
        for (var i = 0; i < count; i++) {
          final part = rangeSlice(713, size, i, count);
          expect(part.offset, cursor);
          expect(
            part.length,
            inInclusiveRange(size ~/ count, (size + count - 1) ~/ count),
          );
          cursor += part.length;
        }
        expect(cursor, 713 + size);
      }
    }
  });
  test('invalid worker indexes, sizes and fanout fail closed', () {
    for (final (offset, length, index, count) in [
      (-1, 8, 0, 1),
      (0, 3, 0, 4),
      (0, maxTransferRange + 1, 0, 4),
      (0, 32, 1, 3),
      (0, 32, 0, 0),
      (0, 32, 4, 4),
      (0, 32, -1, 2),
    ]) {
      expect(
        () => rangeSlice(offset, length, index, count),
        throwsArgumentError,
      );
    }
  });
}
