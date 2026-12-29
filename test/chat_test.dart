import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bytween/app_state.dart';
import 'package:bytween/core/chat.dart';
import 'package:bytween/core/identity.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/core/receiver.dart';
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
    root = await Directory.systemTemp.createTemp('bytween-chat-');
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
      expect(b.chat.unreadCount, 0);
      await b.receiver.stop();
      expect(b.receiver.verificationHost, isNull);
    },
  );

  test(
    'verification rejects chat challenges, invalid signatures and replay',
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

      expect(await post(b.receiver.chat!.challenge(host), bob.pin), 403);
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

  test('direct TLS messages, unread state, lifecycle and disconnect', () async {
    await a.chat.refresh(bob);
    expect(a.chat.presence(bob.pin), Presence.online);
    expect(b.chat.unreadCount, 0);
    b.chat.foreground(false);
    await a.chat.send(bob, 'Hi! 🙂\nHow are you?');
    expect(a.chat.presence(bob.pin), Presence.away);
    expect(b.chat.thread(alice.pin).single.text, 'Hi! 🙂\nHow are you?');
    expect(b.chat.thread(alice.pin).single.incoming, isTrue);
    expect(b.chat.unreadCount, 1);
    expect(b.pendingOffers, isEmpty);
    expect(b.transferRecords, isEmpty);
    b.chat.view(alice.pin);
    b.chat.foreground(true);
    expect(b.chat.unreadCount, 0);
    await b.chat.send(alice, 'Good!');
    expect(a.chat.thread(bob.pin).first.text, 'Good!');
    expect(a.chat.presence(bob.pin), Presence.online);
    await b.receiver.stop();
    await a.chat.refresh(bob);
    expect(a.chat.presence(bob.pin), Presence.offline);
    await expectLater(a.chat.send(bob, 'unsent'), throwsException);
    expect(a.chat.thread(bob.pin), hasLength(2));
  });

  test(
    'only a saved, verified pair with Receive on can exchange messages',
    () async {
      await b.removeSavedDevice(alice.pin);
      await expectLater(
        a.chat.send(bob, 'No'),
        throwsA(isA<TransferException>()),
      );
      expect(b.chat.unreadCount, 0);
      await b.saveVerifiedDevice(alice);
      b.receiver.acceptTransfers = false;
      await expectLater(a.chat.send(bob, 'No'), throwsException);
      b.receiver.acceptTransfers = true;
      final wrong = Peer('Wrong', host, bob.port, Identity.generate().pin);
      await a.saveVerifiedDevice(wrong);
      await expectLater(a.chat.send(wrong, 'wrong pin'), throwsException);
      expect(b.chat.thread(alice.pin), isEmpty);
      await a.chat.send(bob, 'hello');
      await b.forgetDevices();
      await b.saveVerifiedDevice(alice);
      expect(b.chat.thread(alice.pin), isEmpty);
      expect(b.chat.unreadCount, 0);
    },
  );

  test(
    'single-use signed challenge rejects replay, edits and wrong target',
    () {
      final inbox = b.receiver.chat!;
      Map<String, dynamic> envelope({String? target, String text = 'hello'}) =>
          readChatEnvelope(
            left.encodeSignedOffer(target ?? bob.pin, {
              'kind': chatKind,
              'pin': alice.pin,
              'text': text,
              'away': false,
              'challenge': inbox.challenge(host),
            }),
          );
      final valid = envelope();
      expect(inbox.receive(host, valid), Presence.online);
      expect(inbox.receive(host, valid), isNull);
      final tampered = envelope();
      tampered['offer']['text'] = 'changed';
      expect(inbox.receive(host, tampered), isNull);
      expect(inbox.receive(host, envelope(target: alice.pin)), isNull);
      expect(
        inbox.receive(host, envelope(text: 'a' * (chatLimit + 1))),
        isNull,
      );
      expect(inbox.receive(host, envelope(text: '   ')), isNull);
      expect(inbox.receive('127.0.0.2', envelope()), isNull);
      final stale = envelope();
      inbox.reset();
      expect(inbox.receive(host, stale), isNull);
      expect(b.chat.unreadCount, 1);
    },
  );

  Future<File> content() =>
      File(p.join(root.path, 'brief.txt')).writeAsString('Chat file ✓');
  for (final action in ['accept', 'decline', 'auto', 'forget']) {
    test(
      'file $action stays inline and preserves encrypted transfer policy',
      () async {
        final file = await content();
        if (action == 'auto') await b.setAutoAccept(alice.pin, true);
        final visible = Completer<ReceiveOffer>();
        b.chat.addListener(() {
          final job = b.chat.thread(alice.pin).firstOrNull?.job;
          if (job == null || visible.isCompleted) return;
          final offer = b.chat.request(job);
          if (offer != null) visible.complete(offer);
        });
        final transfer = a.chat.sendFiles(bob, [file.path]);
        transfer.ignore();
        final offer = await visible.future.timeout(const Duration(seconds: 8));
        expect(b.pendingOffers, isEmpty);
        expect(b.offer, isNull);
        expect(offer.job.encrypted, isTrue);
        expect(offer.job.chat, isTrue);
        expect(offer.decided, action == 'auto');
        if (action == 'forget') {
          await b.removeSavedDevice(alice.pin);
        } else if (action != 'auto') {
          expect(b.receiver.jobs, isEmpty);
          offer.decide(action == 'accept');
        }
        await transfer;
        final incoming = b.receiver.jobs.values.single;
        final outgoing = a.jobs.single;
        expect(b.dockJobs, isEmpty);
        expect(b.chat.request(incoming), isNull);
        expect(Job.fromJson(incoming.toJson()).chat, isTrue);
        expect(outgoing.chat, isTrue);
        if (action == 'decline' || action == 'forget') {
          expect(incoming.state, JobState.declined);
          expect(outgoing.state, JobState.declined);
        } else {
          expect(incoming.state, JobState.complete, reason: outgoing.error);
          expect(outgoing.state, JobState.complete);
          final copy = File(
            p.join(b.journal.destination(incoming).path, 'brief.txt'),
          );
          expect(await copy.readAsBytes(), await file.readAsBytes());
        }
      },
    );
  }

  test(
    'chat files cannot use plaintext or fall back to regular offers',
    () async {
      final file = await content();
      await expectLater(
        a.createJob(bob, [file.path], false, chat: true),
        throwsException,
      );
      await b.removeSavedDevice(alice.pin);
      await a.chat.sendFiles(bob, [file.path]);
      expect(a.jobs.single.state, JobState.interrupted);
      expect(b.pendingOffers, isEmpty);
      expect(b.receiver.jobs, isEmpty);
      expect(b.chat.unreadCount, 0);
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
