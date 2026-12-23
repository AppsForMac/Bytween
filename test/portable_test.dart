import 'dart:io';

import 'package:bytween/portable.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test(
    'portable identity travels with the folder and rejects wrong passwords',
    () async {
      final scratch = await Directory.systemTemp.createTemp('portable-test');
      addTearDown(() => scratch.delete(recursive: true));
      var folder = Directory(p.join(scratch.path, 'first'));
      const pass = 'test only passphrase';
      final created = await unlock(pass, true, folder.path);
      folder = await folder.rename(p.join(scratch.path, 'moved'));
      await expectLater(
        unlock('incorrect password', false, folder.path),
        throwsA(isA<Exception>()),
      );
      final restored = await unlock(pass, false, folder.path);
      expect(restored.pin, created.pin);
      expect(restored.privateKey, created.privateKey);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
