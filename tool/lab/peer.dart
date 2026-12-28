// CI-only adapter. Run inside the disposable network in run.sh.
import 'dart:io';

import 'package:bytween/core/identity.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/lan_beacon.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/core/receiver.dart';
import 'package:bytween/core/sender.dart';

const host = '10.71.0.2';

Future<void> main(List<String> args) => runLab(args);

Future<void> runLab(
  List<String> args, {
  Sender Function(Journal, Identity)? makeSender,
}) async {
  if (Platform.environment['BYTWEEN_LAB'] != 'isolated') {
    throw StateError('Use the isolated CI lab');
  }
  if (args.first == 'announce') {
    final beacon = LanBeacon('a' * 64, () {});
    await beacon.refresh();
    beacon.publish('Lab', defaultPort, true);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    beacon.dispose();
    return;
  }
  if (args.first == 'observe') {
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      LanBeacon.port,
    );
    stdout.writeln('Listening');
    await for (final event in socket.timeout(const Duration(seconds: 8))) {
      if (event != RawSocketEvent.read) continue;
      final packet = socket.receive();
      if (packet == null || packet.data.length <= 4) continue;
      final hint = LanBeacon.parse(packet.data, packet.address.address);
      stdout.writeln(
        'Broadcast discovery: packet received, parsed=${hint != null}',
      );
      socket.close();
      return;
    }
    throw StateError('Missing announcement');
  }
  final old = args.contains('--old');
  final port = old ? defaultPort + 1 : defaultPort;
  final receive = args.first == 'receive';
  final role = receive ? (old ? 'old' : 'rx') : 'tx';
  final journal = Journal(Directory('$role-state'), Directory('$role-files'));
  final certificate = File('$role.crt');
  final key = File('$role.key');
  onSetupPhase?.call('initStart');
  final existing = await journal.initializeWith<Identity?>(() {
    final saved = certificate.existsSync()
        ? Identity(certificate.readAsStringSync(), key.readAsStringSync())
        : null;
    onSetupPhase?.call('identityRead');
    return saved;
  });
  onSetupPhase?.call('initReady');
  final identity = existing ?? Identity.generate();
  if (existing == null) {
    key.writeAsStringSync(identity.privateKey);
    certificate.writeAsStringSync(identity.certificate);
  }
  if (receive) {
    final server = Receiver(
      identity: identity,
      journal: journal,
      jobs: await journal.read(),
      deviceName: () => 'Lab receiver',
      allowPlain: () => args.contains('--test-plain'),
      onUpdate: () {},
      onOffer: (offer) {
        if (offer == null) return;
        stdout.writeln('Accept? Y/N');
        offer.decide(stdin.readLineSync() == 'y');
      },
    );
    await server.start(host: host, port: port);
    stdout.writeln('Ready');
    return;
  }
  final mode = args.first;
  final pin = Identity.certificatePin(
    File(old ? 'old.crt' : 'rx.crt').readAsStringSync(),
  );
  if (mode == 'blocked' || mode == 'mismatch') {
    try {
      await probePeer(
        host,
        defaultPort,
        pin: mode == 'blocked' ? pin : identity.pin,
      );
    } on TransferException catch (e) {
      if (e.status != (mode == 'blocked' ? 503 : 403)) rethrow;
      stdout.writeln('Rejected $mode');
      return;
    }
    throw StateError('Unexpected connection');
  }
  if (mode == 'resume') await probePeer(host, port, pin: pin);
  final sender =
      makeSender?.call(journal, identity) ??
      Sender(journal, () => 'Lab sender', identity, () {});
  final job = mode == 'resume'
      ? (await journal.read()).singleWhere(
          (job) => job.state == JobState.interrupted,
        )
      : await sender.createVerified(Peer('Lab receiver', host, port, pin), [
          args[1],
        ], encrypted: mode != 'plain');
  if (mode == 'interrupt') File('sender.pid').writeAsStringSync('$pid');
  await sender.run(job);
  if (mode == 'decline' && job.state == JobState.declined) return;
  if (mode == 'decline' ||
      job.state != JobState.complete ||
      job.done != job.total) {
    throw StateError('Unexpected transfer state: ${job.state} ${job.error}');
  }
}
