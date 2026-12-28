// Loopback-only correctness test with the actual native transport loaded.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:bytween/core/identity.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/sender.dart';
import 'package:bytween/core/receiver.dart';
import 'package:bytween/core/range_worker.dart';

Future<void> main() async {
  if (!hasRangeWorkers) throw StateError('Missing native transport');
  const host = '127.0.0.1';
  final root = await Directory.systemTemp.createTemp('bytween-check-');
  final id = Identity.generate();
  final source = Journal(
    Directory('${root.path}/send'),
    Directory('${root.path}/unused'),
  );
  final destination = Journal(
    Directory('${root.path}/receive'),
    Directory('${root.path}/out'),
  );
  final receiver = Receiver(
    identity: id,
    journal: destination,
    jobs: [],
    deviceName: () => 'Loopback',
    allowPlain: () => false,
    onUpdate: () {},
    onOffer: (offer) => offer?.decide(true),
  );
  try {
    await source.initialize();
    await destination.initialize();
    await receiver.start(host: host, port: 0);
    final peer = await probePeer(host, receiver.port!, pin: id.pin);
    final sender = Sender(
      source,
      () => 'Loopback sender',
      Identity.generate(),
      () {},
    );
    final random = Random(2512);
    final file = File('${root.path}/input.bin');
    final buffer = Uint8List(1 << 20);
    for (final (mib, tail, workers) in [
      (8, 3, 4),
      (32, 0, 8),
      (64, 0, 4),
      (128, 0, 4),
    ]) {
      final w = await file.open(mode: FileMode.write);
      try {
        for (var i = 0; i < mib; i++) {
          for (var j = 0; j < buffer.length; j += 4096) {
            buffer[j] = random.nextInt(256);
          }
          await w.writeFrom(buffer);
        }
        await w.writeFrom(buffer, 0, tail);
      } finally {
        await w.close();
      }
      final job = await sender.create(
        peer,
        await buildManifest([file.path]),
        encrypted: true,
      );
      var sockets = 0, received = 0;
      var valid = true;
      onRangeCheckpoint =
          (
            parts,
            bytes,
            worker,
            flush,
            journal,
            initial,
            started,
            group,
            offset,
            syncStart,
            syncEnd,
          ) {
            sockets += parts;
            received += bytes;
            valid =
                valid &&
                parts > 0 &&
                bytes > 0 &&
                worker > 0 &&
                flush >= 0 &&
                journal >= 0 &&
                started >= 0 &&
                offset >= 0 &&
                offset + bytes <= (mib << 20) + tail &&
                syncStart == 0 &&
                syncEnd == 0 &&
                (group > 0) ==
                    (mib >= 64 && fixedRangeDrive(root.absolute.path)) &&
                initial >= 0 &&
                initial <= (mib << 20) + tail &&
                (!Platform.isWindows || mib < 64 || initial == mib << 20);
          };
      final before = completedWorkerRanges;
      await sender.run(job);
      onRangeCheckpoint = null;
      if (!valid || sockets != workers || received != (mib << 20) + tail) {
        throw StateError(
          'Incomplete range diagnostics: $sockets sockets, $received bytes',
        );
      }
      final incoming = receiver.jobs[job.id]!;
      final copy = File('${destination.destination(incoming).path}/input.bin');
      if (job.state != JobState.complete ||
          incoming.state != JobState.complete ||
          completedWorkerRanges - before != workers * 2 ||
          incoming.done != await file.length() ||
          await sha256.bind(copy.openRead()).single !=
              await sha256.bind(file.openRead()).single) {
        throw StateError(
          'Failed $mib MiB: ${job.error}, completed ${completedWorkerRanges - before} endpoints',
        );
      }
      stdout.writeln('Verified $mib MiB + $tail bytes over $workers sockets');
    }
    for (final (count, bytes) in [(32, 2 << 20), (128, 64 << 10)]) {
      final paths = <String>[];
      for (var i = 0; i < count; i++) {
        buffer[0] = i;
        final photo = File('${root.path}/image-$i.bin');
        final out = await photo.open(mode: FileMode.write);
        try {
          for (var n = 0; n < bytes; n += buffer.length) {
            await out.writeFrom(buffer, 0, min(buffer.length, bytes - n));
          }
        } finally {
          await out.close();
        }
        paths.add(photo.path);
      }
      final batch = await sender.create(
        peer,
        await buildManifest(paths),
        encrypted: true,
      );
      final before = completedWorkerRanges;
      var acknowledged = 0;
      var durableFiles = 0;
      var traces = 0;
      onBundleCheckpoint =
          (files, batches, journal, tail, snapshots, refreshed) {
            if (snapshots < 0 ||
                refreshed < 0 ||
                refreshed > files ||
                (snapshots == 0 && refreshed > 0)) {
              throw StateError('Invalid synced bundle progress');
            }
            if (batches < 1 || batches > files || journal < 0 || tail < 0) {
              throw StateError('Invalid bundle checkpoint measurements');
            }
            durableFiles += files;
            traces++;
          };
      onUploadAcknowledged = (name) {
        if (name == 'workerBundle') acknowledged++;
      };
      try {
        await sender.run(batch);
      } finally {
        onUploadAcknowledged = null;
        onBundleCheckpoint = null;
      }
      final received = receiver.jobs[batch.id]!;
      if (batch.state != JobState.complete ||
          received.state != JobState.complete ||
          acknowledged != 4 ||
          durableFiles != count ||
          traces != 4 ||
          completedWorkerRanges - before != 8 ||
          received.done != count * bytes) {
        throw StateError(
          'Bundle: ${batch.error}, acknowledged $acknowledged, endpoints ${completedWorkerRanges - before}',
        );
      }
      for (var i = 0; i < count; i++) {
        final saved = File(
          '${destination.destination(received).path}/image-$i.bin',
        );
        if (await sha256.bind(saved.openRead()).single !=
            await sha256.bind(File(paths[i]).openRead()).single) {
          throw StateError('Content mismatch at #$i');
        }
      }
      stdout.writeln(
        'Verified $count files of $bytes bytes over four native bundles',
      );
    }
    final dest = await File('${root.path}/partial.bin').create();
    final group = (await RangeGroup.open(
      file: dest,
      host: host,
      offset: 0,
      length: smallWorkerMinimum,
      encrypted: true,
      parts: 4,
      receiver: id,
    ))!;
    final targets = group.endpoints.toList();
    targets[1] = (port: targets[1].port, ticket: secret());
    final result = group.finish(() => false, (_) {});
    final send = (await RangeGroup.open(
      file: file,
      host: host,
      offset: 0,
      length: smallWorkerMinimum,
      encrypted: true,
      parts: 4,
      peer: peer,
      targets: targets,
    ))!;
    await send.finish(() => false, (_) {});
    if (await result) throw StateError('Accepted failed slice');
    final waiting = (await RangeGroup.open(
      file: dest,
      host: host,
      offset: 0,
      length: smallWorkerMinimum,
      encrypted: true,
      parts: 4,
      receiver: id,
    ))!;
    if (await waiting
        .finish(() => true, (_) {})
        .timeout(const Duration(seconds: 2))) {
      throw StateError('Accepted cancelled group');
    }
    stdout.writeln('Rejected invalid ticket and cancelled group');
  } finally {
    await receiver.stop();
    await root.delete(recursive: true);
  }
}
