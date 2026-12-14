import 'dart:io';

import 'package:bytween/core/range_worker.dart';

import 'peer.dart' as peer;

Future<void> main(List<String> args) async {
  if (!hasRangeWorkers) throw StateError('Missing native workers');
  await peer.main(args);
  if (completedWorkerRanges > 0)
    stdout.writeln('WORKERS OK $completedWorkerRanges');
}
