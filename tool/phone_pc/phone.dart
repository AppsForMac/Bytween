// Test-only entrypoint. Commands select fixed, synthetic fixtures only.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:bytween/core/identity.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/core/range_worker.dart';
import 'package:bytween/core/sender.dart';

class _TimedJournal extends Journal {
  _TimedJournal(super.root, super.received);
  int writeUs = 0;
  int writes = 0;
  @override
  Future<void> write(Job job) async {
    final sw = Stopwatch()..start();
    await super.write(job);
    writeUs += sw.elapsedMicroseconds;
    writes++;
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!const bool.fromEnvironment('PHONE_CI') || !hasRangeWorkers) {
    throw StateError('CI emulator only');
  }
  runApp(const SizedBox());
  final root = (await getApplicationSupportDirectory()).path;
  final j = _TimedJournal(Directory('$root/state'), Directory('$root/inbox'));
  await j.initialize();
  const baseline = bool.fromEnvironment('PHONE_BASELINE');
  final timer = Stopwatch();
  final connections = <List<int>>[];
  onTransportReady = (tcp, tls) => connections.add([tcp, tls]);
  final uploads = <String, int>{};
  void count(String route) =>
      uploads.update(route, (n) => n + 1, ifAbsent: () => 1);
  onUploadAcknowledged = count;
  final sends = <List<int>>[];
  void trace(
    int n,
    int blocks,
    int firstBytes,
    int first,
    int sent,
    int reply,
    int open,
    int source,
    int consumer,
    int readyFiles,
  ) {
    sends.add([
      n,
      blocks,
      firstBytes,
      first,
      sent,
      reply,
      open,
      source,
      consumer,
      readyFiles,
    ]);
  }

  onUploadTiming = trace;
  final failures = <String>[];
  onWorkerFailure = failures.add;
  Job? active;
  int? ready, dataDone;
  void record() {
    final current = active;
    if (current == null || current.state != JobState.sending) return;
    ready ??= timer.elapsedMicroseconds;
    if (current.done == current.total) dataDone ??= timer.elapsedMicroseconds;
  }

  final sender = Sender(j, () => 'Phone lab', Identity.generate(), record);
  final peer = await probePeer(
    '10.0.2.2',
    baseline ? defaultPort + 1 : defaultPort,
  );
  final control = await HttpServer.bind('127.0.0.1', baseline ? 48889 : 48888);
  await for (final req in control) {
    try {
      final mode = req.uri.pathSegments.first;
      final fixture = req.uri.pathSegments.last;
      if (![
            'warm',
            'medium',
            'large',
            'batch',
            'big',
            'batch64',
            'docs',
            'photos',
          ].contains(fixture) ||
          !['tls', 'plain'].contains(mode)) {
        req.response.statusCode = 400;
      } else {
        final ranges = completedWorkerRanges;
        final files =
            Directory('/sdcard/Download/$fixture')
                .listSync()
                .whereType<File>()
                .where((f) => f.path.endsWith('.bin'))
                .map((f) => f.path)
                .toList()
              ..sort();
        connections.clear();
        uploads.clear();
        failures.clear();
        sends.clear();
        ready = dataDone = null;
        j.writes = j.writeUs = 0;
        timer
          ..reset()
          ..start();
        final entries = await buildManifest(files);
        final scanned = timer.elapsedMicroseconds;
        final job = await sender.create(
          peer,
          entries,
          encrypted: mode == 'tls',
        );
        final created = timer.elapsedMicroseconds;
        active = job;
        await sender.run(job);
        active = null;
        timer.stop();
        if (job.state != JobState.complete || job.done != job.total) {
          throw StateError('Transfer failed: ${job.error}');
        }
        req.response.write(
          jsonEncode({
            'bytes': job.total,
            'seconds': timer.elapsedMicroseconds / 1e6,
            'workers': completedWorkerRanges - ranges,
            'baseline': baseline,
            'connect_us': connections,
            'uploads': uploads,
            if (!baseline) 'worker_failures': failures,
            if (!baseline) 'send_us': sends,
            'scan_us': scanned,
            'created_us': created,
            'ready_us': ready,
            'data_done_us': dataDone,
            'journal_us': j.writeUs,
            'writes': j.writes,
          }),
        );
      }
    } catch (e) {
      req.response.statusCode = 500;
      req.response.write(e);
    }
    await req.response.close();
  }
}
