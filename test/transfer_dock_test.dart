import 'package:bytween/core/models.dart';
import 'package:bytween/main.dart' show tvShortcuts;
import 'package:bytween/ui/theme.dart';
import 'package:bytween/ui/transfer_dock.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  late int opened;
  Future<void> show(WidgetTester tester) async {
    opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: bytweenTheme(),
        shortcuts: tvShortcuts,
        home: Scaffold(
          body: TransferDock(
            jobs: [
              Job(
                id: 'dock',
                token: 't',
                peer: Peer('Studio', '127.0.0.1', 1234, 'a' * 64),
                entries: [Entry('Trip.mp4', 12345)],
                encrypted: true,
                incoming: false,
                state: JobState.sending,
                created: DateTime.utc(2026),
                offsets: [100],
              ),
            ],
            onOpen: () => opened++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'first click opens transfers even after hover has expanded the dock',
    (tester) async {
      await show(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      final position = tester.getCenter(find.byType(CircularProgressIndicator));
      await mouse.moveTo(position);
      await tester.pumpAndSettle();
      expect(opened, 0);
      await mouse.down(position);
      await mouse.up();
      await tester.pumpAndSettle();
      expect(opened, 1);
      await mouse.moveTo(Offset.zero);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();
      expect(opened, 1);
    },
  );
  testWidgets('keyboard and remote activate exactly once per press', (
    tester,
  ) async {
    await show(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    for (final key in [LogicalKeyboardKey.select, LogicalKeyboardKey.enter]) {
      // Linux has no key code for a TV remote's Select button.
      final platform = key == LogicalKeyboardKey.select ? 'android' : null;
      await tester.sendKeyDownEvent(key, platform: platform);
      await tester.sendKeyRepeatEvent(key, platform: platform);
      await tester.sendKeyUpEvent(key, platform: platform);
      await tester.pumpAndSettle();
    }
    expect(opened, 2);
  });
  testWidgets('every touch opens directly without toggling the panel', (
    tester,
  ) async {
    await show(tester);
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.byType(CircularProgressIndicator));
      await tester.pumpAndSettle();
    }
    expect(opened, 2);
  });
}
