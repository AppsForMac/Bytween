import 'dart:io';

import 'package:bytween/core/range_worker.dart';

import 'package:bytween/core/sender.dart';

import 'peer.dart' as peer;

Future<void> main(List<String> args) async {
  if (!hasRangeWorkers) throw StateError('Missing native workers');
  await peer.runLab(
    args,
    makeSender: (journal, id) =>
        Sender(journal, () => 'Lab sender', id, () {}, bundlePlain: false),
  );
  if (completedWorkerRanges > 0) {
    stdout.writeln('WORKERS OK $completedWorkerRanges');
  }
}
