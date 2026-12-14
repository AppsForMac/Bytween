import 'dart:async';
import 'dart:io';

import 'package:fileflow/app_state.dart';
import 'package:fileflow/core/identity.dart';
import 'package:fileflow/core/journal.dart';
import 'package:fileflow/core/models.dart';
import 'package:fileflow/core/peer_diagnostics.dart';
import 'package:fileflow/core/receiver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _LoopbackBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  _LoopbackBinding();
  const host = '127.0.0.1';
  final senderIdentity = Identity.generate();
  final receiverIdentity = Identity.generate();
  late Directory root;
  late Journal sending;
  late Journal receiving;
  late Receiver receiver;
  late Peer peer;
  late int approvals;

  setUp(() async {
    approvals = 0;
    root = await Directory.systemTemp.createTemp('fileflow-diagnostics-');
    sending = Journal(
      Directory(p.join(root.path, 'send')),
      Directory(p.join(root.path, 'send-received')),
    );
    receiving = Journal(
      Directory(p.join(root.path, 'receive')),
      Directory(p.join(root.path, 'received')),
    );
    await sending.initialize();
    await receiving.initialize();
    receiver = Receiver(
      identity: receiverIdentity,
      journal: receiving,
      jobs: [],
      deviceName: () => 'Receiver',
      allowPlain: () => false,
      diagnosticPeerAllowed: (pin) => pin == senderIdentity.pin,
      onUpdate: () {},
      onOffer: (offer) {
        if (offer != null) {
          approvals++;
          offer.decide(true);
        }
      },
    );
    await receiver.start(port: 0, host: host);
    peer = Peer('Receiver', host, receiver.port!, receiverIdentity.pin);
  });

  tearDown(() async {
    await receiver.stop();
    await root.delete(recursive: true);
  });

  test(
    'diagnostics verify the return identity and measure both directions',
    () async {
      final app = AppState(sending, senderIdentity, [], 'Sender', false);
      addTearDown(app.dispose);
      addTearDown(app.receiver.stop);
      app.verified.add(peer.pin);
      await app.receiver.start(port: 0, host: host);
      final response = await app.checkPeerConnection(peer);
      expect(response.inbound, isTrue, reason: response.inboundMessage);
      final speed = await app.testPeerSpeed(peer);
      expect(speed.uploadBytesPerSecond, greaterThan(0));
      expect(speed.downloadBytesPerSecond, greaterThan(0));
      final stranger = PeerDiagnostics(Identity.generate());
      final rejected = await stranger.check(peer, app.receiver.port);
      expect(rejected.inbound, isNull);
      expect(rejected.inboundMessage, contains('Verify this device'));
      await expectLater(
        stranger.speed(peer),
        throwsA(
          isA<TransferException>().having(
            (error) => error.status,
            'status',
            403,
          ),
        ),
      );
      final wrongPin = await PeerDiagnostics(senderIdentity)
          .check(peer, receiver.port);
      expect(wrongPin.inbound, isFalse);
      expect(approvals, 0);
    },
  );

  test(
    'the existing accepted transfer reconnects without a new offer',
    () async {
      final app = AppState(sending, senderIdentity, [], 'Sender', false);
      addTearDown(app.dispose);
      final file = File(p.join(root.path, 'test.txt'));
      await file.writeAsString('resume this file');
      final job = await app.createJob(peer, [file.path], true);
      final completed = Completer<void>();
      Future<void>? stopped;
      app.addListener(() {
        if (job.state == JobState.sending && stopped == null) {
          stopped = receiver.stop();
        }
        if (job.state == JobState.complete && !completed.isCompleted) {
          completed.complete();
        }
      });

      await app.run(job);
      await stopped;
      expect(job.state, JobState.interrupted, reason: job.error);
      expect(app.isReconnecting(job), isTrue);
      expect((await sending.read()).single.autoResume, isTrue);
      await receiver.start(port: peer.port, host: host);
      await completed.future.timeout(const Duration(seconds: 12));
      final incoming = receiver.jobs[job.id]!;
      expect(
        await File(p.join(receiving.destination(incoming).path, 'test.txt'))
            .readAsString(),
        'resume this file',
      );
      expect(approvals, 1);
    },
  );

  test('automatic reconnect neither recreates an offer nor overrides a local pause', () async {
    final app = AppState(sending, senderIdentity, [], 'Sender', false);
    addTearDown(app.dispose);
    final file = File(p.join(root.path, 'test.txt'));
    await file.writeAsString('never send this as a new offer');
    final missing = await app.createJob(peer, [file.path], true);
    missing.state = JobState.interrupted;
    missing.autoResume = true;
    await app.run(missing, reconnect: true);
    expect(missing.state, JobState.interrupted);
    expect(missing.autoResume, isFalse);
    expect(approvals, 0);

    final paused = await app.createJob(peer, [file.path], true);
    paused.state = JobState.interrupted;
    paused.autoResume = true;
    await app.pauseSend(paused);
    await app.run(paused, reconnect: true);
    expect(paused.state, JobState.paused);
    expect(paused.autoResume, isFalse);
    expect(approvals, 0);
  });
}
