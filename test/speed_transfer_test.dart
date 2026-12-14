// Progress throttling and end-to-end checks of the faster transfer paths:
// many small files (bundled, in both modes), a large file and blob reads.

import 'dart:io';

import 'package:fileflow/core/identity.dart';
import 'package:fileflow/core/journal.dart';
import 'package:fileflow/core/models.dart';
import 'package:fileflow/core/receiver.dart';
import 'package:fileflow/core/sender.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../tool/benchmark.dart';
import 'support/temp_dir.dart';

void main() {
  group('UpdateThrottle', () {
    const interval = Duration(milliseconds: 60);

    test('fires at once, then collapses a burst into one call', () async {
      var calls = 0;
      final throttle = UpdateThrottle(() => calls++, interval: interval);
      throttle();
      expect(calls, 1);
      for (var i = 0; i < 50; i++) {
        throttle();
      }
      expect(calls, 1);
      await Future<void>.delayed(interval * 3);
      expect(calls, 2);
      await Future<void>.delayed(interval * 2);
      expect(calls, 2);
    });

    test('cancel drops the trailing call', () async {
      var calls = 0;
      final throttle = UpdateThrottle(() => calls++, interval: interval);
      throttle();
      throttle();
      throttle.cancel();
      await Future<void>.delayed(interval * 3);
      expect(calls, 1);
      throttle();
      expect(calls, 2);
    });
  });

  group('transfers', () {
    late Directory temp;
    setUp(() async {
      temp = await Directory.systemTemp.createTemp('dd-speed-transfer-');
    });
    tearDown(() async {
      await deleteSettled(temp);
    });

    // benchTransfer checks every received size and the SHA-256 of the first
    // and last file, and throws if the transfer does not complete.
    for (final encrypted in [true, false]) {
      final mode = encrypted ? 'TLS' : 'plaintext';
      test('many small files arrive intact over $mode', () async {
        final files = await writeFixtures(
          Directory(p.join(temp.path, 'small')),
          300,
          3000,
        );
        final result = await benchTransfer(
          'small',
          files,
          host: '127.0.0.1',
          encrypted: encrypted,
          rounds: 2,
          scratch: Directory(p.join(temp.path, 'run')),
        );
        expect(result.times, hasLength(2));
      });

      test('a large file arrives intact over $mode', () async {
        final files = await writeFixtures(
          Directory(p.join(temp.path, 'large')),
          1,
          70 * 1024 * 1024 + 13,
        );
        await benchTransfer(
          'large',
          files,
          host: '127.0.0.1',
          encrypted: encrypted,
          rounds: 1,
          scratch: Directory(p.join(temp.path, 'run')),
        );
      });
    }
  });

  test(
    'a receiver that cannot save reports storage instead of retrying',
    () async {
      final temp = await Directory.systemTemp.createTemp('dd-speed-full-');
      addTearDown(() async {
        await Process.run('chmod', ['-R', 'u+w', temp.path]);
        await deleteSettled(temp);
      });
      final files = await writeFixtures(
        Directory(p.join(temp.path, 'src')),
        1,
        80 * 1024 * 1024,
      );
      final outgoing = Journal(
        Directory(p.join(temp.path, 'send')),
        Directory(p.join(temp.path, 'local')),
      );
      final incoming = Journal(
        Directory(p.join(temp.path, 'receive')),
        Directory(p.join(temp.path, 'remote')),
      );
      await outgoing.initialize();
      await incoming.initialize();
      final receiverId = Identity.generate();
      late Receiver receiver;
      var locked = false;
      receiver = Receiver(
        identity: receiverId,
        journal: incoming,
        jobs: [],
        deviceName: () => 'Receiver',
        allowPlain: () => false,
        onUpdate: () {
          final job = receiver.jobs.values.firstOrNull;
          if (job == null || locked) return;
          // Stand in for a full disk: the staged file cannot be written.
          final partial = incoming.partial(job);
          if (!partial.existsSync()) return;
          locked = true;
          Process.runSync('chmod', ['-R', 'a-w', partial.path]);
        },
        onOffer: (offer) => offer?.decide(true),
      );
      await receiver.start(host: '127.0.0.1', port: 0);
      addTearDown(receiver.stop);
      final peer = await probePeer(
        '127.0.0.1',
        receiver.port!,
        pin: receiverId.pin,
      );
      final sender = Sender(
        outgoing,
        () => 'Sender',
        Identity.generate(),
        () {},
      );
      final job = await sender.create(
        peer,
        await buildManifest(files),
        encrypted: true,
      );
      await sender.run(job);
      expect(locked, isTrue);
      expect(job.state, JobState.interrupted);
      expect(job.error, contains('storage'));
      expect(job.autoResume, isFalse);
    },
  );
}
