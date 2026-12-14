// Disposable Android TV emulator only. Never use this entrypoint for releases.
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:bytween/main.dart' as ui;
import 'package:bytween/app_state.dart' show platformFiles;
import 'package:bytween/core/identity.dart';
import 'package:bytween/core/receiver.dart';
import 'package:bytween/core/range_worker.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/tv/tv_platform.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!const bool.fromEnvironment('TV_LAB') || !await TvPlatform.isTv()) {
    throw StateError('TV emulator only');
  }
  final root = await getApplicationSupportDirectory();
  final mode = File('${root.path}/lab');
  if (!mode.existsSync()) {
    await ui.main();
    return;
  }
  if (!hasRangeWorkers) throw StateError('Native library not loaded');
  final dir = Directory('${root.path}/bench');
  final journal = Journal(
    Directory('${dir.path}/state'),
    Directory('${dir.path}/out'),
  );
  await journal.initialize();
  final id = Identity.generate();
  final server = Receiver(
    identity: id,
    journal: journal,
    jobs: await journal.read(),
    deviceName: () => 'Test TV',
    allowPlain: () => true,
    onUpdate: () {},
    onOffer: (offer) => offer?.decide(true),
  );
  await server.start(host: '127.0.0.1');
  File('${dir.path}/port').writeAsStringSync('${server.plainPort}');
  runApp(const SizedBox());
  // The host requests an export of a known test fixture after a transfer.
  final command = File('${dir.path}/export');
  while (true) {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    if (!command.existsSync()) continue;
    command.deleteSync();
    final job = server.jobs.values.lastWhere(
      (x) => x.state == JobState.complete,
    );
    final out = await platformFiles.invokeMethod<String>(
      'exportTv',
      journal.destination(job).path,
    );
    File('${dir.path}/exported').writeAsStringSync(out!);
  }
}
