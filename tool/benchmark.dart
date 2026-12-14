import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:fileflow/core/identity.dart';
import 'package:fileflow/core/journal.dart';
import 'package:fileflow/core/models.dart';
import 'package:fileflow/core/receiver.dart';
import 'package:fileflow/core/sender.dart';
import 'package:path/path.dart' as p;

Future<crypto.Digest> _fileDigest(File file) =>
    crypto.sha256.bind(file.openRead()).single;

const _mib = 1024 * 1024;

class BenchResult {
  BenchResult(this.name, this.bytes, this.times, this.cpuSeconds);

  final String name;
  final int bytes;
  final List<Duration> times;
  final double? cpuSeconds;

  double _rate(Duration time) => bytes / _mib / (time.inMicroseconds / 1e6);
  double get best => times.map(_rate).reduce(max);
  double get median {
    final rates = times.map(_rate).toList()..sort();
    return rates[rates.length ~/ 2];
  }

  /// Average CPU use while the rounds ran; 100 is one busy core.
  double? get cpuPercent {
    final cpu = cpuSeconds;
    if (cpu == null) return null;
    final wall = times.fold(0, (sum, t) => sum + t.inMicroseconds) / 1e6;
    return cpu / wall * 100;
  }

  @override
  String toString() =>
      '${name.padRight(28)} ${median.toStringAsFixed(1).padLeft(8)} MiB/s '
      'median ${best.toStringAsFixed(1).padLeft(8)} MiB/s best'
      '${cpuPercent == null ? '' : '  CPU ${cpuPercent!.toStringAsFixed(0)}%'}';
}

/// Cumulative CPU seconds of this process, or null if `ps` is unavailable.
Future<double?> processCpuSeconds() async {
  if (Platform.isWindows) return null;
  try {
    final result = await Process.run('ps', ['-o', 'time=', '-p', '$pid']);
    var text = (result.stdout as String).trim();
    var days = 0;
    if (text.contains('-')) {
      days = int.parse(text.substring(0, text.indexOf('-')));
      text = text.substring(text.indexOf('-') + 1);
    }
    var seconds = 0.0;
    for (final part in text.split(':')) {
      seconds = seconds * 60 + double.parse(part);
    }
    return days * 86400 + seconds;
  } catch (_) {
    return null;
  }
}

/// `loopback` (default), `lan` for the first private IPv4 interface, or an IP.
Future<String> benchmarkHost(String? value) async {
  if (value == null || value == 'loopback') return '127.0.0.1';
  if (value != 'lan') return value;
  for (final interface in await NetworkInterface.list(
    type: InternetAddressType.IPv4,
  )) {
    for (final address in interface.addresses) {
      if (!address.isLoopback && isLocal(address.address)) {
        return address.address;
      }
    }
  }
  throw StateError('No private IPv4 interface found');
}

Future<T> measure<T>(
  String name,
  int bytes,
  int rounds,
  Future<void> Function(int round) body,
  Future<void> Function()? between,
) async {
  final times = <Duration>[];
  final cpuBefore = await processCpuSeconds();
  var cpuPaused = 0.0;
  for (var round = 0; round < rounds; round++) {
    final watch = Stopwatch()..start();
    await body(round);
    times.add(watch.elapsed);
    if (between != null) {
      final pausedAt = await processCpuSeconds();
      await between();
      final resumed = await processCpuSeconds();
      if (pausedAt != null && resumed != null) cpuPaused += resumed - pausedAt;
    }
  }
  final cpuAfter = await processCpuSeconds();
  final result = BenchResult(
    name,
    bytes,
    times,
    cpuBefore == null || cpuAfter == null
        ? null
        : cpuAfter - cpuBefore - cpuPaused,
  );
  stdout.writeln(result);
  return result as T;
}

Future<List<String>> writeFixtures(
  Directory folder,
  int count,
  int size,
) async {
  await folder.create(recursive: true);
  final data = Uint8List(min(size, 4 * _mib));
  for (var i = 0; i < data.length; i++) {
    data[i] = (i * 31 + 7) % 251;
  }
  final paths = [
    for (var i = 0; i < count; i++)
      p.join(folder.path, 'f${i.toString().padLeft(5, '0')}.bin'),
  ];
  Future<void> write(String path) async {
    final file = await File(path).open(mode: FileMode.write);
    try {
      for (var written = 0; written < size; written += data.length) {
        await file.writeFrom(data, 0, min(data.length, size - written));
      }
    } finally {
      await file.close();
    }
  }

  for (var i = 0; i < paths.length; i += 64) {
    await Future.wait(paths.skip(i).take(64).map(write));
  }
  return paths;
}

/// Sends [fixtures] [rounds] times and checks every received file's size and
/// the content of the first and last file.
Future<BenchResult> benchTransfer(
  String name,
  List<String> fixtures, {
  required String host,
  required bool encrypted,
  required int rounds,
  required Directory scratch,
}) async {
  final outgoing = Journal(
    Directory(p.join(scratch.path, 'send')),
    Directory(p.join(scratch.path, 'local')),
  );
  final incoming = Journal(
    Directory(p.join(scratch.path, 'receive')),
    Directory(p.join(scratch.path, 'remote')),
  );
  final receiverIdentity = Identity.generate();
  final receiver = Receiver(
    identity: receiverIdentity,
    journal: incoming,
    jobs: [],
    deviceName: () => 'Benchmark receiver',
    allowPlain: () => true,
    onUpdate: () {},
    onOffer: (offer) => offer?.decide(true),
  );
  await outgoing.initialize();
  await incoming.initialize();
  await receiver.start(host: host, port: 0);
  try {
    final peer = await probePeer(
      host,
      receiver.port!,
      pin: receiverIdentity.pin,
    );
    final sender = Sender(
      outgoing,
      () => 'Benchmark sender',
      Identity.generate(),
      () {},
    );
    final manifest = await buildManifest(fixtures);
    final bytes = manifest.fold(0, (sum, entry) => sum + entry.size);
    final samples = {
      for (final entry in [manifest.first, manifest.last])
        entry.path: await _fileDigest(File(entry.source!)),
    };
    Job? last;
    return await measure(
      '$name ${encrypted ? 'TLS' : 'plain'}',
      bytes,
      rounds,
      (_) async {
        final job = last = await sender.create(
          peer,
          manifest,
          encrypted: encrypted,
        );
        await sender.run(job);
        if (job.state != JobState.complete) {
          throw StateError(job.error ?? job.state.name);
        }
      },
      () async {
        final received = receiver.jobs[last!.id]!;
        final folder = incoming.destination(received);
        for (final entry in manifest) {
          final target = File(safePath(folder.path, entry.path));
          if (await target.length() != entry.size) {
            throw StateError('Received byte count differs for ${entry.path}');
          }
          final expected = samples[entry.path];
          if (expected != null && await _fileDigest(target) != expected) {
            throw StateError('Received SHA-256 differs for ${entry.path}');
          }
        }
        await folder.delete(recursive: true);
      },
    );
  } finally {
    await receiver.stop();
  }
}
