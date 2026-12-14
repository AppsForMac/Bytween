import 'dart:io';

import 'package:bytween/core/identity.dart';
import 'package:bytween/core/range_worker.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/core/sender.dart';

Future<void> main(List<String> args) async {
  if (Platform.environment['BYTWEEN_LAB'] != 'isolated') {
    throw StateError('CI only');
  }
  final j = Journal(Directory('state'), Directory('output'));
  await j.initialize();
  final crt = File('device.crt'), key = File('device.key');
  final id = crt.existsSync()
      ? Identity(crt.readAsStringSync(), key.readAsStringSync())
      : Identity.generate();
  if (!crt.existsSync()) {
    crt.writeAsStringSync(id.certificate);
    key.writeAsStringSync(id.privateKey);
  }
  final pin = File('tv.pin');
  final peer = await probePeer(
    '10.71.0.2',
    defaultPort,
    pin: pin.existsSync() ? pin.readAsStringSync() : null,
  );
  if (!pin.existsSync()) pin.writeAsStringSync(peer.pin);
  if (args.first == 'probe') return;
  final sender = Sender(j, () => 'TV lab', id, () {}, bundlePlain: false);
  final job = args.first == 'resume'
      ? (await j.read()).singleWhere((x) => x.state == JobState.interrupted)
      : await sender.create(
          peer,
          await buildManifest([args[1]]),
          encrypted: args.first != 'plain',
        );
  File('tx.pid').writeAsStringSync('$pid');
  await sender.run(job);
  if (job.state == JobState.complete &&
      job.entries.any((e) => e.size >= compactParallelMinimum) &&
      args.first != 'resume' &&
      completedWorkerRanges == 0) {
    throw StateError('No native ranges used');
  }
  if (job.state ==
      (args.first == 'decline' ? JobState.declined : JobState.complete)) {
    return;
  }
  throw StateError('Transfer: ${job.state} ${job.error}');
}
