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

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!const bool.fromEnvironment('PHONE_CI') || !hasRangeWorkers) {
    throw StateError('CI emulator only');
  }
  runApp(const SizedBox());
  final root = (await getApplicationSupportDirectory()).path;
  final j = Journal(Directory('$root/state'), Directory('$root/inbox'));
  await j.initialize();
  final sender = Sender(j, () => 'Phone lab', Identity.generate(), () {});
  final peer = await probePeer('10.0.2.2', defaultPort);
  final control = await HttpServer.bind('127.0.0.1', 48888);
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
        final timer = Stopwatch()..start();
        final job = await sender.create(
          peer,
          await buildManifest(files),
          encrypted: mode == 'tls',
        );
        await sender.run(job);
        timer.stop();
        if (job.state != JobState.complete || job.done != job.total) {
          throw StateError('Transfer failed: ${job.error}');
        }
        req.response.write(
          jsonEncode({
            'bytes': job.total,
            'seconds': timer.elapsedMicroseconds / 1e6,
            'workers': completedWorkerRanges - ranges,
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
