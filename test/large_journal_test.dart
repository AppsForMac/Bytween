import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bytween/core/bundle_writes.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/core/range_worker.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  late Journal journal;
  late Job job;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('large-journal-');
    journal = Journal(root, Directory('${root.path}/Received'));
    await journal.initialize();
    job = Job(
      id: secret(),
      token: secret(),
      peer: Peer('TV', '127.0.0.1', 47437, 'a' * 64),
      entries: List.generate(
        2000,
        (i) => Entry('Track-$i.mp4', 1024, source: '/source/音楽/Track-$i.mp4'),
      ),
      encrypted: true,
      incoming: false,
      state: JobState.paused,
      created: DateTime.now(),
    );
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });
  test(
    'failed diagnostic clock cannot roll back a flushed checkpoint',
    () async {
      final incoming = Job(
        id: secret(),
        token: secret(),
        peer: job.peer,
        encrypted: true,
        incoming: true,
        entries: [Entry('one', 1024), Entry('two', 1024)],
        state: JobState.interrupted,
        created: DateTime.now(),
      );
      await journal.write(incoming);
      final stamps = <(int, int)>[];
      var calls = 0;
      journalClockMicros = () {
        calls++;
        if (calls == 2) throw StateError('clock unavailable');
        return calls;
      };
      onJournalBatch = (_, _, _, _, _, _, start, end) =>
          stamps.add((start, end));
      addTearDown(() {
        onJournalBatch = null;
        journalClockMicros = null;
      });
      await journal.acknowledge(incoming, 0, 1024);
      await journal.acknowledge(incoming, 1, 1024);
      expect(stamps, [(1, 0), (3, 4)]);
      expect((await journal.read()).single.offsets, [1024, 1024]);
    },
  );

  test('snapshot and later native deltas never count a file twice', () {
    final closed = <int>{};
    final prefix = SyncedBundlePrefix(
      [2, 0, 1, 3],
      (i) => [10, 4, 7, 2][i],
      closed,
    );
    expect(prefix.progress(7), 1);
    expect(prefix.include(21), 2);
    expect(prefix.include(0), 0);
    expect(prefix.progress(10), 0);
    expect(prefix.progress(4), 0);
    expect(closed, {2, 0, 1});
    expect(prefix.complete, isFalse);
    expect(prefix.include(23), 1);
    expect(prefix.progress(2), 0);
    expect(prefix.complete, isTrue);
    expect(closed, {2, 0, 1, 3});
  });

  test('invalid snapshot publishes no partial boundary', () {
    final closed = <int>{};
    final prefix = SyncedBundlePrefix([1, 2], (_) => 10, closed);
    expect(() => prefix.include(11), throwsStateError);
    expect(() => prefix.include(21), throwsStateError);
    expect(closed, isEmpty);
    expect(prefix.progress(10), 1);
    expect(closed, {1});
    expect(prefix.complete, isFalse);
  });

  test(
    'snapshot joins the pending write and replays only closed files',
    () async {
      final incoming = Job(
        id: secret(),
        token: secret(),
        peer: job.peer,
        encrypted: true,
        incoming: true,
        entries: List.generate(4, (i) => Entry('part-$i', 1024)),
        state: JobState.interrupted,
        created: DateTime.now(),
      );
      await journal.write(incoming);
      final order = [1, 2, 3];
      final closed = <int>{};
      final prefix = SyncedBundlePrefix(order, (_) => 1024, closed);
      expect(prefix.progress(1024), 1);
      final writes = <(int, int)>[];
      onJournalBatch = (n, wait, flush, total, added, shared, _, _) =>
          writes.add((n, added));
      addTearDown(() => onJournalBatch = null);
      final first = journal.acknowledgeBundle(
        incoming,
        [0],
        activeBundles: 2,
        beforeSeal: () {
          expect(prefix.include(2048), 1);
        },
      );
      final second = journal.acknowledgeBundle(
        incoming,
        [1],
        activeBundles: 2,
        additional: () => readyFiles(order, 1, closed),
      );
      expect(await first, [0]);
      expect(await second, [1, 2]);
      expect(prefix.progress(1024), 0);
      expect(writes, [(3, 1)]);
      expect((await journal.read()).single.offsets, [1024, 1024, 1024, 0]);
    },
  );

  test(
    'range flush shares the first call only for ready workers on a tick',
    () async {
      final queue = RangeFlushes();
      final calls = <int>[];
      final tick = queue.nextPoll();
      final gate = Completer<void>();
      Future<int> complete(int id) async {
        await queue.nextPoll();
        return queue.submit(job, 'path', () {
          calls.add(id);
          return gate.future;
        });
      }

      final a = complete(0);
      final b = complete(1);
      expect(identical(tick, queue.nextPoll()), isTrue);
      await tick;
      await Future<void>.value();
      expect(calls, [0]);
      final later = queue.nextPoll();
      expect(identical(later, tick), isFalse);
      final c = complete(2);
      await later;
      expect(calls, [0]);
      gate.complete();
      final group = await a;
      expect(await b, group);
      expect(await c, isNot(group));
      expect(calls, [0, 2]);
    },
  );

  test(
    'range flush reports a failed first call to every ready worker',
    () async {
      final queue = RangeFlushes();
      final error = FileSystemException('writeback failed');
      var calls = 0;
      Future<void> failSync() async {
        calls++;
        throw error;
      }

      await Future.wait([
        for (var i = 0; i < 4; i++)
          expectLater(
            queue.submit(job, 'path', failSync),
            throwsA(same(error)),
          ),
      ]);
      expect(calls, 1);
      await queue.submit(job, 'path', () async {
        calls++;
      });
      expect(calls, 2);
    },
  );

  test('range flush seals the group before submitting each sync', () async {
    final flushes = RangeFlushes();
    final first = Completer<void>(), next = Completer<void>();
    final calls = <int>[];
    final saved = <int>[];
    Future<int> save(int index, Future<void> gate) async {
      final group = await flushes.submit(job, 'file', () {
        calls.add(index);
        return gate;
      });
      saved.add(index);
      return group;
    }

    final a = save(0, first.future);
    await Future<void>.value();
    final b = save(1, next.future);
    final c = save(2, next.future);
    expect(calls, [0]);
    expect(saved, isEmpty);
    first.complete();
    final one = await a;
    expect(saved, [0]);
    expect(calls, [0, 1]);
    final late = save(3, Future.value());
    next.complete();
    final two = await b;
    expect(two, isNot(one));
    expect(await c, two);
    expect(await late, isNot(two));
    expect(calls, [0, 1, 3]);
    expect(saved, [0, 1, 2, 3]);
  });

  test('range flush never shares across files or replacement jobs', () async {
    final flushes = RangeFlushes();
    final gate = Completer<void>();
    final a = flushes.submit(job, 'a', () => gate.future);
    final b = await flushes.submit(job, 'b', () async {});
    final replacement = Job(
      id: job.id,
      token: job.token,
      peer: job.peer,
      entries: job.entries,
      encrypted: true,
      incoming: job.incoming,
      state: job.state,
      created: DateTime.now(),
    );
    final c = await flushes.submit(replacement, 'a', () async {});
    gate.complete();
    expect({await a, b, c}, hasLength(3));
  });

  test(
    'range flush failure rejects the entire group and later arrivals',
    () async {
      final flushes = RangeFlushes();
      final gate = Completer<void>();
      final first = flushes.submit(job, 'path', () async {});
      await Future<void>.value();
      final error = FileSystemException('sync error');
      final checks = [
        expectLater(
          flushes.submit(job, 'path', () => gate.future),
          throwsA(same(error)),
        ),
        expectLater(
          flushes.submit(job, 'path', () async {}),
          throwsA(same(error)),
        ),
      ];
      await first;
      checks.add(
        expectLater(
          flushes.submit(job, 'path', () async {}),
          throwsA(same(error)),
        ),
      );
      gate.completeError(error);
      await Future.wait(checks);
      await expectLater(
        flushes.submit(job, 'path', () => throw error),
        throwsA(same(error)),
      );
      expect(await flushes.submit(job, 'path', () async {}), greaterThan(0));
    },
  );

  test(
    'range flush keeps cancelled and failed ranges out of recovery',
    () async {
      final incoming = Job(
        id: secret(),
        token: secret(),
        peer: job.peer,
        entries: [Entry('file', 4 * parallelChunkSize)],
        encrypted: true,
        incoming: true,
        state: JobState.interrupted,
        created: DateTime.now(),
      );
      await journal.write(incoming);
      final flushes = RangeFlushes();
      final gate = Completer<void>();
      final path = '${root.path}/file';
      final handles = [
        for (var i = 0; i < 4; i++)
          await File(path).open(mode: FileMode.append),
      ];
      addTearDown(() async {
        for (final h in handles) {
          await h.close();
        }
      });
      for (var i = 0; i < 4; i++) {
        await handles[i].setPosition(i);
        await handles[i].writeByte(65 + i);
      }
      var cancelled = false;
      final calls = <int>[];
      Future<void> finish(int i) async {
        await flushes.submit(incoming, path, () async {
          calls.add(i);
          if (i == 0) await gate.future;
          if (i == 3) throw FileSystemException('flush failed');
          await handles[i].flush();
        });
        if (i == 1 && cancelled) return;
        await journal.acknowledgeChunk(
          incoming,
          0,
          (i + 1) * parallelChunkSize,
        );
      }

      final a = finish(0);
      await Future<void>.value();
      final pending = [a, finish(1), finish(2)];
      cancelled = true;
      gate.complete();
      await Future.wait(pending);
      await expectLater(finish(3), throwsA(isA<FileSystemException>()));
      expect(calls, [0, 1, 3]);
      expect(await File(path).readAsString(), 'ABCD');
      final recovered = (await journal.read()).single;
      expect(recovered.offsets, [parallelChunkSize]);
      expect(recovered.completedChunks[0], {3 * parallelChunkSize});
    },
  );

  test('a full length staging file cannot stand in for a checkpoint', () async {
    final incoming = Job(
      id: secret(),
      token: secret(),
      peer: job.peer,
      encrypted: true,
      incoming: true,
      entries: [Entry('staged.bin', dualRangeMinimum)],
      state: JobState.interrupted,
      created: DateTime.now(),
    );
    await journal.write(incoming);
    final folder = await journal.partial(incoming).create(recursive: true);
    final output = File('${folder.path}/staged.bin');
    final handle = await output.open(mode: FileMode.write);
    try {
      await handle.truncate(dualRangeMinimum);
      await handle.flush();
    } finally {
      await handle.close();
    }
    expect(await output.length(), dualRangeMinimum);
    final empty = (await journal.read()).single;
    expect(empty.progress, 0);
    expect(empty.fileComplete(0), isFalse);
    expect(await journal.copyCompletedFiles(empty), isNull);
    await journal.acknowledgeChunk(empty, 0, dualRangeMinimum);
    final partial = (await journal.read()).single;
    expect(partial.done, 0);
    expect(partial.progress, parallelChunkSize);
    expect(partial.fileComplete(0), isFalse);
    expect(await journal.copyCompletedFiles(partial), isNull);
    await journal.acknowledgeChunk(partial, 0, parallelChunkSize);
    final complete = (await journal.read()).single;
    expect(complete.done, dualRangeMinimum);
    expect(complete.fileComplete(0), isTrue);
  });

  test(
    'concurrent bundle records share a flush and replay after restart',
    () async {
      final incoming = Job(
        id: secret(),
        token: secret(),
        peer: job.peer,
        encrypted: true,
        incoming: true,
        entries: List.generate(16, (i) => Entry('file-$i', 1024)),
        state: JobState.paused,
        created: DateTime.now(),
      );
      await journal.write(incoming);
      final counts = <int>[];
      onJournalBatch = (count, wait, flush, total, added, shared, _, _) {
        expect(wait, greaterThanOrEqualTo(0));
        expect(total, greaterThanOrEqualTo(flush));
        counts.add(count);
      };
      addTearDown(() => onJournalBatch = null);
      await Future.wait([
        for (var i = 0; i < 16; i += 4)
          journal.acknowledgeBundle(incoming, [
            i,
            i + 1,
            i + 2,
            i + 3,
          ], activeBundles: 4),
      ]);
      expect(counts, [16]);
      expect((await journal.read()).single.offsets, List.filled(16, 1024));
    },
  );

  test(
    'a failed grouped append fails every caller and releases the queue',
    () async {
      final obstruction = await Directory(
        '${root.path}/transfers/in-${job.id}.offsets',
      ).create();
      await Future.wait([
        for (var i = 0; i < 8; i++)
          expectLater(
            journal.acknowledgeBundle(job, [i], activeBundles: 8),
            throwsA(isA<FileSystemException>()),
          ),
      ]);
      await obstruction.delete();
      await journal.acknowledgeBundle(job, [0], activeBundles: 1);
      expect(await File(obstruction.path).length(), 16);
    },
  );

  for (final interrupted in [false, true]) {
    test(
      'queued prefix seals before append with interrupted=$interrupted',
      () async {
        final incoming = Job(
          id: secret(),
          token: secret(),
          peer: job.peer,
          encrypted: true,
          incoming: true,
          state: JobState.interrupted,
          created: DateTime.now(),
          entries: List.generate(6, (i) => Entry('file-$i', 10 + i)),
        );
        await journal.write(incoming);
        final writes = <(int, int)>[];
        onJournalBatch = (count, wait, flush, total, added, shared, _, _) =>
            writes.add((count, added));
        addTearDown(() => onJournalBatch = null);
        final order = [3, 1, 4, 0, 2];
        final closed = {3};
        var cancelled = false;
        var calls = 0;
        final first = journal.acknowledgeBundle(
          incoming,
          readyFiles(order, 0, closed),
          activeBundles: 2,
          additional: () {
            calls++;
            final next = cancelled ? <int>[] : readyFiles(order, 1, closed);
            // A file finishing after selection cannot enter this append.
            scheduleMicrotask(() => closed.add(0));
            return next;
          },
        );
        closed.addAll([1, 4, 2]);
        cancelled = interrupted;
        expect(calls, 0);
        final sibling = journal.acknowledgeBundle(incoming, [
          5,
        ], activeBundles: 2);
        expect(await first, interrupted ? [3] : [3, 1, 4]);
        expect(await sibling, [5]);
        expect(calls, 1);
        expect(writes, [interrupted ? (2, 0) : (4, 2)]);
        final restored = (await journal.read()).single;
        expect(
          restored.offsets,
          interrupted ? [0, 0, 0, 13, 0, 15] : [0, 11, 0, 13, 14, 15],
        );
        final rest = readyFiles(order, interrupted ? 1 : 3, closed);
        await journal.acknowledgeBundle(restored, rest, activeBundles: 1);
        expect((await journal.read()).single.offsets, [10, 11, 12, 13, 14, 15]);
        expect(
          await File('${root.path}/transfers/in-${incoming.id}.offsets')
              .length(),
          6 * 16,
        );
      },
    );
  }

  test(
    'failed prefix selection leaves no partial batch or stuck caller',
    () async {
      final saved = File('${root.path}/transfers/in-${job.id}.offsets');
      await journal.acknowledge(job, 0, 1024);
      final before = await saved.readAsBytes();
      await Future.wait([
        expectLater(
          journal.acknowledgeBundle(
            job,
            [1],
            activeBundles: 2,
            additional: () => throw StateError('failed selection'),
          ),
          throwsStateError,
        ),
        expectLater(
          journal.acknowledgeBundle(job, [3], activeBundles: 2),
          throwsStateError,
        ),
      ]);
      expect(await saved.readAsBytes(), before);
      final fixed = await journal.acknowledgeBundle(
        job,
        [1],
        activeBundles: 1,
        additional: () => [2],
      );
      expect(fixed, [1, 2]);
      expect(await saved.length(), 3 * 16);
    },
  );

  test(
    'short sibling prefixes share a single durable append and replay',
    () async {
      final incoming = Job(
        id: secret(),
        token: secret(),
        peer: job.peer,
        encrypted: true,
        incoming: true,
        entries: List.generate(12, (i) => Entry('part-$i', 1024)),
        state: JobState.interrupted,
        created: DateTime.now(),
      );
      await journal.write(incoming);
      final writes = <(int, int, int)>[];
      onJournalBatch = (count, wait, flush, total, added, shared, _, _) =>
          writes.add((count, added, shared));
      addTearDown(() => onJournalBatch = null);
      final closed = {8, 9, 11};
      final order = [8, 9, 10, 11];
      late Future<List<int>> other;
      var calls = 0;
      void invite() {
        calls++;
        other = journal.acknowledgeBundle(
          incoming,
          readyFiles(order, 0, closed),
          activeBundles: 3,
          beforeSeal: () => fail('Recursive invitation'),
        );
        scheduleMicrotask(() => closed.add(10));
      }

      final a = journal.acknowledgeBundle(
        incoming,
        [0, 1, 2],
        activeBundles: 2,
        beforeSeal: invite,
        additional: () => [3],
      );
      final b = journal.acknowledgeBundle(
        incoming,
        [4, 5, 6, 7],
        activeBundles: 2,
        beforeSeal: invite,
      );
      expect(await a, [0, 1, 2, 3]);
      expect(await b, [4, 5, 6, 7]);
      expect(await other, [8, 9]);
      expect(calls, 1);
      expect(writes, [(10, 1, 2)]);
      final restored = (await journal.read()).single;
      expect(restored.offsets, [...List.filled(10, 1024), 0, 0]);
      await journal.acknowledgeBundle(
        restored,
        readyFiles(order, 2, closed),
        activeBundles: 1,
      );
      expect((await journal.read()).single.offsets, List.filled(12, 1024));
      expect(writes, [(10, 1, 2), (2, 0, 0)]);
    },
  );

  test(
    'failed invitation settles every sibling and releases the journal',
    () async {
      final saved = File('${root.path}/transfers/in-${job.id}.offsets');
      await journal.acknowledge(job, 0, 1024);
      final prior = await saved.readAsBytes();
      late Future<void> sibling;
      await expectLater(
        journal.acknowledgeBundle(
          job,
          [1],
          activeBundles: 1,
          beforeSeal: () {
            sibling = expectLater(
              journal.acknowledgeBundle(job, [2], activeBundles: 2),
              throwsStateError,
            );
            throw StateError('invitation failed');
          },
        ),
        throwsStateError,
      );
      await sibling;
      expect(await saved.readAsBytes(), prior);
      await journal.acknowledgeBundle(job, [1, 2], activeBundles: 1);
      expect(await saved.length(), 48);
    },
  );

  test('only the last ready bundle releases an idle journal early', () async {
    final timers = <Timer>[];
    await runZoned(
      () async {
        final first = journal.acknowledgeBundle(job, [
          0,
          1,
          2,
          3,
        ], activeBundles: 3);
        expect(timers.single.isActive, isTrue);
        final second = journal.acknowledgeBundle(job, [4], activeBundles: 3);
        expect(timers.single.isActive, isTrue);
        final third = journal.acknowledgeBundle(job, [5, 6], activeBundles: 3);
        expect(timers.single.isActive, isFalse);
        await Future.wait([first, second, third]);
        await journal.acknowledgeBundle(job, [7], activeBundles: 1);
        expect(timers, hasLength(1));
      },
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          final timer = parent.createTimer(zone, duration, callback);
          if (duration == const Duration(milliseconds: 2)) timers.add(timer);
          return timer;
        },
      ),
    );
    expect(
      await File('${root.path}/transfers/in-${job.id}.offsets').length(),
      8 * 16,
    );
  });

  test('missing siblings time out without delaying another job', () async {
    final other = Job.fromJson({...job.toJson(), 'id': secret()});
    final counts = <int>[];
    onJournalBatch = (count, wait, flush, total, added, shared, _, _) =>
        counts.add(count);
    addTearDown(() => onJournalBatch = null);
    await Future.wait([
      journal.acknowledgeBundle(job, [0, 1], activeBundles: 4),
      journal.acknowledgeBundle(other, [0], activeBundles: 1),
    ]).timeout(const Duration(seconds: 5));
    expect(counts, unorderedEquals([1, 2]));
    for (final (item, n) in [(job, 2), (other, 1)]) {
      expect(
        await File('${root.path}/transfers/in-${item.id}.offsets').length(),
        n * 16,
      );
    }
  });

  File record() => File('${root.path}/transfers/out-${job.id}.json');
  test(
    'large records stay compatible, retain Unicode and preserve saved progress',
    () async {
      job.offsets.last = 123;
      job.addTransferBytes(0, 40);
      await journal.write(job);
      expect(await record().readAsString(), jsonEncode(job.toJson()));
      expect(await record().length(), greaterThan(128 * 1024));
      final saved = (await journal.read()).single;
      expect(saved.entries.last.source, job.entries.last.source);
      expect(saved.offsets.last, 123);
      expect(saved.id, job.id);
    },
  );
  test(
    'a later pause wins while an earlier checkpoint is outstanding',
    () async {
      job.state = JobState.sending;
      final first = journal.write(job);
      job.state = JobState.paused;
      job.offsets.last = 361;
      await Future.wait([first, journal.write(job)]);
      final restored = (await journal.read()).single;
      expect(restored.state, JobState.paused);
      expect(restored.offsets.last, 361);
    },
  );
  test('removing history during a large save cannot resurrect it', () async {
    await journal.write(job);
    final pending = journal.write(job);
    await Future.wait([pending, journal.remove(job)]);
    expect(await record().exists(), isFalse);
    expect(await journal.read(), isEmpty);
  });
  test(
    'malformed large records are preserved and other jobs remain usable',
    () async {
      final good = Job(
        id: secret(),
        token: secret(),
        peer: job.peer,
        entries: [job.entries.first],
        encrypted: true,
        incoming: false,
        state: JobState.paused,
        created: DateTime.now(),
      );
      await journal.write(good);
      final invalid = job.toJson()..['id'] = 5;
      for (final bytes in [
        utf8.encode(jsonEncode(invalid)),
        List<int>.filled(150000, 0xff),
        utf8.encode(jsonEncode(job.toJson()..['offsets'] = [0])),
      ]) {
        await record().writeAsBytes(bytes);
        expect((await journal.read()).single.id, good.id);
        expect(await record().readAsBytes(), orderedEquals(bytes));
      }
    },
  );
  test(
    'a failed large write is reported and does not block a later retry',
    () async {
      final obstacle = await Directory('${record().path}.tmp').create();
      await expectLater(
        journal.write(job),
        throwsA(isA<FileSystemException>()),
      );
      await obstacle.delete();
      await journal.write(job);
      expect((await journal.read()).single.id, job.id);
    },
  );
}
