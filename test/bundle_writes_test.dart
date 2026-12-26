import 'dart:async';

import 'package:bytween/core/bundle_writes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'a later close frees capacity without crossing a checkpoint gap',
    () async {
      final writes = BundleWrites(2, 10);
      final oldest = Completer<void>(), later = Completer<void>();
      final flushed = <int>{};
      const order = [7, 2, 9];
      writes.start(6, () => oldest.future.then<void>((_) => flushed.add(7)));
      writes.start(4, () => later.future.then<void>((_) => flushed.add(2)));
      expect(writes.fits(1), isFalse);
      expect(() => writes.start(1, () async {}), throwsStateError);
      later.complete();
      await writes.changed;
      expect(writes.fits(5), isFalse);
      expect(writes.fits(4), isTrue);
      writes.start(4, () async {
        flushed.add(9);
      });
      await writes.changed;
      expect(readyFiles(order, 0, flushed), isEmpty);
      oldest.complete();
      await writes.settle();
      writes.check();
      expect(readyFiles(order, 0, flushed), order);
      expect(readyFiles(order, 1, flushed), [2, 9]);
      expect(writes.fits(10), isTrue);
    },
  );

  test(
    'a failed save wakes the reader, stops new work and drains the rest',
    () async {
      final writes = BundleWrites(2, 10);
      final open = Completer<void>(), failed = Completer<void>();
      writes.start(5, () => open.future);
      writes.start(5, () => failed.future);
      final error = StateError('flush failed');
      failed.completeError(error);
      await writes.changed;
      expect(() => writes.fits(1), throwsA(same(error)));
      var settled = false;
      final drain = writes.settle().then((_) => settled = true);
      await Future<void>.delayed(Duration.zero);
      expect(settled, isFalse);
      open.complete();
      await drain;
      expect(settled, isTrue);
      expect(writes.check, throwsA(same(error)));
    },
  );

  test('synchronous errors and oversized inputs cannot leak a slot', () async {
    final writes = BundleWrites(1, 8);
    expect(() => writes.fits(9), throwsRangeError);
    writes.start(8, () => throw StateError('cannot open'));
    await writes.settle();
    expect(writes.check, throwsStateError);
  });

  test(
    'a ready tail shares one append but a missing file blocks later entries',
    () {
      final order = List.generate(32, (i) => 31 - i);
      final flushed = order.toSet()..remove(order[17]);
      expect(readyFiles(order, 8, flushed), order.sublist(8, 17));
      flushed.add(order[17]);
      expect(readyFiles(order, 8, flushed), order.sublist(8));
      expect(readyFiles(order, 32, flushed), isEmpty);
    },
  );
}
