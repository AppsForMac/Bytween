import 'dart:io';

/// Deletes [directory], retrying while late async writes (for example the
/// activity log that AppState.dispose saves without waiting) finish.
Future<void> deleteSettled(Directory directory) async {
  for (var attempt = 0; ; attempt++) {
    try {
      if (await directory.exists()) await directory.delete(recursive: true);
      return;
    } on FileSystemException {
      if (attempt >= 40) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
}
