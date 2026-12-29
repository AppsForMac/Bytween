// Run only through resume_integrity.py, in a new private directory per trial.
import 'dart:convert';
import 'dart:io';

import 'package:bytween/core/identity.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/core/range_worker.dart';
import 'package:bytween/core/receiver.dart';
import 'package:bytween/core/sender.dart';

void require(bool ok, String message) {
  if (!ok) throw StateError(message);
}

Identity identity(String role, bool restart) {
  final cert = File('$role.crt');
  final key = File('$role.key');
  if (restart) return Identity(cert.readAsStringSync(), key.readAsStringSync());
  final id = Identity.generate();
  cert.writeAsStringSync(id.certificate, flush: true);
  key.writeAsStringSync(id.privateKey, flush: true);
  return id;
}

Future<void> main(List<String> args) async {
  require(
    Platform.environment['BYTWEEN_RESUME_LAB'] == '1' && args.length == 1,
    'Use the resume benchmark driver',
  );
  final cut = int.parse(args.single);
  final restart = cut == 0;
  require(hasRangeWorkers, 'Native workers required');
  final tx = Journal(Directory('tx'), Directory('outbox'));
  final rx = Journal(Directory('rx'), Directory('inbox'));
  final senderId = identity('sender', restart);
  final receiverId = identity('receiver', restart);
  await tx.initialize();
  await rx.initialize();
  final incoming = await rx.read();
  final outgoing = await tx.read();
  final saved = <int>[];
  if (restart) {
    final before = incoming.single;
    final pending = outgoing.single;
    require(
      before.incoming &&
          !pending.incoming &&
          before.encrypted &&
          pending.encrypted &&
          before.id == pending.id &&
          before.state == JobState.interrupted &&
          pending.state == JobState.interrupted &&
          pending.peer.pin == receiverId.pin &&
          before.peer.pin == senderId.pin,
      'Expected the same interrupted, pinned transfer on both sides',
    );
    require(
      before.progress > 0 &&
          before.progress < before.total &&
          !await rx.destination(before).exists(),
      'Expected an unfinished file',
    );
    // Journal replay may include durable ranges beyond a gap in the prefix.
    for (var start = 0; start < before.total; start += parallelChunkSize) {
      final end = before.nextParallelChunkEnd(0, start);
      if (end <= before.done ||
          (before.completedChunks[0]?.contains(end) ?? false)) {
        saved.add(start);
      }
    }
    require(
      saved.isNotEmpty && before.parallelChunkBytes == parallelChunkSize,
      'No saved ranges',
    );
  } else {
    require(incoming.isEmpty && outgoing.isEmpty, 'Expected clean state');
  }
  var offers = 0;
  final server = Receiver(
    identity: receiverId,
    journal: rx,
    jobs: incoming,
    deviceName: () => 'Receiver',
    allowPlain: () => false,
    onUpdate: () {},
    onOffer: (offer) {
      if (offer == null) return;
      offers++;
      offer.decide(!restart && offers == 1);
    },
  );
  final ranges = <List<int>>[];
  final failures = <String>[];
  onWorkerFailure = failures.add;
  onRangeCheckpoint =
      (parts, length, worker, flush, journal, _, _, _, offset, _, _) {
        ranges.add([offset, length, parts, worker, flush, journal]);
        if (ranges.length == cut) {
          // Exit before replying to the sender. No orderly stop, pause or cleanup.
          File('cut.json').writeAsStringSync(
            jsonEncode({
              'ranges': ranges,
              'offers': offers,
              'failures': failures,
            }),
            flush: true,
          );
          exit(73);
        }
      };
  const host = '127.0.0.1';
  await server.start(host: host, port: 0);
  try {
    final sender = Sender(tx, () => 'Sender', senderId, () {});
    final clock = Stopwatch()..start();
    final peer = await probePeer(host, server.port!, pin: receiverId.pin);
    final job = restart
        ? outgoing.single
        : await sender.create(
            peer,
            await buildManifest([File('payload.bin').absolute.path]),
            encrypted: true,
          );
    await sender.run(job, endpoint: peer);
    clock.stop();
    final result = server.jobs[job.id]!;
    require(
      restart &&
          offers == 0 &&
          job.state == JobState.complete &&
          result.state == JobState.complete &&
          result.done == job.total &&
          job.done == job.total &&
          failures.isEmpty,
      'Unexpected completion or failed range',
    );
    File('resume.json').writeAsStringSync(
      jsonEncode({
        'saved': saved,
        'ranges': ranges,
        'offers': offers,
        'failures': failures,
        'elapsedUs': clock.elapsedMicroseconds,
        'workers': completedWorkerRanges,
      }),
    );
  } finally {
    await server.stop();
  }
}
