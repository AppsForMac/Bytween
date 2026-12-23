import 'dart:convert';
import 'dart:io';

import 'package:bytween/app_state.dart';
import 'package:bytween/core/identity.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/core/receiver.dart';
import 'package:bytween/main.dart' show androidDisplayName;
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late Journal storage;
  late AppState app;
  Job make({
    bool incoming = true,
    JobState state = JobState.complete,
    String? source,
  }) => Job(
    id: secret(),
    token: secret(),
    peer: Peer('Guest', '127.0.0.1', 47437, 'a' * 64),
    entries: [Entry('notes.txt', 4, source: source)],
    offsets: [4],
    incoming: incoming,
    encrypted: true,
    state: state,
    created: DateTime.now(),
  );
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('bytween-free-test');
    storage = Journal(dir, Directory('${dir.path}/received'));
    await storage.initialize();
    app = AppState(storage, Identity.generate(), [], 'Studio', false);
  });
  tearDown(() async {
    app.dispose();
    await dir.delete(recursive: true);
  });
  test('expired offers never penalize retries, explicit declines do', () {
    ReceiveOffer request() => ReceiveOffer(make(state: JobState.declined));
    final first = request()
      ..expire()
      ..decide(false);
    app.debugOfferSettled(first);
    expect(app.debugOnCooldown(request()), isFalse);
    final second = request()
      ..decide(false)
      ..expire();
    app.debugOfferSettled(second);
    expect(app.debugOnCooldown(request()), isTrue);
  });
  test(
    'mobile clear keeps exportable receives and clears sent items',
    () async {
      final sent = make(incoming: false), received = make();
      await storage.write(sent);
      await storage.write(received);
      app.jobs.add(sent);
      app.receiver.jobs[received.id] = received;
      await storage.destination(received).create();
      await app.clearHistory(preserveInbox: true);
      expect((await storage.read()).single.id, received.id);
      expect(app.receiver.jobs[received.id], same(received));
    },
  );
  test(
    'cancel stages completed content once and rollback preserves it',
    () async {
      final job = make(state: JobState.paused);
      final source = await storage.partial(job).create(recursive: true);
      final original = await File('${source.path}/notes.txt')
          .writeAsString('data');
      final copy = await storage.copyCompletedFiles(job);
      expect(
        await FileSystemEntity.identical(
          original.path,
          '${copy!.path}/notes.txt',
        ),
        isFalse,
      );
      final recovery = await storage.copyCompletedFiles(job, recovering: true);
      if (Platform.isMacOS || Platform.isLinux) {
        expect(
          await FileSystemEntity.identical(
            original.path,
            '${recovery!.path}/notes.txt',
          ),
          isTrue,
        );
      }
      await storage.discardStagedRecovery(job);
      expect(await original.readAsString(), 'data');
      await storage.copyCompletedFiles(job, recovering: true);
      job.state = JobState.cancelledKept;
      await storage.finishCancellation(job);
      expect(await original.exists(), isFalse);
      expect(
        await File('${storage.completedPartial(job).path}/notes.txt')
            .readAsString(),
        'data',
      );
    },
  );
  test(
    'orphan cleanup protects active drafts, arbitrary paths and symlinks',
    () async {
      Future<Directory> draft(String id) =>
          Directory('${storage.imports.path}/$id').create();
      final active = await draft(secret()),
          abandoned = await draft(secret()),
          other = await draft('custom');
      final source = await File('${active.path}/notes.txt')
          .writeAsString('data');
      await storage.write(
        make(incoming: false, state: JobState.queued, source: source.path),
      );
      if (!Platform.isWindows) {
        await Link('${storage.imports.path}/${secret()}').create(active.path);
      }
      await storage.read(cleanDrafts: true);
      expect(await active.exists(), isTrue);
      expect(await abandoned.exists(), isFalse);
      expect(await other.exists(), isTrue);
      final uncertain = await draft(secret());
      await File('${dir.path}/transfers/in-bad.json').writeAsString('{');
      await storage.read(cleanDrafts: true);
      expect(await uncertain.exists(), isTrue);
    },
  );
  test('macOS draft remains independent of later edits', () async {
    if (!Platform.isMacOS) return;
    final source = await File('${dir.path}/input.txt').writeAsString('before');
    final path = (await app.stageMac([source.path])).single;
    await source.writeAsString('after');
    expect(await File(path).readAsString(), 'before');
  });
  test('Android device name respects both limits and whole characters', () {
    expect(androidDisplayName('  Studio Phone '), 'Studio Phone');
    expect(androidDisplayName('a' * 40).length, 32);
    expect(utf8.encode(androidDisplayName('📱' * 40)).length, 48);
  });
}
