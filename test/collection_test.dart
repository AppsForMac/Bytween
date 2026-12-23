import 'dart:math';

import 'package:bytween/ui/collection.dart';
import 'package:bytween/ui/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

double contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (max(x, y) + .05) / (min(x, y) + .05);
}

void main() {
  test(
    'ten persistent themes have readable text and actions in both modes',
    () {
      expect(Collection.values.length, 10);
      expect(Collection.read('unknown'), Collection.ember);
      expect(Collection.read(null), Collection.ember);
      expect(Collection.read('glacier'), Collection.glacier);
      expect(bytweenTheme().extension<AppPalette>()!.choice, Collection.ember);
      for (final choice in Collection.values) {
        expect(Collection.read(choice.name), choice);
        for (final mode in Brightness.values) {
          final theme = bytweenTheme(collection: choice, brightness: mode);
          final c = theme.extension<AppPalette>()!;
          for (final fg in [c.text, c.muted, c.accent]) {
            expect(
              contrast(fg, c.panel),
              greaterThanOrEqualTo(4.5),
              reason: '${choice.title} $mode $fg',
            );
          }
          expect(
            contrast(theme.colorScheme.onPrimary, theme.colorScheme.primary),
            greaterThanOrEqualTo(4.5),
          );
        }
      }
    },
  );
  testWidgets('theme picker works on a narrow phone', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var chosen = Collection.glacier;
    await tester.pumpWidget(
      MaterialApp(
        theme: bytweenTheme(),
        home: Scaffold(
          body: CollectionPicker(value: chosen, onChanged: (v) => chosen = v),
        ),
      ),
    );
    await tester.tap(find.text('Color theme'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Pistachio'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pistachio'));
    await tester.pumpAndSettle();
    expect(chosen, Collection.pistachio);
  });
}
