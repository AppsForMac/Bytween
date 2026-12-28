import 'package:bytween/core/range_worker.dart'
    show initialRangeBytes, isDrivePath;
import 'package:bytween/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('new range layout stays inside one checkpoint window', () {
    int initial(int size, {bool windows = false, bool linux = false}) =>
        initialRangeBytes(size: size, windows: windows, linuxX64: linux);
    expect(initial(1 << 30), 0);
    expect(initial(dualRangeMinimum - 1, windows: true), 0);
    expect(initial(dualRangeMinimum, windows: true), dualRangeMinimum);
    expect(initial(parallelFileMinimum - 1, linux: true), 0);
    expect(initial(parallelFileMinimum, linux: true), parallelFileMinimum);
    for (final windows in [true, false]) {
      expect(
        initial(1 << 40, windows: windows, linux: !windows),
        parallelChunkWindow * parallelChunkSize,
      );
    }
  });
  test('drive paths exclude shares and device paths', () {
    for (final path in [r'C:\dir\file', 'd:/data']) {
      expect(isDrivePath(path), isTrue);
    }
    for (final path in [
      r'\\server\share',
      r'\\?\C:\data',
      r'C:file',
      '/mnt/data',
    ]) {
      expect(isDrivePath(path), isFalse);
    }
  });
}
