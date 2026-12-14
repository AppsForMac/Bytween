import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bytween/core/identity.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/core/pickup.dart';
import 'package:bytween/core/receiver.dart';
import 'package:bytween/core/sender.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _LoopbackBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  _LoopbackBinding();
  const local = '127.0.0.1';
  late Identity computer;
  late Identity phone;

  setUpAll(() {
    computer = Identity.generate();
    phone = Identity.generate();
  });

  test('receive QR preserves its signed-offer proof and original expiry', () {
    final qr = PickupQr.create('Laptop', computer);
    final scanned = PickupQr.parse(qr.value);
    expect(scanned.pin, computer.pin);
    expect(scanned.token, qr.token);
    expect(
      scanned.expires.millisecondsSinceEpoch,
      qr.expires.millisecondsSinceEpoch,
    );
    expect(scanned.discoveryKey, qr.discoveryKey);
    expect(scanned.discoveryKey, isNot(contains(scanned.token)));
    expect(
      () => PickupQr.parse(qr.value, now: qr.expires),
      throwsFormatException,
    );
    expect(
      () => PickupQr.parse('${PickupQr.prefix}YWJj'),
      throwsFormatException,
    );
  });

  test(
    'phone keeps looking after an impostor claims the scanned computer pin',
    () async {
      final ticket = PickupQr.create('Laptop', computer);
      final invitation = await PickupInvitation.open(local, phone, qr: ticket);
      addTearDown(invitation.close);
      final imposter = await Socket.connect(local, invitation.code.port);
      try {
        imposter.writeln(jsonEncode({'name': 'Laptop', 'pin': computer.pin}));
        await imposter.flush();
        await expectLater(
          SecureSocket.secureServer(imposter, phone.context),
          throwsA(isA<IOException>()),
        );
      } finally {
        imposter.destroy();
      }
      final dial = dialPickup(invitation.code, computer, 'Laptop');
      final verified = await invitation.request.timeout(
        const Duration(seconds: 8),
      );
      final outgoing = await invitation.accept(verified);
      final incoming = await dial;
      outgoing.destroy();
      incoming.destroy();
      expect(verified.pin, computer.pin);
    },
  );

  test('computer rejects a missing QR proof, then receives and resumes on fresh QR codes', () async {
    final temp = await Directory.systemTemp.createTemp('bytween-pickup-test-');
    addTearDown(() => temp.delete(recursive: true));
    final source = Journal(
      Directory(p.join(temp.path, 'source')),
      Directory(p.join(temp.path, 'sent')),
    );
    final destination = Journal(
      Directory(p.join(temp.path, 'destination')),
      Directory(p.join(temp.path, 'received')),
    );
    await source.initialize();
    await destination.initialize();
    final file = File(p.join(temp.path, 'example.bin'));
    final writer = await file.open(mode: FileMode.write);
    await writer.truncate(chunkSize + 512);
    await writer.setPosition(chunkSize - 1);
    await writer.writeByte(39);
    await writer.close();
    var offers = 0;
    final receiver = Receiver(
      identity: computer,
      journal: destination,
      jobs: const [],
      deviceName: () => 'Laptop',
      allowPlain: () => false,
      onUpdate: () {},
      onOffer: (offer) {
        if (offer == null) return;
        offers++;
        offer.decide(true);
      },
    );
    addTearDown(receiver.stop);
    late Sender sender;
    Job? job;
    var paused = false;
    sender = Sender(source, () => 'Phone', phone, () {
      final outgoing = job;
      if (!paused &&
          outgoing != null &&
          outgoing.state == JobState.sending &&
          outgoing.done >= chunkSize) {
        paused = true;
        sender.pause(outgoing);
      }
    });

    Future<void> send({required bool proveQr}) async {
      final ticket = PickupQr.create('Laptop', computer);
      final scanned = PickupQr.parse(ticket.value);
      final invitation = await PickupInvitation.open(local, phone, qr: scanned);
      try {
        final code = PickupCode.parse(invitation.code.value);
        final receiving = dialPickup(code, computer, 'Laptop').then((
          socket,
        ) async {
          try {
            await receiver.receiveConnected(
              socket,
              senderPinPrefix: code.pinPrefix,
              invite: ticket.proof,
            );
          } finally {
            socket.destroy();
          }
        });
        receiving.ignore();
        final peer = await invitation.request.timeout(
          const Duration(seconds: 8),
        );
        final connected = await invitation.accept(peer);
        try {
          job ??= await sender.create(
            peer,
            await buildManifest([file.path]),
            encrypted: true,
            receiverConnects: true,
          );
          await sender.run(
            job!,
            connectedSocket: connected,
            connectedInvite: proveQr ? scanned.token : null,
          );
        } finally {
          connected.destroy();
        }
        await receiving.timeout(const Duration(seconds: 8));
      } finally {
        await invitation.close();
      }
    }

    await send(proveQr: false);
    expect(job!.state, JobState.interrupted);
    expect(job!.error, 'Pairing QR expired or did not match.');
    expect(offers, 0);
    expect(receiver.port, isNull);

    await send(proveQr: true);
    expect(job!.state, JobState.paused, reason: job!.error);
    // Progress notifications are throttled. The short final range can
    // already be committed when the pause arrives, before finalization.
    expect(
      (await destination.read()).single.done,
      anyOf(chunkSize, chunkSize + 512),
    );
    await send(proveQr: true);
    expect(job!.state, JobState.complete, reason: job!.error);
    expect(offers, 1);
    final received = File(
      p.join(
        destination.destination(receiver.jobs[job!.id]!).path,
        'example.bin',
      ),
    );
    expect(
      digest(await received.readAsBytes()),
      digest(await file.readAsBytes()),
    );
  });
}
