import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('release stays limited to direct file and directory transfers', () {
    final deps = File('pubspec.lock').readAsStringSync();
    for (final name in ['fvp', 'pdfrx', 'video_player', 'open_filex']) {
      expect(deps, isNot(contains('  $name:')));
    }
    final paths = Directory('lib')
        .listSync(recursive: true)
        .map((e) => e.path.replaceAll('\\', '/'));
    for (final path in paths) {
      expect(
        path,
        isNot(
          matches(
            r'/(viewers|folders)/|/(stream_|shared_folders|discoverable_folders|folder_routes|guest_link|folder_client)',
          ),
        ),
      );
    }
    final receiver = File('lib/core/receiver.dart').readAsStringSync();
    expect(receiver, isNot(contains('/v2/')));
    expect(receiver, isNot(contains('FolderRoutes')));
    expect(Directory('assets/web').existsSync(), isFalse);
  });
}
