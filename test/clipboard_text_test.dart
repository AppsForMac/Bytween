import 'dart:convert';
import 'dart:io';

import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/core/receiver.dart';
import 'package:bytween/ui/clipboard_text.dart';
import 'package:bytween/ui/theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

void main() {
  const sample = '  Friday ☕\nこんにちは 🚲\n';
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late Directory tmp;
  late Journal journal;
  late Job job;
  late File received;
  late List<MethodCall> calls;
  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('bytween-note-');
    journal = Journal(tmp, Directory(p.join(tmp.path, 'Received')));
    await journal.initialize();
    job = Job(
      id: secret(),
      token: secret(),
      peer: Peer('Computer', '127.0.0.1', 1234, 'a' * 64),
      entries: [Entry('Clipboard-abcdefghij.txt', utf8.encode(sample).length)],
      encrypted: true,
      incoming: true,
      state: JobState.complete,
      created: DateTime.now(),
    );
    final dir = await journal.destination(job).create();
    received = File(p.join(dir.path, job.entries.single.path));
    await received.writeAsString(sample);
    calls = [];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData' ||
          call.method == 'Clipboard.setData') {
        calls.add(call);
      }
      if (call.method == 'Clipboard.getData') return {'text': sample};
      return null;
    });
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    await tmp.delete(recursive: true);
  });
  test('draft preserves whitespace, uses a private filename and enforces UTF-8 limit', () async {
    final a = await stageClipboardText(journal, sample);
    final b = await stageClipboardText(journal, sample);
    expect(p.basename(a), isNot(contains('Friday')));
    expect(p.basename(a), isNot(p.basename(b)));
    expect(await File(a).readAsString(), sample);
    for (final invalid in ['', 'a\u0000b', 'é' * (maxTextBytes ~/ 2 + 1)]) {
      await expectLater(
        stageClipboardText(journal, invalid),
        throwsA(isA<TransferException>()),
      );
    }
    expect(await journal.imports.list().length, 2);
    await journal.read(cleanDrafts: true);
    expect(await journal.imports.list().length, 0);
  });
  test('only completed incoming notes are eligible and preview rejects links and invalid data', () async {
    final entry = job.entries.single;
    job.state = JobState.receiving;
    expect(hasClipboardText(job), isFalse);
    job.state = JobState.complete;
    expect(hasClipboardText(job), isTrue);
    await received.writeAsBytes(List.filled(entry.size, 255));
    await expectLater(
      readClipboardText(journal, job, entry),
      throwsA(isA<TransferException>()),
    );
    await received.writeAsString('changed size');
    await expectLater(
      readClipboardText(journal, job, entry),
      throwsA(isA<TransferException>()),
    );
    if (!Platform.isWindows) {
      final moved = await received.rename(p.join(tmp.path, 'other.txt'));
      await moved.writeAsString(sample);
      await Link(received.path).create(moved.path);
      await expectLater(
        readClipboardText(journal, job, entry),
        throwsA(isA<TransferException>()),
      );
    }
  });
  Future<BuildContext> screen(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: bytweenTheme(),
        home: const Scaffold(body: Text('Test')),
      ),
    );
    return tester.element(find.text('Test'));
  }

  testWidgets(
    'paste requires a tap, and reviewing or cancelling sends nothing',
    (tester) async {
      final context = await screen(tester);
      final draft = composeClipboardText(context);
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      await tester.tap(find.text('Paste from clipboard'));
      await tester.pumpAndSettle();
      expect(calls.single.method, 'Clipboard.getData');
      await tester.tap(find.text('Add to transfer'));
      await tester.pumpAndSettle();
      expect(await draft, sample);
      final shared = composeClipboardText(context, initial: 'Shared URL');
      await tester.pumpAndSettle();
      expect(find.text('Shared URL'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await shared, isNull);
      expect(calls.length, 1);
    },
  );
  testWidgets(
    'Paste text previews once, allows editing and never sends on cancel',
    (tester) async {
      final context = await screen(tester);
      final pending = composeClipboardText(context, paste: true);
      await tester.pumpAndSettle();
      expect(calls.single.method, 'Clipboard.getData');
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        sample,
      );
      await tester.enterText(find.byType(TextField), 'Updated');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await pending, isNull);
      final shared = composeClipboardText(
        context,
        initial: 'Do not replace',
        paste: true,
      );
      await tester.pumpAndSettle();
      expect(find.text('Do not replace'), findsOneWidget);
      await tester.tap(find.text('Add to transfer'));
      await tester.pumpAndSettle();
      expect(await shared, 'Do not replace');
      expect(calls, hasLength(1));
    },
  );

  testWidgets('preview writes only after explicit copy', (tester) async {
    final context = await screen(tester);
    for (final accept in [false, true]) {
      final result = confirmClipboardCopy(context, job.peer.name, sample);
      await tester.pumpAndSettle();
      expect(find.text(sample), findsOneWidget);
      expect(calls, isEmpty);
      await tester.tap(find.text(accept ? 'Copy to clipboard' : 'Cancel'));
      await tester.pumpAndSettle();
      await result;
    }
    expect(calls.single.method, 'Clipboard.setData');
    expect(calls.single.arguments, {'text': sample});
  });
}
