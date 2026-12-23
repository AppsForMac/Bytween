import 'package:bytween/ui/collection.dart';
import 'package:bytween/ui/glass.dart';
import 'package:bytween/ui/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'desktop backgrounds reuse pixels until a resize or theme change',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.reset);
      var taps = 0;
      Future<void> show(
        TargetPlatform platform, {
        Collection choice = Collection.glacier,
        Brightness mode = Brightness.dark,
        bool contrast = false,
      }) async {
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(highContrast: contrast),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Theme(
                data: bytweenTheme(
                  collection: choice,
                  brightness: mode,
                ).copyWith(platform: platform),
                child: GlassBackdrop(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => taps++,
                    child: const Center(child: Text('Active')),
                  ),
                ),
              ),
            ),
          ),
        );
      }

      const desktop = TargetPlatform.windows;
      RawImage sky() => tester.widget<RawImage>(find.byType(RawImage));
      await show(desktop);
      final initial = sky().image!;
      await tester.tap(find.text('Active'));
      expect(taps, 1);
      await show(desktop);
      expect(sky().image, same(initial));
      tester.view.physicalSize = const Size(3840, 2160);
      await tester.pump();
      expect(sky().image, isNot(same(initial)));
      expect(initial.debugDisposed, isTrue);
      for (final mode in Brightness.values) {
        for (final choice in Collection.values.where(
          (c) => c != Collection.ember,
        )) {
          final old = sky().image!;
          await show(desktop, choice: choice, mode: mode);
          final current = sky().image!;
          expect(current.width, lessThanOrEqualTo(384));
          expect(current.height, lessThanOrEqualTo(384));
          await show(desktop, choice: choice, mode: mode);
          expect(sky().image, same(current));
          if (choice != Collection.glacier) {
            expect(old.debugDisposed, isTrue);
          }
        }
      }
      final beforeEmber = sky().image!;
      await show(desktop, choice: Collection.ember);
      expect(beforeEmber.debugDisposed, isTrue);
      expect(find.byType(RawImage), findsNothing);
      expect(glassPane(tester.element(find.text('Active'))).gradient, isNull);
      await show(desktop);
      final last = sky().image!;
      await show(desktop, contrast: true);
      expect(find.byType(RawImage), findsNothing);
      expect(last.debugDisposed, isTrue);
      for (final platform in [TargetPlatform.macOS, TargetPlatform.linux]) {
        await show(platform);
        expect(find.byType(RawImage), findsOneWidget);
        final pane = glassPane(
          tester.element(find.text('Active')),
          active: true,
        );
        expect(pane.border, isNotNull);
        expect(pane.gradient, isNotNull);
        expect(
          pane.boxShadow,
          platform == TargetPlatform.linux ? isNull : isNotNull,
        );
      }
      for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
        await show(platform);
        expect(find.byType(RawImage), findsNothing);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );
}
