import 'dart:convert';

import 'package:fileflow/core/lan_beacon.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('LAN hints only use their local source and validated fields', () {
    final pin = 'a' * 64;
    List<int> packet({String name = 'Desk', int port = 47437}) =>
        utf8.encode(jsonEncode(['DD4', pin, name, port, 'macos', 1, true]));
    final hint = LanBeacon.parse(packet(), '192.168.1.10')!;
    expect(hint.peer.host, '192.168.1.10');
    expect(hint.peer.pin, pin);
    expect(hint.receives, isTrue);
    for (final address in ['127.0.0.1', '8.8.8.8', '::1', 'not-an-address']) {
      expect(LanBeacon.parse(packet(), address), isNull);
    }
    for (final bad in [
      packet(name: 'x\nY'),
      packet(port: 65536),
      packet(name: 'x' * 99),
      [255],
      List.filled(513, 32),
    ]) {
      expect(LanBeacon.parse(bad, '10.0.0.1'), isNull);
    }
  });
}
