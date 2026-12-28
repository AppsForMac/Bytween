import 'dart:convert';
import 'dart:io';

import 'package:bytween/core/identity.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/core/range_worker.dart';
import 'package:bytween/core/receiver.dart';

void trace(int files, int batches, int added, int journal, int tail) {
  stdout.writeln(jsonEncode([files, batches, added, journal, tail]));
}

Future<void> main() async {
  if (Platform.environment['GITHUB_ACTIONS'] != 'true' || !hasRangeWorkers) {
    throw StateError('Runner only');
  }
  const baseline = bool.fromEnvironment('PHONE_BASELINE');
  final j = Journal(
    Directory(baseline ? 'baseline-state' : 'state'),
    Directory('inbox'),
  );
  await j.initialize();
  onHttpsBundleCheckpoint = trace;
  final server = Receiver(
    identity: Identity.generate(),
    journal: j,
    jobs: await j.read(),
    deviceName: () => 'PC lab',
    allowPlain: () => true,
    onUpdate: () {},
    onOffer: (offer) => offer?.decide(true),
  );
  await server.start(
    host: '127.0.0.1',
    port: baseline ? defaultPort + 1 : defaultPort,
  );
  stdout.writeln('Ready');
}
