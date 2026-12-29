import 'dart:convert';
import 'dart:io';

import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  late Journal journal;
  late Job job;
  late File record;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('waiting-record-');
    journal = Journal(root, Directory('${root.path}/received'));
    await journal.initialize();
    job = Job(
      id: secret(),
      token: secret(),
      peer: Peer('TV', '127.0.0.1', 47437, 'a' * 64),
      entries: [Entry('音楽.dat', 1024, source: '/music/音楽.dat')],
      encrypted: true,
      incoming: false,
      state: JobState.waiting,
      created: DateTime.now(),
    );
    record = File('${root.path}/transfers/out-${job.id}.json');
  });
  tearDown(() => root.delete(recursive: true));
  test('preview records keep progress without automatic resending', () {
    job.autoResume = true;
    job.offsets[0] = 80;
    expect(Job.fromJson(job.toJson()).autoResume, isTrue);
    final restored = Job.fromJson({...job.toJson(), 'chat': true});
    expect(restored.autoResume, isFalse);
    expect(restored.offsets, [80]);
    expect(restored.toJson().containsKey('chat'), isFalse);
  });
  Future<Directory> denyReplacement() =>
      Directory('${record.path}.tmp').create();
  test(
    'two queued requests share a single durable waiting record only once',
    () async {
      await journal.write(job);
      await denyReplacement();
      await journal.write(job);
      expect(await record.readAsString(), jsonEncode(job.toJson()));
      await expectLater(
        journal.write(job),
        throwsA(isA<FileSystemException>()),
      );
    },
  );
  test('changed endpoint, progress and resume require a new flush', () async {
    await journal.write(job);
    job.peer = Peer('TV', '127.0.0.2', 47437, job.peer.pin);
    await journal.write(job);
    expect(await record.readAsString(), jsonEncode(job.toJson()));
    job.offsets[0] = 80;
    await journal.write(job);
    expect(await record.readAsString(), jsonEncode(job.toJson()));
    job.autoResume = true;
    await denyReplacement();
    await expectLater(journal.write(job), throwsA(isA<FileSystemException>()));
  });
  test('a missing or modified record must be replaced', () async {
    await journal.write(job);
    await record.delete();
    await journal.write(job);
    final original = await record.readAsBytes();
    final damaged = await record.readAsBytes();
    damaged[10] ^= 1;
    await record.writeAsBytes(damaged);
    await journal.write(job);
    expect(await record.readAsBytes(), original);
    await record.writeAsBytes([0], mode: FileMode.append);
    await journal.write(job);
    expect(await record.readAsBytes(), original);
  });
  test(
    'failed first write cannot authorize reuse of matching disk bytes',
    () async {
      await record.writeAsString(jsonEncode(job.toJson()));
      await denyReplacement();
      for (var i = 0; i < 2; i++) {
        await expectLater(
          journal.write(job),
          throwsA(isA<FileSystemException>()),
        );
      }
    },
  );
  test('queued removal wins and invalidates the last waiting record', () async {
    await Future.wait([
      journal.write(job),
      journal.write(job),
      journal.remove(job),
    ]);
    expect(await record.exists(), isFalse);
    await journal.write(job);
    await journal.remove(job);
    await record.writeAsString(jsonEncode(job.toJson()));
    await denyReplacement();
    await expectLater(journal.write(job), throwsA(isA<FileSystemException>()));
  });
}
