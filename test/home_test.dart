import 'dart:io';

import 'package:bytween/app_state.dart';
import 'package:bytween/core/identity.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/ui/home.dart';
import 'package:bytween/ui/theme.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

class PreviewState extends AppState {
  PreviewState()
    : super(
        Journal(Directory('/unused'), Directory('/unused/received')),
        Identity.generate(),
        [],
        'Studio TV',
        false,
      );
  @override
  void startAutoReceive() {}
  @override
  Future<void> discover({bool refresh = false}) async {}
}

void main() {
  for (final tv in [false, true]) {
    testWidgets('Transfer-only layout on ${tv ? 'TV' : 'desktop and phone'}', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 720);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final state = PreviewState();
      await tester.pumpWidget(
        MaterialApp(
          theme: bytweenTheme(),
          home: Home(state: state, tv: tv),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Add folder'), findsOneWidget);
      expect(find.text('Folders'), findsNothing);
      expect(find.text('Paste text'), tv ? findsNothing : findsOneWidget);
      if (tv) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      } else {
        tester.view.physicalSize = const Size(360, 780);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Transfers'));
      }
      await tester.pumpAndSettle();
      expect(find.text('Add folder'), findsNothing);
      await tester.tap(find.text('Settings').first);
      await tester.pumpAndSettle();
      expect(find.text('Color theme'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      state.dispose();
    });
  }
}
