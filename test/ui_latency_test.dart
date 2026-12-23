// Local UI latency probe. No network, production storage or file transfers.
import 'dart:io';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';

import 'package:bytween/app_state.dart';
import 'package:bytween/main.dart' show tvShortcuts;
import 'package:flutter/services.dart';
import 'package:bytween/core/identity.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/ui/home.dart';
import 'package:bytween/ui/send_controls.dart';
import 'package:bytween/ui/theme.dart';
import 'package:material_ui/material_ui.dart';

// ENT_IMPORT
class Sample extends AppState {
  Sample()
    : super(
        Journal(Directory('/unused'), Directory('/unused/received')),
        Identity.generate(),
        List.generate(
          180,
          (i) => Job(
            id: 'sample$i',
            token: 't',
            peer: Peer('Studio', '127.0.0.1', 1234, 'a' * 64),
            entries: [Entry('Trip $i.mp4', 12345)],
            encrypted: true,
            incoming: false,
            state: JobState.complete,
            created: DateTime.utc(2026, 1, 1, 0, i),
            offsets: [12345],
          ),
        ),
        'Preview',
        false,
      );
  @override
  void startAutoReceive() {}
  @override
  Future<void> discover({bool refresh = false}) async {}
}

void main() {
  testWidgets('TV holds activate once and directional keys still repeat', (
    tester,
  ) async {
    var activations = 0;
    await tester.pumpWidget(
      MaterialApp(
        shortcuts: tvShortcuts,
        home: Scaffold(
          body: FilledButton(
            autofocus: true,
            onPressed: () => activations++,
            child: const Text('OK'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final key in [
      LogicalKeyboardKey.select,
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.gameButtonA,
    ]) {
      await tester.sendKeyDownEvent(key, platform: 'android');
      await tester.sendKeyRepeatEvent(key, platform: 'android');
      await tester.sendKeyRepeatEvent(key, platform: 'android');
      await tester.sendKeyUpEvent(key, platform: 'android');
      await tester.pumpAndSettle();
    }
    expect(activations, 3);
  });
  testWidgets('TV inbox stays lazy and search requires pressing OK', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final app = Sample();
    for (final j in app.jobs) {
      app.receiver.jobs['r${j.id}'] = Job(
        id: 'r${j.id}',
        token: 't',
        peer: j.peer,
        entries: j.entries,
        encrypted: true,
        incoming: true,
        state: JobState.complete,
        created: j.created,
      );
    }
    await tester.pumpWidget(
      MaterialApp(
        shortcuts: tvShortcuts,
        theme: bytweenTheme(),
        home: Home(state: app, tv: true),
      ),
    );
    await tester.pumpAndSettle();
    for (final key in [
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.select,
      LogicalKeyboardKey.arrowRight,
    ]) {
      await tester.sendKeyEvent(key, platform: 'android');
      await tester.pumpAndSettle();
    }
    // A non-interactive full-screen Focus must not capture directional input.
    final focused = FocusManager.instance.primaryFocus!;
    expect(focused.rect.left, greaterThan(200));
    expect(focused.rect.height, lessThan(80));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(
      FocusManager.instance.primaryFocus!.rect.center.dy,
      greaterThan(focused.rect.center.dy),
    );
    await tester.tap(find.text('Send').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('From inbox'));
    await tester.pumpAndSettle();
    expect(find.text('Trip 179.mp4'), findsOneWidget);
    expect(find.textContaining('Trip ').evaluate().length, lessThan(24));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Transfers').first);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('Search files or devices'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Trip 1.mp4');
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();
    expect(find.text('Trip 1.mp4'), findsWidgets);
    expect(find.text('Trip 179.mp4'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    app.dispose();
  });

  test('large drafts deduplicate across picker, drop and inbox in order', () {
    final draft = ['first', 'a0'];
    final more = List.generate(9999, (i) => 'a$i');
    appendDraftPaths(draft, [...more, ...more]);
    expect(draft, ['first', ...more]);
    final files = Job(
      id: 'f',
      token: 't',
      peer: Peer('Studio', '127.0.0.1', 1234, 'a' * 64),
      entries: [
        Entry('Preview', 0, directory: true),
        for (final name in more) Entry('Preview/$name', 1),
      ],
      incoming: false,
      encrypted: true,
      state: JobState.complete,
      created: DateTime.utc(2026),
    );
    expect(files.title, 'Preview');
    expect(files.singleRoot, 'Preview');
    expect(files.fileCount, 9999);
    final many = Job(
      id: 'm',
      token: 't',
      peer: files.peer,
      entries: [Entry('A', 2), Entry('B', 2)],
      incoming: false,
      encrypted: true,
      state: JobState.complete,
      created: DateTime.utc(2026),
    );
    expect(many.title, '2 items');
    expect(many.singleRoot, isNull);
  });

  test(
    'dock keeps newest active and interrupted jobs, drops completed jobs',
    () {
      final app = Sample();
      addTearDown(app.dispose);
      expect(app.dockJobs, isEmpty);
      app.jobs[3].state = JobState.sending;
      app.jobs[99].state = JobState.interrupted;
      app.jobs[21].state = JobState.paused;
      expect(app.dockJobs.map((j) => j.id), [
        'sample99',
        'sample21',
        'sample3',
      ]);
      app.jobs[3].state = JobState.complete;
      expect(app.dockJobs.map((j) => j.id), ['sample99', 'sample21']);
      expect(app.allJobs.length, 180);
    },
  );

  for (final direction in TextDirection.values) {
    testWidgets(
      'Choice strip reverses on fast input and keeps text steady $direction',
      (tester) async {
        int selected = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: bytweenTheme(),
            home: Scaffold(
              body: Directionality(
                textDirection: direction,
                child: StatefulBuilder(
                  builder: (context, update) => ChoiceStrip<int>(
                    value: selected,
                    options: const [(0, 'Files'), (1, 'Text')],
                    onChanged: (i) => update(() => selected = i),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final files = find.text('Files'), text = find.text('Text');
        final oldFiles = tester.getRect(files), oldText = tester.getRect(text);
        final slider = find
            .descendant(
              of: find.byType(AnimatedSlide),
              matching: find.byType(DecoratedBox),
            )
            .first;
        final first = tester.getCenter(slider).dx;
        expect(first, closeTo(oldFiles.center.dx, 1));
        await tester.tap(text);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        final mid = tester.getCenter(slider).dx;
        expect(
          (mid - first) / (oldText.center.dx - first),
          inExclusiveRange(0, 1),
        );
        expect(tester.getRect(files), oldFiles);
        expect(tester.getRect(text), oldText);
        await tester.tap(files);
        await tester.pumpAndSettle();
        expect(tester.getCenter(slider).dx, first);
        await tester.tap(text);
        await tester.pumpAndSettle();
        expect(tester.getCenter(slider).dx, closeTo(oldText.center.dx, 1));
      },
    );
  }

  testWidgets('button feedback preserves size and releases without moving', (
    tester,
  ) async {
    final button = find.byType(FilledButton);
    var clicks = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: bytweenTheme(),
        home: Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () => clicks++,
              child: const Text('Accept'),
            ),
          ),
        ),
      ),
    );
    final before = tester.getRect(button);
    final press = await tester.startGesture(before.center);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.getRect(button), before);
    await press.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(button), before);
    expect(clicks, 1);
  });

  for (final platform in [
    TargetPlatform.windows,
    TargetPlatform.linux,
    TargetPlatform.macOS,
    TargetPlatform.android,
  ]) {
    testWidgets('History stays lazy and scrollable on $platform', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        final app = Sample();
        await tester.pumpWidget(
          MaterialApp(
            theme: bytweenTheme(),
            home: Home(state: app),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Transfers').first);
        await tester.pumpAndSettle();
        final rows = find.byWidgetPredicate(
          (w) =>
              w is KeyedSubtree &&
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith('sample'),
        );
        expect(rows.evaluate().length, inInclusiveRange(1, 25));
        final position = Scrollable.of(tester.element(rows.first)).position;
        expect(position.maxScrollExtent, greaterThan(1000));
        for (var i = 0; i < 4; i++) {
          position.jumpTo(position.maxScrollExtent);
          await tester.pumpAndSettle();
        }
        expect(find.byKey(const ValueKey('sample0')), findsOneWidget);
        expect(rows.evaluate().length, lessThan(25));
        await tester.pumpWidget(const SizedBox.shrink());
        app.dispose();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
}
