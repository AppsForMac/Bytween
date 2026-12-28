import 'dart:convert';
import 'dart:io';

import 'package:bytween/core/journal.dart';
import 'package:bytween/core/range_worker.dart';

import 'package:bytween/core/receiver.dart';
import 'package:bytween/core/sender.dart';

import 'peer.dart' as peer;

Future<void> main(List<String> args) async {
  if (!hasRangeWorkers) throw StateError('Missing native workers');
  final clock = Stopwatch()..start();
  final window = <List<int>>[];
  final phases = <String, int>{};
  if (args.first == 'send') {
    if (Platform.isWindows) {
      onRangeClaim = (active, limit) => window.add([active, limit]);
      onStorageReply = (busy, limit) => window.add([busy ? -1 : 0, limit]);
    }
    onSetupPhase = (phase) => phases[phase] = clock.elapsedMicroseconds;
  }
  if (args.first == 'receive' &&
      Platform.environment['BYTWEEN_BUNDLE_TIMING'] == '1') {
    onRangeCheckpoint = (parts, bytes, worker, flush, journal, initial) {
      stdout.writeln('RANGE_US $parts $bytes $worker $flush $journal $initial');
    };
    onJournalBatch = (records, wait, flush, elapsed) {
      stdout.writeln('JOURNAL_US $records $wait $flush $elapsed');
    };
    onBundleCheckpoint = (files, batches, journal, tail) {
      stdout.writeln('CHECKPOINT_US $files $batches $journal $tail');
    };
  }
  await peer.runLab(
    args,
    makeSender: (journal, id) =>
        Sender(journal, () => 'Lab sender', id, () {}, bundlePlain: false),
  );
  if (window.isNotEmpty) stdout.writeln('WINDOW ${jsonEncode(window)}');
  if (phases.isNotEmpty) stdout.writeln('SETUP_US ${jsonEncode(phases)}');
  if (completedWorkerRanges > 0) {
    stdout.writeln('WORKERS OK $completedWorkerRanges');
  }
}
