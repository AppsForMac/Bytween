import 'package:fileflow/core/models.dart';
import 'package:fileflow/ui/transfers.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final action in [
    'Go back',
    'Cancel transfer',
    'Keep completed',
    'Delete completed files',
    'Decide later',
  ]) {
    testWidgets('cancel dialog: $action', (tester) async {
      final incoming = action != 'Go back' && action != 'Cancel transfer';
      final pending = action == 'Decide later';
      final job = Job(
        id: 'test',
        token: 'test',
        peer: const Peer('Laptop', 'localhost', 1, 'pin'),
        encrypted: true,
        incoming: incoming,
        state: pending
            ? JobState.cancelled
            : incoming
            ? JobState.receiving
            : JobState.sending,
        created: DateTime.now(),
        entries: const [Entry('done', 10), Entry('partial', 20)],
        offsets: [10, 1],
        fileChoicePending: pending,
      );
      bool? answer;
      var closed = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  answer = await confirmTransferCancellation(context, job);
                  closed = true;
                },
                child: const Text('Start'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();
      expect(find.textContaining('cannot be resumed'), findsOneWidget);
      expect(
        find.textContaining('Are you sure'),
        pending ? findsNothing : findsOneWidget,
      );
      expect(
        find.text('Delete completed files'),
        incoming ? findsOneWidget : findsNothing,
      );
      expect(closed, isFalse);
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      expect(closed, isTrue);
      expect(answer, switch (action) {
        'Go back' || 'Decide later' => null,
        'Delete completed files' => false,
        _ => true,
      });
    });
  }
}
