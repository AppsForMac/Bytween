import 'dart:convert';
import 'dart:io';

import 'package:bytween/app_state.dart';
import 'package:bytween/core/identity.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/core/verification.dart';
import 'package:bytween/ui/incoming_requests.dart';
import 'package:bytween/ui/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

class _Binding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  _Binding();
  const host = '127.0.0.1';
  late Directory root;
  late AppState a, b;
  late Peer alice, bob;
  final left = Identity.generate();
  final right = Identity.generate();
  Future<AppState> start(Identity identity, String name) async {
    final journal = Journal(
      Directory(p.join(root.path, name)),
      Directory(p.join(root.path, name, 'files')),
    );
    await journal.initialize();
    final app = AppState(journal, identity, [], name, false);
    await app.receiver.start(host: host, port: 0);
    return app;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('bytween-verify-');
    a = await start(left, 'Alice');
    b = await start(right, 'Bob');
    alice = Peer(a.name, host, a.receiver.port!, left.pin);
    bob = Peer(b.name, host, b.receiver.port!, right.pin);
    await a.saveVerifiedDevice(bob);
    await b.saveVerifiedDevice(alice);
  });
  tearDown(() async {
    for (final app in [a, b]) {
      await app.receiver.stop();
      app.dispose();
    }
    await deleteSettled(root);
  });

  test(
    'only explicit pinned comparison displays the code, with no trust changes',
    () async {
      await a.forgetDevices();
      await b.forgetDevices();
      await a.connect(bob, useDiscoveredAddresses: false);
      expect(b.receiver.verificationHost, isNull);
      final wrong = Peer('Other', host, bob.port, Identity.generate().pin);
      expect(await a.sender.requestVerification(wrong), isFalse);
      b.receiver.acceptTransfers = false;
      expect(await a.sender.requestVerification(bob), isFalse);
      b.receiver.acceptTransfers = true;
      expect(b.receiver.verificationHost, isNull);
      expect(await a.sender.requestVerification(bob), isTrue);
      expect(b.receiver.verificationHost, host);
      expect(await a.sender.requestVerification(bob), isFalse);
      expect(a.verified, isEmpty);
      expect(b.verified, isEmpty);
      expect(b.savedDevices, isEmpty);
      expect(b.pendingOffers, isEmpty);
      await b.receiver.stop();
      expect(b.receiver.verificationHost, isNull);
    },
  );

  test('removed messaging endpoint cannot accept requests', () async {
    final client = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..badCertificateCallback = (cert, _, _) => digest(cert.der) == bob.pin;
    addTearDown(() => client.close(force: true));
    final request = await client.postUrl(
      Uri(scheme: 'https', host: host, port: bob.port, path: '/v1/chat'),
    );
    final response = await request.close();
    await response.drain<void>();
    expect(response.statusCode, HttpStatus.notFound);
    expect(b.pendingOffers, isEmpty);
  });

  test(
    'verification rejects unknown challenges, invalid signatures and replay',
    () async {
      final client = HttpClient(
        context: SecurityContext(withTrustedRoots: false),
      )..badCertificateCallback = (cert, _, _) => digest(cert.der) == bob.pin;
      addTearDown(() => client.close(force: true));
      final uri = Uri(
        scheme: 'https',
        host: host,
        port: bob.port,
        path: verificationPath,
      );
      final get = await client.getUrl(uri);
      final data = jsonDecode(
        await (await get.close()).transform(utf8.decoder).join(),
      );
      final nonce = data['challenge'] as String;
      Future<int> post(String challenge, String target) async {
        final request = await client.postUrl(uri);
        request.add(
          left.encodeSignedOffer(target, {
            'kind': verificationKind,
            'pin': alice.pin,
            'challenge': challenge,
          }),
        );
        final result = await request.close();
        await result.drain<void>();
        return result.statusCode;
      }

      expect(await post(secret(), bob.pin), 403);
      expect(await post(nonce, alice.pin), 403);
      expect(await post(nonce, bob.pin), 403);
      expect(b.receiver.verificationHost, isNull);
      expect(await a.sender.requestVerification(bob), isTrue);
    },
  );

  testWidgets(
    'code appears above the current page and dismisses without approval',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 620);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final key = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          theme: bytweenTheme(),
          navigatorKey: key,
          builder: (_, child) =>
              IncomingRequestsHost(app: b, navigatorKey: key, child: child!),
          home: const Scaffold(body: Text('Current page')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Connection request'), findsNothing);
      expect(
        await tester.runAsync(() => a.sender.requestVerification(bob)),
        isTrue,
      );
      await tester.pumpAndSettle();
      expect(find.text('Connection request'), findsOneWidget);
      expect(find.text(bob.code), findsOneWidget);
      expect(find.text('Current page'), findsOneWidget);
      expect(find.text('Accept'), findsNothing);
      await tester.tap(find.text('Dismiss'));
      await tester.pumpAndSettle();
      expect(find.text(bob.code), findsNothing);
      expect(
        await tester.runAsync(() => a.sender.requestVerification(bob)),
        isFalse,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'the desktop notch requires a fresh opt-in which survives restarts',
    () async {
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(paths, (_) async => root.path);
      FlutterSecureStorage.setMockInitialValues({});
      addTearDown(() {
        messenger.setMockMethodCallHandler(paths, null);
        FlutterSecureStorage.setMockInitialValues({});
      });
      final prefs = File(p.join(root.path, 'Bytween', 'settings.json'));
      await prefs.create(recursive: true);
      await prefs.writeAsString(jsonEncode({'desktopDockEnabled': true}));
      final first = await AppState.load();
      expect(first.desktopDockEnabled, isFalse);
      await first.setDesktopDockEnabled(true);
      final second = await AppState.load();
      expect(second.desktopDockEnabled, isTrue);
      await second.setDesktopDockEnabled(false);
      final last = await AppState.load();
      expect(last.desktopDockEnabled, isFalse);
      first.dispose();
      second.dispose();
      last.dispose();
    },
  );
}
