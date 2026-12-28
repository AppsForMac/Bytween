import 'dart:async';

import 'package:bytween/core/range_writes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a lone range and the last writer flush immediately', () async {
    final file = RangeWrites()..start();
    expect(file.ready(), isNull);
    file
      ..start()
      ..start()
      ..start();
    final first = file.ready();
    expect(first, isNotNull);
    expect(file.ready(), same(first));
    expect(file.ready(), isNull);
    await first;
    expect(file.leave, throwsStateError);
  });

  test('an aborted worker releases only its own file', () async {
    final a = RangeWrites()
      ..start()
      ..start();
    final b = RangeWrites()
      ..start()
      ..start();
    final waiting = a.ready()!;
    var released = false;
    final other = b.ready()!.then((_) => released = true);
    a.leave();
    await waiting;
    expect(released, isFalse);
    b.leave();
    await other;
    expect(released, isTrue);
  });

  testWidgets('a stalled range cannot extend the original deadline', (
    tester,
  ) async {
    final file = RangeWrites()
      ..start()
      ..start();
    var completed = 0;
    unawaited(file.ready()!.then<void>((_) => completed++));
    await tester.pump(const Duration(milliseconds: 40));
    file.start();
    unawaited(file.ready()!.then<void>((_) => completed++));
    await tester.pump(const Duration(milliseconds: 9));
    expect(completed, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(completed, 2);
    file.start();
    final next = file.ready()!;
    file.leave();
    await next;
    file.start();
    expect(file.ready(), isNull);
  });
}
