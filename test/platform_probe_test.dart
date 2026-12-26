import 'dart:async';

import 'package:bytween/core/receiver.dart';
import 'package:flutter_test/flutter_test.dart';

import '../tool/platform_lab/probe.dart';

void main() {
  final timeout = TimeoutException('probe');
  test(
    'simulator records a stalled probe before one fresh connection',
    () async {
      var calls = 0;
      var retries = 0;
      final result = await simulatorProbe(() async {
        if (++calls == 1) throw timeout;
        return 42;
      }, () => retries++);
      expect([result, calls, retries], [42, 2, 1]);
    },
  );

  test('probe failures are bounded and identity refusals are final', () async {
    for (final error in [
      timeout,
      const TransferException('TimeoutException (timeout)', 403),
      const TransferException('SocketException (refused)', 503),
    ]) {
      var calls = 0;
      var retries = 0;
      await expectLater(
        simulatorProbe(() async {
          calls++;
          throw error;
        }, () => retries++),
        throwsA(same(error)),
      );
      expect(calls, error == timeout ? 2 : 1);
      expect(retries, calls - 1);
    }
  });
}
