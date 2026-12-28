import 'package:bytween/core/range_writes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('last write releases earlier ranges for independent sync', () async {
    final group = RangeWrites();
    final a = group.begin(), b = group.begin(), c = group.begin();
    final first = a.beforeFlush();
    final second = b.beforeFlush();
    expect(await c.beforeFlush(), (others: 0, drained: true));
    expect(await second, (others: 1, drained: true));
    expect(await first, (others: 2, drained: true));
    await expectLater(a.beforeFlush(), throwsStateError);
  });

  test('failed worker releases peers without affecting a new file', () async {
    final group = RangeWrites();
    final a = group.begin(), b = group.begin();
    final pending = a.beforeFlush();
    expect(await RangeWrites().begin().beforeFlush(), (
      others: 0,
      drained: true,
    ));
    b.leave();
    b.leave();
    expect(await pending, (others: 1, drained: true));
    expect(await group.begin().beforeFlush(), (others: 0, drained: true));
  });

  test('stalled writer cannot block the next sync group', () async {
    final group = RangeWrites();
    final a = group.begin(), b = group.begin();
    expect(await a.beforeFlush(), (others: 1, drained: false));
    final pending = group.begin().beforeFlush();
    a.leave();
    b.leave();
    expect(await pending, (others: 1, drained: true));
  });
}
