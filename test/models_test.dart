import 'dart:async';
import 'dart:io';

import 'package:bytween/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'desktop selection and provider walk agree across windows and folders',
    () async {
      final dir = await Directory.systemTemp.createTemp('walk');
      addTearDown(() => dir.delete(recursive: true));
      final paths = <String>[];
      for (var i = 0; i < 65; i++) {
        final file = File('${dir.path}/${i % 4}/item-$i');
        await file.create(recursive: true);
        await file.writeAsString('item $i');
        paths.add(file.path);
      }
      await Directory('${dir.path}/empty').create();
      for (final roots in [
        [paths.first],
        [dir.path],
        [...paths.reversed, paths.first, paths.last],
      ]) {
        final direct = await buildManifest(roots);
        final provider = await buildManifest(roots, statSource: FileStat.stat);
        expect(
          direct.map((e) => e.toJson(local: true)),
          provider.map((e) => e.toJson(local: true)),
        );
      }
    },
  );

  test(
    'a missing item in a later scan window aborts the whole batch',
    () async {
      final dir = await Directory.systemTemp.createTemp('missing');
      addTearDown(() => dir.delete(recursive: true));
      final file = await File('${dir.path}/source').create();
      await expectLater(
        buildManifest([...List.filled(33, file.path), '${dir.path}/missing']),
        throwsA(isA<FileSystemException>()),
      );
    },
  );

  test('a folder scan never includes linked files or follows cycles', () async {
    if (Platform.isWindows) return; // Creating links can require elevation.
    final dir = await Directory.systemTemp.createTemp('links');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File('${dir.path}/item').create();
    final link = await Link('${dir.path}/linked').create(file.path);
    await Link('${dir.path}/cycle').create(dir.path);
    expect((await buildManifest([dir.path])).map((e) => e.source), [
      dir.path,
      file.path,
    ]);
    await expectLater(buildManifest([link.path]), throwsFormatException);
  });

  test(
    'bounded parallel metadata keeps selection and duplicate-name order',
    () async {
      final dir = await Directory.systemTemp.createTemp('manifest');
      addTearDown(() => dir.delete(recursive: true));
      final paths = <String>[];
      for (var i = 0; i < 18; i++) {
        final file = File('${dir.path}/$i/item.dat');
        await file.create(recursive: true);
        await file.writeAsString('$i');
        paths.add(file.path);
      }
      var active = 0, peak = 0;
      final list = await buildManifest(
        paths,
        statSource: (path) async {
          active++;
          if (active > peak) peak = active;
          try {
            await Future<void>.delayed(
              Duration(milliseconds: 20 - paths.indexOf(path)),
            );
            return await File(path).stat();
          } finally {
            active--;
          }
        },
      );
      expect(peak, inInclusiveRange(2, 8));
      expect(active, 0);
      expect(list.map((e) => e.source), paths);
      expect(list[1].path, 'item (2).dat');
      expect(list.last.path, 'item (18).dat');
    },
  );

  test(
    'manifest fills free slots without crossing the lookahead bound',
    () async {
      final dir = await Directory.systemTemp.createTemp('rolling');
      addTearDown(() => dir.delete(recursive: true));
      final files = [for (var i = 0; i < 35; i++) File('${dir.path}/$i')];
      await Future.wait(files.map((f) => f.create()));
      final paths = files.map((f) => f.path).toList();
      final first = Completer<void>();
      final lastInWindow = Completer<void>();
      final started = <String>{};
      final pending = buildManifest(
        paths,
        statSource: (path) async {
          started.add(path);
          if (path == paths.first) await first.future;
          if (path == paths[31]) lastInWindow.complete();
          return File(path).stat();
        },
      );
      try {
        await lastInWindow.future.timeout(const Duration(seconds: 5));
        expect(started, isNot(contains(paths[32])));
      } finally {
        first.complete();
      }
      expect((await pending).map((e) => e.source), paths);
    },
  );

  test(
    'manifest failure settles in-flight workers and stops assigning paths',
    () async {
      final dir = await Directory.systemTemp.createTemp('failed-metadata');
      addTearDown(() => dir.delete(recursive: true));
      final f = await File('${dir.path}/item').create();
      var started = 0, active = 0;
      await expectLater(
        buildManifest(
          List.filled(40, f.path),
          statSource: (path) async {
            if (++started == 1) throw const FileSystemException('unavailable');
            active++;
            try {
              await Future<void>.delayed(Duration.zero);
              return await f.stat();
            } finally {
              active--;
            }
          },
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(started, lessThanOrEqualTo(8));
      expect(active, 0);
    },
  );

  final pin = 'a' * 64;

  test('QR pairing identifies a local receiver and expires', () {
    final now = DateTime.utc(2026);
    final peer = Peer(
      'Studio PC',
      '192.168.3.8',
      defaultPort,
      pin,
      invite: secret(),
    );
    final value = peer.qr(now.add(const Duration(minutes: 2)));
    final decoded = Peer.parseQr(value, now: now);
    expect(decoded.toJson(), peer.toJson());
    expect(decoded.code, 'AAAA AAAA AAAA AAAA');
    expect(
      () => Peer.parseQr(value, now: now.add(const Duration(minutes: 3))),
      throwsFormatException,
    );
    expect(
      () => Peer.parseQr(
        Peer(
          'Wrong',
          '8.8.8.8',
          defaultPort,
          pin,
          invite: secret(),
        ).qr(now.add(const Duration(minutes: 1))),
        now: now,
      ),
      throwsFormatException,
    );
  });

  test(
    'transfer time uses live bytes and leaves unsampled files waiting',
    () async {
      final job = Job(
        id: secret(),
        token: secret(),
        peer: Peer('PC', '192.168.1.2', defaultPort, pin),
        entries: const [Entry('a.bin', 100), Entry('b.bin', 300)],
        encrypted: true,
        incoming: false,
        state: JobState.sending,
        created: DateTime.now(),
        offsets: [50, 0],
      )..speed = 40;
      expect(job.remainingBytes, 350);
      expect(job.eta, const Duration(seconds: 9));
      job.addTransferBytes(0, 10);
      expect(job.fileProgress(0), 60);
      expect(job.eta, const Duration(seconds: 9));
      expect(job.etaForEntry(0), isNull);
      expect(job.etaForEntry(1), isNull);
      await Future<void>.delayed(const Duration(milliseconds: 260));
      expect(job.addTransferBytes(0, 20), isTrue);
      expect(job.etaForEntry(0), isNotNull);
      expect(job.etaForEntry(1), isNull);
      expect(job.eta, greaterThan(job.etaForEntry(0)!));
      job.removeTransferBytes(0, 30);
      job.offsets[0] = 100;
      expect(job.completedFiles, 1);
      job.resetTransferMetrics();
      expect(job.eta, isNull);
    },
  );

  test(
    'rejects unsafe paths, portable filename conflicts, and missing parents',
    () {
      for (final path in [
        '../escape',
        '/absolute',
        r'C:\escape',
        'NUL.txt',
        'file.',
        'a//b',
      ]) {
        expect(
          () => Entry.fromJson({'path': path, 'size': 0, 'directory': false}),
          throwsFormatException,
          reason: path,
        );
      }
      expect(
        () => Entry.validate([const Entry('folder/item', 3)]),
        throwsFormatException,
      );
      expect(
        () => Entry.validate([const Entry('test', 3), const Entry('TEST', 4)]),
        throwsFormatException,
      );
    },
  );

  test('portable names fit whole Unicode characters into 180 bytes', () {
    for (final (letter, width) in [('a', 1), ('é', 2), ('界', 3), ('🐦', 4)]) {
      final exact = letter * (180 ~/ width);
      expect(cleanName('${exact}x'), exact);
      final prefix = 'a' * (181 - width);
      expect(cleanName('$prefix${letter}z'), prefix);
    }
    expect(cleanName('界' * 10000), '界' * 60);
    expect(cleanName('cOm¹.txt. '), '_cOm¹.txt');
    expect(cleanName('nUL . '), '_nUL');
    expect(cleanName('a?b\u0000. '), 'a_b_');
    expect(cleanName(' . . '), '_');
  });

  test('duplicate suffixes share the byte budget with the extension', () {
    final stem = '🐦' * 44;
    final name = '$stem.dat';
    final used = <String>{};
    expect(uniqueName(name, used), name);
    for (var i = 2; i <= 10; i++) {
      final expected = '🐦' * (i == 10 ? 42 : 43);
      expect(uniqueName(name, used), '$expected ($i).dat');
    }
    final longExtension = 'file.${'é' * 74}';
    expect(uniqueName(longExtension, {longExtension}), 'file (2)');
  });

  test(
    'local manifest rejects excessive depth just like received entries',
    () async {
      final root = await Directory.systemTemp.createTemp('depth');
      addTearDown(() => root.delete(recursive: true));
      final relative = List.filled(33, 'd').join('/');
      await Directory('${root.path}/$relative').create(recursive: true);
      await expectLater(
        buildManifest(['${root.path}/d']),
        throwsFormatException,
      );
      expect(
        () => Entry.fromJson(Entry(relative, 0, directory: true).toJson()),
        throwsFormatException,
      );
    },
  );

  test('cleanName never ends a cut long name with a dot or space', () {
    for (final name in [
      '${'a' * 179}.txt',
      '${'a' * 179} bc',
      '${'é' * 89}. x',
    ]) {
      final clean = cleanName(name);
      expect(clean, isNot(endsWith('.')));
      expect(clean, isNot(endsWith(' ')));
      expect(cleanName(clean), clean);
      expect(
        () => Entry.fromJson({'path': clean, 'size': 1, 'directory': false}),
        returnsNormally,
      );
    }
  });
}
