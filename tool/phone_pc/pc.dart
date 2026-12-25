import 'dart:io';

import 'package:bytween/core/identity.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/range_worker.dart';
import 'package:bytween/core/receiver.dart';

Future<void> main() async {
  if (Platform.environment['GITHUB_ACTIONS'] != 'true' || !hasRangeWorkers) {
    throw StateError('Runner only');
  }
  final j = Journal(Directory('state'), Directory('inbox'));
  await j.initialize();
  final server = Receiver(
    identity: Identity.generate(),
    journal: j,
    jobs: await j.read(),
    deviceName: () => 'PC lab',
    allowPlain: () => true,
    onUpdate: () {},
    onOffer: (offer) => offer?.decide(true),
  );
  await server.start(host: '127.0.0.1');
  stdout.writeln('Ready');
}
