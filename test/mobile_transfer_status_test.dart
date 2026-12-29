import 'dart:io';

import 'package:bytween/app_state.dart';
import 'package:bytween/core/identity.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/ui/mobile_transfer_status.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('mobile progress retains completed overlapping transfers', (
    tester,
  ) async {
    final updates = <Map<Object?, Object?>>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(platformFiles, (call) async {
      updates.add(call.arguments as Map<Object?, Object?>);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(platformFiles, null));

    final identity = Identity.generate();
    Job incoming(String id, int received, {bool chat = false}) => Job(
      chat: chat,
      id: id,
      token: id,
      peer: Peer('Test device', '127.0.0.1', defaultPort, identity.pin),
      entries: [Entry('$id.bin', 100)],
      offsets: [received],
      encrypted: true,
      incoming: true,
      state: JobState.receiving,
      created: DateTime.now(),
    );

    final first = incoming('first', 80);
    final second = incoming('second', 20);
    final directory = Directory.systemTemp;
    final app = AppState(
      Journal(directory, directory),
      identity,
      [first, second],
      'Local test device',
      false,
    );
    addTearDown(app.dispose);
    final status = MobileTransferStatus(app)..update();
    expect(updates.last['percent'], 50);

    first
      ..offsets[0] = 100
      ..state = JobState.complete;
    second.offsets[0] = 30;
    await tester.pump(const Duration(seconds: 2));
    expect(updates.last['percent'], 65);

    second
      ..offsets[0] = 100
      ..state = JobState.complete;
    await tester.pump(const Duration(seconds: 2));
    expect(updates.last['state'], 'complete');
    expect(updates.last['percent'], 100);
    expect(updates.last['count'], 2);
    final chatFile = incoming('chat', 50, chat: true);
    app.receiver.jobs[chatFile.id] = chatFile;
    status.update();
    if (!Platform.isIOS) expect(updates.last['state'], 'receiving');
    chatFile.state = JobState.complete;
    await tester.pump(const Duration(seconds: 2));
    if (!Platform.isIOS) {
      expect(updates.last['state'], 'idle');
      expect(updates.last['count'], 0);
    }
    status.dispose();
  });
}
