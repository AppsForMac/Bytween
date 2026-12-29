// Test-only simulator entry point. Never bind the auto-accept receiver to LAN.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:bytween/core/identity.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/core/receiver.dart';
import 'package:bytween/core/sender.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';

import 'probe.dart';

Future<void> main() async {
  if (!const bool.fromEnvironment('PLATFORM_LAB')) throw StateError('Lab only');
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox.shrink());
  final path = '${Directory.systemTemp.path}/metrics';
  try {
    // Both variants wait for simctl to finish launching and for the app
    // to draw its first frame before the same warm-up and timed trials.
    await WidgetsBinding.instance.endOfFrame;
    final gate = File('$path.go');
    final launch = Stopwatch()..start();
    while (!await gate.exists() ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      if (launch.elapsed > const Duration(minutes: 2)) {
        throw StateError('Simulator launch did not settle');
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final group = int.parse(await gate.readAsString());
    if (group != 0 && group != 1) throw StateError('Unexpected group');
    await measure(File('$path.jsonl'), group);
    await File('$path.done').writeAsString('OK');
  } catch (error, stack) {
    await File('$path.error').writeAsString('$error\n$stack');
    rethrow;
  }
}

Future<void> measure(File results, int group) async {
  final root = await Directory.systemTemp.createTemp('isolated');
  final id = Identity.generate();
  final inbox = Journal(
    Directory('${root.path}/rx'),
    Directory('${root.path}/output'),
  );
  final outbox = Journal(
    Directory('${root.path}/tx'),
    Directory('${root.path}/unused'),
  );
  var watch = Stopwatch();
  var approval = 0;
  final server = Receiver(
    identity: id,
    journal: inbox,
    jobs: [],
    deviceName: () => 'Simulator',
    allowPlain: () => false,
    onUpdate: () {},
    onOffer: (offer) {
      if (offer == null) return;
      approval = watch.elapsedMicroseconds;
      offer.decide(true);
    },
  );
  const host = '127.0.0.1';
  try {
    await inbox.initialize();
    await outbox.initialize();
    await server.start(host: host, port: 0);
    final sender = Sender(outbox, () => 'Lab', Identity.generate(), () {});
    final rng = Random(129);
    final block = Uint8List(1 << 20);
    var workload = 0;
    for (final (count, size) in [
      (1, 8 << 20),
      (1, 64 << 20),
      (32, 2 << 20),
      (128, 64 << 10),
    ]) {
      final inputs = <String>[];
      final checks = <String, Digest>{};
      for (var i = 0; i < count; i++) {
        final name = 'part-$i.bin';
        final f = File('${root.path}/$name');
        final sink = f.openWrite();
        for (var pos = 0; pos < size; pos += block.length) {
          for (var j = 0; j < block.length; j += 4096) {
            block[j] = rng.nextInt(256);
          }
          sink.add(block.sublist(0, min(size - pos, block.length)));
        }
        await sink.close();
        inputs.add(f.path);
        checks[name] = await sha256.bind(f.openRead()).single;
      }
      // Consume the same seeded inputs before selecting this boot's cases.
      if (workload++ % 2 != group) continue;
      for (var trial = 0; trial <= 5; trial++) {
        approval = 0;
        final before = ProcessInfo.currentRss;
        var high = before;
        final sample = Timer.periodic(const Duration(milliseconds: 50), (_) {
          high = max(high, ProcessInfo.currentRss);
        });
        watch = Stopwatch()..start();
        var firstTimeoutUs = 0;
        final Peer peer;
        try {
          peer = await simulatorProbe(
            () => probePeer(host, server.port!, pin: id.pin),
            () => firstTimeoutUs = watch.elapsedMicroseconds,
          );
        } catch (error, stack) {
          sample.cancel();
          Error.throwWithStackTrace(
            StateError(
              'Probe failed for $count x $size, trial $trial, '
              'after ${watch.elapsedMilliseconds} ms (first timeout at ${firstTimeoutUs}us): $error',
            ),
            stack,
          );
        }
        final probe = watch.elapsedMicroseconds;
        final job = await sender.create(
          peer,
          await buildManifest(inputs),
          encrypted: true,
        );
        await sender.run(job);
        watch.stop();
        sample.cancel();
        high = max(high, ProcessInfo.currentRss);
        final incoming = server.jobs[job.id]!;
        if (approval <= 0 ||
            job.state != JobState.complete ||
            incoming.state != JobState.complete ||
            job.done != size * count ||
            incoming.done != job.done) {
          throw StateError('Incomplete transfer: ${job.error}');
        }
        final folder = inbox.destination(incoming);
        final files = await folder
            .list(recursive: true)
            .where((x) => x is File)
            .cast<File>()
            .toList();
        final flush = Stopwatch()..start();
        for (final f in files) {
          final handle = await f.open(mode: FileMode.append);
          try {
            await handle.flush();
          } finally {
            await handle.close();
          }
        }
        flush.stop();
        final outstanding = Map.of(checks);
        for (final f in files) {
          if (outstanding.remove(f.uri.pathSegments.last) !=
              await sha256.bind(f.openRead()).single) {
            throw StateError('Invalid output');
          }
        }
        if (outstanding.isNotEmpty) throw StateError('Missing files');
        final row = {
          'group': group,
          'files': count,
          'size': size,
          'trial': trial,
          'approved_us': approval,
          'probe_us': probe,
          'first_probe_timeout_us': firstTimeoutUs,
          'reported_us': watch.elapsedMicroseconds,
          'extra_sync_us': flush.elapsedMicroseconds,
          'sampled_rss_bytes': high,
          'initial_rss_bytes': before,
          'checked': files.length,
        };
        await results.writeAsString(
          '${jsonEncode(row)}\n',
          mode: FileMode.append,
          flush: true,
        );
        await folder.delete(recursive: true);
      }
    }
  } finally {
    await server.stop();
    await root.delete(recursive: true);
  }
}
