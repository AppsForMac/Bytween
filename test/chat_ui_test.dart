import 'dart:io';

import 'package:bytween/app_state.dart';
import 'package:bytween/core/chat.dart';
import 'package:bytween/core/identity.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/core/receiver.dart';
import 'package:bytween/ui/chat.dart';
import 'package:bytween/ui/home.dart';
import 'package:bytween/ui/incoming_requests.dart';
import 'package:bytween/ui/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _LocalChat extends ChatSession {
  _LocalChat(super.app);
  @override
  Future<void> refresh(Peer peer) async {}
}

class _Preview extends AppState {
  _Preview(this.peer)
    : super(
        Journal(Directory('/unused'), Directory('/unused/received')),
        Identity.generate(),
        [],
        'Desk',
        false,
      ) {
    verified.add(peer.pin);
  }
  final Peer peer;
  late final _session = _LocalChat(this);
  @override
  ChatSession get chat => _session;
  @override
  bool get listening => true;
  @override
  bool get supportsNativeImport => true;
  @override
  Future<List<String>> importMobile({required bool folder}) async => [
    'draft.png',
  ];
  @override
  Future<void> removeUnusedImport(String path) async {}
  @override
  bool isDeviceSaved(String pin) => pin == peer.pin;
  @override
  List<Peer> get savedDevices => [peer];
  @override
  void startAutoReceive() {}
  @override
  Future<void> discover({bool refresh = false}) async {}
}

void main() {
  for (final width in [320, 1180]) {
    testWidgets('Chats at $width px, unread badge and silent file request', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width.toDouble(), 710);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final peer = Peer(
        'My long device name',
        '127.0.0.1',
        47437,
        Identity.generate().pin,
      );
      final app = _Preview(peer);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          theme: bytweenTheme(),
          builder: (_, child) => IncomingRequestsHost(
            app: app,
            navigatorKey: navigator,
            child: child!,
          ),
          home: Home(state: app),
        ),
      );
      await tester.pumpAndSettle();
      app.chat.incoming(peer.pin, 'Hello!', Presence.away);
      await tester.pumpAndSettle();
      expect(app.chat.unreadCount, 1);
      expect(find.text('Hello!'), findsNothing);
      expect(find.byType(Dialog), findsNothing);
      await tester.tap(find.text('Chats').first);
      await tester.pumpAndSettle();
      expect(find.text('Away'), findsOneWidget);
      await tester.tap(find.text(peer.name).first);
      await tester.pumpAndSettle();
      expect(find.byType(DirectChat), findsOneWidget);
      expect(app.chat.unreadCount, 0);
      expect(find.text('Hello!'), findsOneWidget);
      expect(find.byTooltip('Attach files'), findsOneWidget);
      await tester.tap(find.byTooltip('Attach files'));
      await tester.pumpAndSettle();
      expect(find.text('draft.png'), findsOneWidget);
      expect(app.jobs, isEmpty);
      expect(find.text('Send files'), findsOneWidget);
      await tester.tap(find.byTooltip('Remove attachment'));
      await tester.pumpAndSettle();
      expect(find.text('draft.png'), findsNothing);
      final job = Job(
        id: secret(),
        token: secret(),
        peer: peer,
        entries: const [
          Entry('tax documents.pdf', 100),
          Entry('invoice.pdf', 230),
        ],
        encrypted: true,
        chat: true,
        incoming: true,
        state: JobState.waiting,
        created: DateTime.now(),
      );
      final request = ReceiveOffer(job);
      app.receiver.onOffer(request);
      await tester.pumpAndSettle();
      expect(app.pendingOffers, isEmpty);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('Accept'), findsOneWidget);
      await tester.tap(find.text('Review 2 items'));
      await tester.pumpAndSettle();
      expect(find.text('invoice.pdf'), findsOneWidget);
      await tester.tap(find.text('Decline'));
      await tester.pump();
      expect(request.explicitlyDeclined, isTrue);
      await tester.enterText(find.byType(TextField), 'Hi');
      await tester.pump();
      expect(find.byTooltip('Send message'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      app.dispose();
    });
  }
}
