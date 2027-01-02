import 'dart:convert';
import 'dart:io';

import 'package:bytween/core/models.dart';
import 'package:bytween/core/receiver.dart';
import 'package:bytween/core/updates.dart';
import 'package:bytween/main.dart';
import 'package:bytween/portable.dart';
import 'package:bytween/ui/incoming_requests.dart';
import 'package:bytween/ui/theme.dart';
import 'package:bytween/ui/project.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'ui_latency_test.dart' show Sample;

class _HostSample extends Sample {
  void refreshHost() => notifyListeners();
}

void main() {
  testWidgets('TV overlay takes focus from Send and opens Transfers on OK', (
    tester,
  ) async {
    final app = _HostSample();
    final key = GlobalKey<NavigatorState>();
    final routes = <String>[];
    final sub = shellNavigation.stream.listen(routes.add);
    addTearDown(sub.cancel);
    var behind = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: bytweenTheme(),
        shortcuts: tvShortcuts,
        navigatorKey: key,
        builder: (_, child) => IncomingRequestsHost(
          app: app,
          tv: true,
          navigatorKey: key,
          child: child!,
        ),
        home: Scaffold(
          body: FilledButton(
            autofocus: true,
            onPressed: () => behind = true,
            child: const Text('Send'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final offer = ReceiveOffer(app.jobs.first);
    app.pendingOffers.add(offer);
    app.refreshHost();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select, platform: 'android');
    await tester.pumpAndSettle();
    expect(behind, isFalse);
    expect(offer.decided, isTrue);
    expect(offer.explicitlyDeclined, isFalse);
    expect(routes, [shellOpenTransfers]);
    await tester.pumpWidget(const SizedBox.shrink());
    app.dispose();
  });
  testWidgets('A trusted transfer opens Transfers only once per start', (
    tester,
  ) async {
    final app = _HostSample();
    final key = GlobalKey<NavigatorState>();
    final routes = <String>[];
    final sub = shellNavigation.stream.listen(routes.add);
    addTearDown(sub.cancel);
    await tester.pumpWidget(
      MaterialApp(
        theme: bytweenTheme(),
        navigatorKey: key,
        builder: (_, child) => IncomingRequestsHost(
          app: app,
          tv: true,
          navigatorKey: key,
          child: child!,
        ),
        home: const Scaffold(body: Text('Send')),
      ),
    );
    await tester.pumpAndSettle();
    final sample = app.jobs.first;
    final incoming = Job(
      id: 'trusted',
      token: 't',
      peer: sample.peer,
      entries: sample.entries,
      encrypted: true,
      incoming: true,
      state: JobState.receiving,
      created: sample.created,
      offsets: [0],
    );
    app.receiver.jobs[incoming.id] = incoming;
    app.refreshHost();
    await tester.pump();
    app.refreshHost();
    await tester.pump();
    expect(routes, [shellOpenTransfers]);
    incoming.state = JobState.paused;
    app.refreshHost();
    incoming.state = JobState.receiving;
    app.refreshHost();
    await tester.pump();
    expect(routes, [shellOpenTransfers, shellOpenTransfers]);
    await tester.pumpWidget(const SizedBox.shrink());
    app.dispose();
  });
  test('Installed lock authenticates before it can be disabled', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final first = AppLock();
    await first.read();
    await first.change('long test passphrase');
    final next = AppLock();
    await next.read();
    expect(next.enabled.value, isTrue);
    await expectLater(
      next.change(null, current: 'incorrect'),
      throwsA(anything),
    );
    expect(next.enabled.value, isTrue);
    await next.change(null, current: 'long test passphrase');
    final last = AppLock();
    await last.read();
    expect(last.enabled.value, isFalse);
    expect(last.first, isFalse);
  });

  testWidgets('Remote OK accepts the focused TV request and left declines', (
    tester,
  ) async {
    final sample = Sample();
    for (final decline in [false, true]) {
      bool? accepted;
      await tester.pumpWidget(
        MaterialApp(
          shortcuts: tvShortcuts,
          theme: bytweenTheme(),
          home: Scaffold(
            body: FocusScope(
              key: ValueKey(decline),
              autofocus: true,
              child: IncomingRequestCard(
                offer: ReceiveOffer(sample.jobs.first),
                autofocus: true,
                onAnswer: (value) => accepted = value,
                onDetails: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (decline) {
        await tester.sendKeyEvent(
          LogicalKeyboardKey.arrowLeft,
          platform: 'android',
        );
        await tester.pumpAndSettle();
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.select, platform: 'android');
      await tester.pumpAndSettle();
      expect(accepted, !decline);
    }
  });
  testWidgets(
    'First launch offers a direct start once and Settings can enable lock',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final lock = AppLock();
      await lock.read();
      expect(lock.first, isTrue);
      var opened = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: bytweenTheme(),
          home: Scaffold(
            body: LockForm(
              lock: lock,
              startup: true,
              done: () => opened = true,
            ),
          ),
        ),
      );
      await tester.tap(find.text('Yes, set up lock'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('No, open directly'));
      await tester.pumpAndSettle();
      expect(opened, isTrue);
      final next = AppLock();
      await next.read();
      expect(next.first, isFalse);
      expect(next.enabled.value, isFalse);
      await expectLater(next.change('short'), throwsFormatException);
    },
  );
  testWidgets('About shows the dated fallback without a network', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(theme: bytweenTheme(), home: const ProjectPage()),
    );
    await tester.pumpAndSettle();
    expect(find.text('GitHub stars'), findsOneWidget);
    expect(find.textContaining('repeat downloads'), findsOneWidget);
  });
  test(
    'Portable lock migration preserves identity and cannot skip authentication',
    () async {
      final folder = await Directory.systemTemp.createTemp('lock-test');
      addTearDown(() => folder.delete(recursive: true));
      final fresh = AppLock(folder);
      await fresh.read();
      await fresh.change(null);
      final pin = fresh.identity!.pin;
      final restored = AppLock(folder);
      await restored.read();
      expect(restored.first, isFalse);
      expect(restored.identity!.pin, pin);
      const pass = 'testing the lock';
      await restored.change(pass);
      final locked = AppLock(folder);
      await locked.read();
      expect(locked.identity, isNull);
      expect(locked.enabled.value, isTrue);
      await expectLater(
        locked.change(null, current: 'bad'),
        throwsA(isA<Exception>()),
      );
      expect(locked.enabled.value, isTrue);
      await locked.change(null, current: pass);
      final off = AppLock(folder);
      await off.read();
      expect(off.identity!.pin, pin);
      expect(off.enabled.value, isFalse);
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
  test('Update channels only select matching editions and stable upgrades', () {
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('version: $appVersion+'),
    );
    expect(newer('1.2.10', '1.2.9'), isTrue);
    expect(newer('1.2.1', '1.2.1'), isFalse);
    expect(newer('1.2.1', '2.0.0'), isFalse);
    expect(() => newer('2.0.0-rc', '1.2.1'), throwsFormatException);
    expect(
      packageSuffix('windows', 'arm64', zip: true),
      'Windows-arm64-PortableUpdate.exe',
    );
    expect(packageSuffix('windows', 'x64'), 'Windows-x64-Setup.exe');
    expect(packageSuffix('linux', 'arm64', deb: true), 'Linux-arm64.deb');
    expect(packageSuffix('linux', 'x64', image: true), 'Linux-x86_64.AppImage');
    expect(packageSuffix('android', 'arm'), 'Android-and-TV.apk');
    expect(packageSuffix('ios', 'arm64'), isNull);
  });
  test('Refuse forged update feeds and changed files', () async {
    await expectLater(
      Package.verify({
        'payload': base64Encode(utf8.encode('{}')),
        'signature': base64Encode(List.filled(64, 0)),
      }, 'Android-and-TV.apk'),
      throwsA(isA<Exception>()),
    );
    final folder = await Directory.systemTemp.createTemp('update-test');
    addTearDown(() => folder.delete(recursive: true));
    final file = await File('${folder.path}/package').writeAsString('abc');
    const pkg = Package(
      '1.2.1',
      'package',
      3,
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
    await pkg.validate(file);
    await file.writeAsString('abd');
    await expectLater(pkg.validate(file), throwsFormatException);
  });
}
