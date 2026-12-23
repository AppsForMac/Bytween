import 'dart:convert';
import 'dart:io';

import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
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
