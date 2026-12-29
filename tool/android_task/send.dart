// Test sender for a disposable Android guest behind an ADB port forward.
import 'dart:io';

import 'package:bytween/core/identity.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/core/sender.dart';

Future<void> main(List<String> args) async {
  if (Platform.environment['GITHUB_ACTIONS'] != 'true') {
    throw StateError('Requires the isolated CI guest');
  }
  final peer = await probePeer('127.0.0.1', defaultPort);
  if (args.isEmpty) return;
  final root = await Directory.systemTemp.createTemp('task-test');
  try {
    final journal = Journal(root, Directory('${root.path}/inbox'));
    await journal.initialize();
    final sender = Sender(
      journal,
      () => 'Lab computer',
      Identity.generate(),
      () {},
    );
    final job = await sender.create(
      peer,
      await buildManifest([File(args.single).absolute.path]),
      encrypted: true,
    );
    await sender.run(job);
    if (job.state != JobState.complete || job.done != job.total) {
      throw StateError('Transfer failed: ${job.error}');
    }
  } finally {
    await root.delete(recursive: true);
  }
}
