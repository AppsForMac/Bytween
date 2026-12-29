import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bytween/app_state.dart';
import 'package:bytween/core/identity.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
// The official path_provider test seam lets us isolate every app file.
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.dir, {this.supportsDownloads = true});
  final bool supportsDownloads;
  final Directory dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir.path;
  @override
  Future<String?> getApplicationCachePath() async => dir.path;
  @override
  Future<String?> getDownloadsPath() {
    if (!supportsDownloads) throw UnsupportedError('Downloads unavailable');
    return Future.value('${dir.path}/Downloads');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final id = Identity.generate();
  late Directory dir;
  late Journal journal;
  late File settings;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('bytween-restart-');
    final old = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(dir);
    addTearDown(() async {
      PathProviderPlatform.instance = old;
      await dir.delete(recursive: true);
    });
    FlutterSecureStorage.setMockInitialValues({
      'bytween-identity-v1': jsonEncode({
        'cert': id.certificate,
        'key': id.privateKey,
      }),
    });
    final root = Directory(p.join(dir.path, 'Bytween'));
    journal = Journal(root, Directory(p.join(root.path, 'Received')));
    await journal.initialize();
    settings = File('${root.path}/settings.json');
  });

  test(
    'startup joins independent reads and creates missing parent paths',
    () async {
      final fresh = Directory('${dir.path}/nested/new');
      final other = Journal(fresh, Directory('${fresh.path}/inbox'));
      var reads = 0;
      final value = await other.initializeWith(() {
        reads++;
        return id.pin;
      });
      expect(value, id.pin);
      expect(await other.received.exists(), isTrue);
      expect(await other.imports.exists(), isTrue);
      expect(await other.read(), isEmpty);
      expect(await other.initializeWith<String?>(() async => null), isNull);
      expect(reads, 1);
    },
  );

  test(
    'failed folder setup waits for lookup and preserves existing files',
    () async {
      final blocked = File('${dir.path}/blocked');
      await blocked.writeAsString('keep');
      final other = Journal(journal.root, Directory(blocked.path));
      final read = Completer<String>();
      final operation = other.initializeWith(() => read.future);
      final checked = expectLater(
        operation,
        throwsA(isA<FileSystemException>()),
      );
      read.complete(id.pin);
      await checked;
      expect(await blocked.readAsString(), 'keep');
      await journal.initialize();
    },
  );

  test('startup lookup failures never become a missing identity', () async {
    final error = StateError('locked');
    await expectLater(
      journal.initializeWith<String?>(() => throw error),
      throwsA(same(error)),
    );
    await expectLater(
      journal.initializeWith<String?>(() async => throw error),
      throwsA(same(error)),
    );
    expect(await journal.initializeWith(() async => id.pin), id.pin);
  });

  Future<AppState> load() async {
    final app = await AppState.load();
    addTearDown(app.dispose);
    expect(app.identity.pin, id.pin);
    return app;
  }

  test(
    'desktop Downloads unsupported keeps identity and the private inbox',
    () async {
      PathProviderPlatform.instance = _Paths(dir, supportsDownloads: false);
      final app = await load();
      expect(app.journal.saveFolder.path, journal.received.path);
      await app.updateSettings(deviceName: 'My desktop');
      final restarted = await load();
      expect(restarted.name, 'My desktop');
      expect(restarted.journal.saveFolder.path, journal.received.path);
    },
  );

  test(
    'desktop Downloads follows the system path and preserves the old inbox',
    () async {
      final previous = await load();
      expect(previous.journal.saveFolder.path, previous.journal.received.path);
      final marker = await File('${previous.journal.received.path}/old.txt')
          .writeAsString('old');
      final downloads = await Directory('${dir.path}/Downloads').create();
      final updated = await load();
      final target = updated.journal.saveFolder;
      expect(target.parent.path, await downloads.resolveSymbolicLinks());
      expect(
        target.uri.pathSegments.where((s) => s.isNotEmpty).last,
        'Bytween',
      );
      expect(await target.exists(), isFalse);
      await updated.journal.prepareSaveFolder();
      expect(await target.exists(), isTrue);
      await updated.updateSettings();
      final restored = await load();
      expect(restored.journal.saveFolder.path, target.path);
      expect(restored.hasCustomFolder, isFalse);
      expect(await marker.readAsString(), 'old');
    },
  );

  test(
    'truncated settings do not lock the user out or turn on Receive',
    () async {
      const truncated = '{"receive":false,"name":"Des';
      await settings.writeAsString(truncated);
      final app = await load();
      expect(app.receiveWanted, isFalse);
      expect(app.verified, isEmpty);
      await app.updateSettings(deviceName: 'Recovered');
      final next = await load();
      expect(next.name, 'Recovered');
      expect(next.receiveWanted, isFalse);
      final backups = await journal.root
          .list()
          .where((e) => e.path.contains('settings.json.damaged-'))
          .toList();
      expect(await File(backups.single.path).readAsString(), truncated);
    },
  );
  test(
    'wrong settings types keep valid preferences and drop invalid trust',
    () async {
      await settings.writeAsString(
        jsonEncode({
          'name': 9,
          'collection': {},
          'appearance': 'dark',
          'receive': false,
          'verified': [12, 'not a device', 'a' * 64],
        }),
      );
      final app = await load();
      expect(app.appearance.value, 'dark');
      expect(app.receiveWanted, isFalse);
      expect(app.verified, {'a' * 64});
    },
  );
  test(
    'unreadable bytes in one history record preserve drafts and other jobs',
    () async {
      final draft = await Directory('${journal.imports.path}/${secret()}')
          .create();
      final job = Job(
        id: secret(),
        token: secret(),
        peer: Peer('Sender', '127.0.0.1', 4567, 'b' * 64),
        entries: [const Entry('one.txt', 4)],
        encrypted: true,
        incoming: true,
        state: JobState.complete,
        created: DateTime.now(),
        offsets: [4],
      );
      await journal.write(job);
      final damaged = File(
        '${journal.root.path}/transfers/in-${secret()}.json',
      );
      await damaged.writeAsBytes([0xff, 0xfe]);
      var cleaned = false;
      final jobs = await journal.read(
        cleanDrafts: true,
        cleanDocuments: (_) async {
          cleaned = true;
        },
      );
      expect(jobs.single.id, job.id);
      expect(await draft.exists(), isTrue);
      expect(cleaned, isFalse);
      expect(await damaged.readAsBytes(), [0xff, 0xfe]);
    },
  );

  test(
    'a fresh installation uses normal defaults and valid trust survives',
    () async {
      final fresh = await load();
      expect(fresh.receiveWanted, isTrue);
      final peer = Peer('Desktop', '127.0.0.1', 4567, 'a' * 64);
      await fresh.trust(peer);
      final next = await load();
      expect(next.verified, contains(peer.pin));
      expect(next.receiveWanted, isTrue);
    },
  );

  test(
    'invalid settings bytes and roots are backed up once with receive off',
    () async {
      for (final payload in [
        [0xc3, 0x28],
        utf8.encode('[]'),
        utf8.encode('null'),
      ]) {
        await settings.writeAsBytes(payload);
        final app = await load();
        expect(app.receiveWanted, isFalse);
        final persisted = await load();
        expect(persisted.receiveWanted, isFalse);
        expect(persisted.verified, isEmpty);
      }
      final files = await journal.root
          .list()
          .where((e) => e.path.contains('settings.json.damaged-'))
          .toList();
      expect(files, hasLength(3));
    },
  );

  test(
    '1.0.2 upgrade keeps identity, consent and saved peers across a rewrite',
    () async {
      final trusted = Peer('Laptop', '127.0.0.1', 4567, 'a' * 64);
      final manual = Peer('Phone', '127.0.0.1', 4568, 'b' * 64);
      final unknown = Peer('Other', '127.0.0.1', 4569, 'c' * 64);
      await settings.writeAsString(
        jsonEncode({
          'name': 'Desk',
          'receive': false,
          'notifications': true,
          'desktopDockEnabled': true,
          'verified': [trusted.pin, manual.pin],
          'savedDevices': [trusted.toJson(), manual.toJson(), unknown.toJson()],
          'autoAccept': [trusted.pin, unknown.pin],
        }),
      );
      void check(AppState state) {
        expect(state.name, 'Desk');
        expect(state.receiveWanted, isFalse);
        expect(state.notificationsEnabled, isTrue);
        expect(state.desktopDockEnabled, isFalse);
        expect(
          state.savedDevices.map((p) => p.pin),
          unorderedEquals([trusted.pin, manual.pin]),
        );
        expect(state.autoAccepts(trusted.pin), isTrue);
        expect(state.autoAccepts(manual.pin), isFalse);
        expect(state.autoAccepts(unknown.pin), isFalse);
        expect(state.chat.allowed(trusted.pin), isFalse);
      }

      final upgraded = await load();
      check(upgraded);
      await upgraded.updateSettings();
      check(await load());
    },
  );

  test('malformed receive choice stays off', () async {
    await settings.writeAsString(
      '{"receive":"false","verified":true,"name":"TV"}',
    );
    final app = await load();
    expect(app.receiveWanted, isFalse);
    expect(app.name, 'TV');
    expect(app.verified, isEmpty);
  });
}
