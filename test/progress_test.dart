import 'package:bytween/core/models.dart';
import 'package:bytween/ui/home.dart';
import 'package:bytween/ui/theme.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'ui_latency_test.dart' show Sample;

void main() {
  for (final platform in [
    TargetPlatform.windows,
    TargetPlatform.linux,
    TargetPlatform.macOS,
    TargetPlatform.android,
  ]) {
    testWidgets('Progress updates just the live row on $platform', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      final app = Sample();
      try {
        final active = app.jobs.last;
        active.state = JobState.sending;
        active.offsets[0] = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: bytweenTheme(),
            home: Home(state: app),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Transfers').first);
        await tester.pumpAndSettle();
        final bar = find.descendant(
          of: find.byKey(ValueKey(active.id)),
          matching: find.byType(LinearProgressIndicator),
        );
        expect(tester.widget<LinearProgressIndicator>(bar).value, 0);
        final other = find.byKey(ValueKey(app.jobs[178].id));
        final original = tester.widget(other);
        var refreshes = 0;
        app.addListener(() => refreshes++);
        for (var i = 1; i <= 100; i++) {
          active.offsets[0] = 100 * i;
          (i.isOdd ? app.sender.onProgress : app.receiver.onProgress)!();
          if (i % 10 == 0) {
            await tester.pump(const Duration(milliseconds: 100));
            expect(
              tester.widget<LinearProgressIndicator>(bar).value,
              100 * i / 12345,
            );
          }
        }
        expect(refreshes, 0);
        expect(tester.widget(other), same(original));
        active.state = JobState.complete;
        active.offsets[0] = 12345;
        app.sender.onUpdate();
        await tester.pumpAndSettle();
        expect(refreshes, greaterThan(0));
        expect(bar, findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        app.dispose();
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
}
