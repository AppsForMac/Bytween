import 'dart:io';

import 'package:bytween/core/identity.dart';
import 'package:bytween/portable.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test(
    'portable identity travels with the folder and rejects wrong passwords',
    () async {
      final scratch = await Directory.systemTemp.createTemp('portable-test');
      addTearDown(() => scratch.delete(recursive: true));
      final expected = portableRoot.path;
      var folder = Directory(p.join(scratch.path, 'first'));
      const pass = 'test only passphrase';
      Future<Identity> open(String password, bool create) {
        final file = File(p.join(folder.path, 'device.bin'));
        return IOOverrides.runZoned(
          () => unlock(password, create),
          createDirectory: (path) {
            if (path == scratch.path) return scratch;
            expect(path, anyOf(expected, folder.path));
            return folder;
          },
          createFile: (path) {
            expect(path, file.path);
            return file;
          },
        );
      }

      final created = await open(pass, true);
      folder = await folder.rename(p.join(scratch.path, 'moved'));
      await expectLater(
        open('incorrect password', false),
        throwsA(isA<Exception>()),
      );
      final restored = await open(pass, false);
      expect(restored.pin, created.pin);
      expect(restored.privateKey, created.privateKey);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
