import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:bytween/app_state.dart';
import 'package:bytween/ui/clipboard_text.dart';
import 'package:bytween/core/identity.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/core/pickup.dart';
import 'package:bytween/core/receiver.dart';
import 'package:bytween/core/sender.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

class _LoopbackTestBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

class _BlockedSave extends Journal {
  _BlockedSave(super.root, super.received);
  final save = Completer<void>();

  @override
  Future<void> write(Job job) => save.future;
}

class _BlockedBundleJournal extends Journal {
  _BlockedBundleJournal(super.root, super.received);

  bool fail = true;
  final batches = <List<int>>[];

  @override
  Future<List<int>> acknowledgeBundle(
    Job job,
    List<int> batch, {
    required int activeBundles,
    void Function()? beforeSeal,
    List<int> Function()? additional,
  }) async {
    if (fail) throw const FileSystemException('Checkpoint unavailable');
    final saved = await super.acknowledgeBundle(
      job,
      batch,
      activeBundles: activeBundles,
      beforeSeal: beforeSeal,
      additional: additional,
    );
    batches.add(saved);
    return saved;
  }
}

class _ParallelJournal extends Journal {
  _ParallelJournal(super.root, super.received);

  final indices = <int>{};
  final overlap = Completer<void>();

  @override
  Future<void> acknowledge(Job job, int index, int offset) async {
    indices.add(index);
    if (indices.length == maxParallelUploads && !overlap.isCompleted) {
      overlap.complete();
    }
    await overlap.future.timeout(const Duration(seconds: 6));
    await super.acknowledge(job, index, offset);
  }
}

class _OutOfOrderJournal extends Journal {
  _OutOfOrderJournal(super.root, super.received);

  final laterChunk = Completer<int>();
  final writes = <int>[];
  bool interruptFirst = true;

  @override
  Future<void> acknowledgeChunk(Job job, int index, int end) async {
    if (interruptFirst && end == job.parallelChunkBytes) {
      await laterChunk.future.timeout(const Duration(seconds: 15));
      throw const FileSystemException(
        'Simulated failure to save the first chunk',
      );
    }
    await super.acknowledgeChunk(job, index, end);
    writes.add(end);
    if (end != job.parallelChunkBytes && !laterChunk.isCompleted) {
      laterChunk.complete(end);
    }
  }
}

class _FailCancellationWriteJournal extends Journal {
  _FailCancellationWriteJournal(super.root, super.received);

  bool failCancellation = true;
  bool failPublication = false;

  @override
  Future<void> write(Job job) async {
    if (failCancellation && job.state == JobState.cancelledKept) {
      failCancellation = false;
      throw const FileSystemException('Simulated failure to save cancellation');
    }
    await super.write(job);
  }

  @override
  Future<Directory> publishRecovery(Job job) async {
    if (failPublication) {
      failPublication = false;
      throw const FileSystemException('Simulated failure to publish recovery');
    }
    return super.publishRecovery(job);
  }
}

void main() {
  _LoopbackTestBinding();
  late Directory temporary;
  late Journal source;
  late Journal destination;
  late Receiver receiver;
  late Identity senderId;
  late Identity receiverId;
  late Peer peer;
  late int offers;
  const local = '127.0.0.1';

  Future<void> startReceiver({
    bool plaintext = false,
    List<Job> jobs = const [],
    bool accept = true,
    bool listen = true,
    void Function()? onUpdate,
    void Function(ReceiveOffer)? onOffer,
  }) async {
    receiver = Receiver(
      identity: receiverId,
      journal: destination,
      jobs: jobs,
      deviceName: () => 'Studio PC',
      allowPlain: () => plaintext,
      onUpdate: onUpdate ?? () {},
      onOffer: (offer) {
        if (offer == null) return;
        offers++;
        if (onOffer == null) {
          offer.decide(accept);
        } else {
          onOffer(offer);
        }
      },
    );
    if (listen) {
      await receiver.start(port: 0, host: local);
      peer = await probePeer(local, receiver.port!, pin: receiverId.pin);
    }
  }

  Future<File> content(String name, int size) async {
    final file = File(p.join(temporary.path, name));
    await file.parent.create(recursive: true);
    final random = Random(2718);
    await file.writeAsBytes(
      List<int>.generate(size, (_) => random.nextInt(256)),
    );
    return file;
  }

  Future<File> sparseContent(String name, int size, {int first = 42}) async {
    final file = File(p.join(temporary.path, name));
    final handle = await file.open(mode: FileMode.write);
    try {
      await handle.truncate(size);
      for (final (offset, byte) in [
        (0, first),
        if (size >= maxTransferRange) (maxTransferRange - 1, 137),
        if (size > maxTransferRange) (maxTransferRange, 31),
        (size - 1, 233),
      ]) {
        await handle.setPosition(offset);
        await handle.writeByte(byte);
      }
    } finally {
      await handle.close();
    }
    return file;
  }

  setUpAll(() {
    senderId = Identity.generate();
    receiverId = Identity.generate();
  });

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('bytween-test-');
    source = Journal(
      Directory(p.join(temporary.path, 's')),
      Directory(p.join(temporary.path, 's-files')),
    );
    destination = Journal(
      Directory(p.join(temporary.path, 'r')),
      Directory(p.join(temporary.path, 'r-files')),
    );
    await source.initialize();
    await destination.initialize();
    offers = 0;
  });

  tearDown(() async {
    await receiver.stop();
    await deleteSettled(temporary);
  });

  test(
    'cold dial checks the live name and reuses only the verified socket',
    () async {
      await startReceiver(listen: false);
      final server = await HttpServer.bindSecure(local, 0, receiverId.context);
      addTearDown(() => server.close(force: true));
      final phases = <String>[];
      onSetupPhase = phases.add;
      addTearDown(() => onSetupPhase = null);
      final ports = <int>[];
      server.listen((r) async {
        expect(r.uri.path, '/v1/device');
        expect(r.method, 'GET');
        ports.add(r.connectionInfo!.remotePort);
        await r.drain<void>();
        r.response.write(
          jsonEncode({'name': 'Live ${ports.length}', 'pin': receiverId.pin}),
        );
        await r.response.close();
      });
      final saved = Peer('Old', local, server.port, receiverId.pin);
      final fresh = await recheckPeer(saved);
      expect(fresh.name, 'Live 1');
      expect(phases, ['probeStart', 'probeTcp', 'probeTls', 'probeReady']);
      phases.clear();
      final checked = await recheckPeer(fresh);
      expect(checked.name, 'Live 2');
      expect(phases, isEmpty);
      expect(ports, [ports.first, ports.first]);
    },
  );

  test(
    'cold dial rejects another certificate before HTTP and job creation',
    () async {
      await startReceiver(listen: false);
      final server = await HttpServer.bindSecure(local, 0, receiverId.context);
      addTearDown(() => server.close(force: true));
      final requests = <String>[];
      server.listen((r) async {
        requests.add(r.uri.path);
        await r.response.close();
      });
      final sender = Sender(source, () => 'Sender', senderId, () {});
      final file = await content('never-offered', 42);
      final target = Peer('Saved', local, server.port, senderId.pin);
      await expectLater(
        sender.createVerified(target, [file.path], encrypted: true),
        throwsA(
          isA<TransferException>().having((e) => e.status, 'status', 403),
        ),
      );
      expect(await source.read(), isEmpty);
      expect(requests, isEmpty);
    },
  );

  test(
    'cold dial never follows device redirects or trusts a conflicting pin',
    () async {
      await startReceiver(listen: false);
      final server = await HttpServer.bindSecure(local, 0, receiverId.context);
      addTearDown(() => server.close(force: true));
      final paths = <String>[];
      server.listen((r) async {
        paths.add(r.uri.path);
        await r.drain<void>();
        if (paths.length == 1) {
          r.response.statusCode = 302;
          r.response.headers.set('location', '/wrong');
          r.response.write(jsonEncode({'error': 'Redirect refused'}));
        } else {
          r.response.write(
            jsonEncode({'name': 'Changed', 'pin': senderId.pin}),
          );
        }
        await r.response.close();
      });
      final saved = Peer('Receiver', local, server.port, receiverId.pin);
      await expectLater(recheckPeer(saved), throwsA(isA<TransferException>()));
      await expectLater(
        recheckPeer(saved),
        throwsA(
          isA<TransferException>().having((e) => e.status, 'status', 403),
        ),
      );
      expect(paths, ['/v1/device', '/v1/device']);
    },
  );

  test(
    'signed file envelope preserves the original wire bytes and recipient',
    () async {
      await startReceiver(listen: false);
      final body = <String, dynamic>{
        'pin': senderId.pin,
        'name': 'Quotes " and newline\n and \\',
        'encrypted': true,
        'entries': [
          for (var i = 0; i < 128; i++)
            {'path': 'Łódź/写真🎁-$i', 'size': i, 'directory': false},
        ],
      };
      final bytes = senderId.encodeSignedOffer(receiverId.pin, body);
      final decoded = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final signature = decoded['signature'] as String;
      expect(
        bytes,
        utf8.encode(
          jsonEncode({
            'offer': body,
            'certificate': senderId.certificate,
            'signature': signature,
          }),
        ),
      );
      final offer = decoded['offer'] as Map<String, dynamic>;
      bool valid(String pin) =>
          Identity.verify(senderId.certificate, signature, pin, offer);
      expect(valid(receiverId.pin), isTrue);
      expect(valid(senderId.pin), isFalse);
      offer['encrypted'] = false;
      expect(valid(receiverId.pin), isFalse);
    },
  );

  test('early signing never sends through a failed recovery save', () async {
    await startReceiver();
    final blocked = _BlockedSave(source.root, source.received);
    final phases = <String>[];
    onSetupPhase = phases.add;
    addTearDown(() => onSetupPhase = null);
    final sender = Sender(blocked, () => 'Sender', senderId, () {});
    final pending = sender.create(peer, [
      const Entry('test', 42),
    ], encrypted: true);
    expect(phases, ['signStart', 'signReady']);
    expect(offers, 0);
    blocked.save.completeError(const FileSystemException('save failed'));
    await expectLater(pending, throwsA(isA<FileSystemException>()));
    expect(offers, 0);
    expect(phases, isNot(contains('created')));
  });

  for (final change in ['none', 'name', 'entries', 'endpoint']) {
    test('prepared offer rechecks signed inputs with change $change', () async {
      final phases = <String>[];
      onSetupPhase = phases.add;
      addTearDown(() => onSetupPhase = null);
      String name = 'Original';
      final entries = [const Entry('one', 42)];
      await startReceiver(
        onOffer: (offer) {
          expect(offer.job.peer.name, name);
          expect(offer.job.entries.single.path, entries.single.path);
          offer.decide(false);
        },
      );
      final sender = Sender(source, () => name, senderId, () {});
      final job = await sender.create(peer, entries, encrypted: true);
      expect(offers, 0);
      if (change == 'name') name = 'Updated';
      if (change == 'entries') entries[0] = const Entry('two', 42);
      await sender.run(job, endpoint: change == 'endpoint' ? peer : null);
      expect(offers, 1);
      expect(job.state, JobState.declined, reason: job.error);
      expect(
        phases,
        containsAllInOrder([
          'signStart',
          'signReady',
          'created',
          'signed',
          'sendingOffer',
        ]),
      );
      expect(phases.contains('signReuse'), change == 'none');
    });
  }

  test('offer timing is local and reported only after a decision', () async {
    final traces = <List<int>>[];
    onOfferTiming = (read, verify, prepare) =>
        traces.add([read, verify, prepare]);
    addTearDown(() => onOfferTiming = null);
    await startReceiver(
      onOffer: (offer) {
        expect(traces, isEmpty);
        offer.decide(false);
      },
    );
    final file = await content('decline.bin', 65);
    final sender = Sender(source, () => 'Sender', senderId, () {});
    final job = await sender.createVerified(peer, [file.path], encrypted: true);
    await sender.run(job);
    expect(job.state, JobState.declined);
    expect(offers, 1);
    expect(traces.single, everyElement(greaterThanOrEqualTo(0)));
    expect(traces.single.reduce((a, b) => a + b), greaterThan(0));
    expect(await destination.received.list().isEmpty, isTrue);
  });

  test('clipboard text survives an encrypted transfer without exposing contents in metadata', () async {
    await startReceiver();
    const text = '  Two lines 🌈\nمرحبا\n';
    final path = await stageClipboardText(source, text);
    final sender = Sender(source, () => 'Computer', senderId, () {});
    final outgoing = await sender.create(
      peer,
      await buildManifest([path]),
      encrypted: true,
    );
    expect(hasClipboardText(outgoing), isFalse);
    expect(jsonEncode(outgoing.toJson()), isNot(contains('Two lines')));
    await sender.run(outgoing);
    expect(outgoing.state, JobState.complete, reason: outgoing.error);
    final incoming = receiver.jobs[outgoing.id]!;
    expect(incoming.encrypted, isTrue);
    expect(
      await readClipboardText(destination, incoming, incoming.entries.single),
      text,
    );
  });

  test(
    'concurrent file scan cannot bypass a changed receiver identity',
    () async {
      await startReceiver();
      final sender = Sender(source, () => 'test', senderId, () {});
      final file = await content('pin.bin', 32768);
      final wrong = Peer('Receiver', peer.host, peer.port, senderId.pin);
      await expectLater(
        sender.createVerified(wrong, [file.path], encrypted: true),
        throwsA(
          isA<TransferException>().having((e) => e.status, 'status', 403),
        ),
      );
      expect(await source.read(), isEmpty);
      expect(offers, 0);
      final job = await sender.createVerified(peer, [
        file.path,
      ], encrypted: true);
      await sender.run(job);
      expect(job.state, JobState.complete);
      expect(offers, 1);
    },
  );

  test(
    'queued sends survive restart and can be cancelled while offline',
    () async {
      await startReceiver();
      final state = AppState(source, senderId, [], 'Phone', false);
      await state.trust(peer);
      await state.saveDevice(peer);
      final payload = await content('queued.bin', 128 * 1024);
      final queued = await state.createJob(
        peer,
        [payload.path],
        true,
        queued: true,
      );
      final cancelled = await state.createJob(
        peer,
        [payload.path],
        true,
        queued: true,
      );
      await state.drainQueue();
      expect(offers, 0);
      await receiver.stop();
      await state.cancel(cancelled);

      final saved = await source.read();
      expect(
        saved.singleWhere((job) => job.id == cancelled.id).state,
        JobState.cancelled,
      );
      final resumed = saved.singleWhere((job) => job.id == queued.id);
      expect(resumed.state, JobState.queued);
      await startReceiver();
      final reopened = AppState(source, senderId, saved, 'Phone', false);
      await reopened.run(resumed, endpoint: peer);
      expect(resumed.state, JobState.complete, reason: resumed.error);
      expect(offers, 1);
      final folder = destination.destination(receiver.jobs[queued.id]!);
      expect(
        await File(p.join(folder.path, 'queued.bin')).readAsBytes(),
        await payload.readAsBytes(),
      );
      reopened.dispose();
      state.dispose();
    },
  );

  test(
    'leased selections stream the original bytes and close their handles',
    () async {
      await startReceiver();
      final payload = await content('provider-bytes.bin', 256 * 1024);
      final marker = File(p.join(temporary.path, 'document.bin'));
      await marker.writeAsString('provider handle');
      final entries = await buildManifest([
        marker.path,
      ], statSource: (_) => payload.stat());
      var closed = false;
      final sender = Sender(
        source,
        () => 'Phone',
        senderId,
        () {},
        openSource: (path) async {
          expect(path, marker.path);
          return (
            file: payload,
            close: () async {
              closed = true;
            },
          );
        },
      );
      final job = await sender.create(peer, entries, encrypted: true);
      await sender.run(job);
      expect(job.state, JobState.complete, reason: job.error);
      expect(closed, isTrue);
      final folder = destination.destination(receiver.jobs[job.id]!);
      expect(
        digest(await File(p.join(folder.path, 'document.bin')).readAsBytes()),
        digest(await payload.readAsBytes()),
      );
    },
  );

  test('nearby pairing tries other endpoints for the same device', () async {
    await startReceiver();
    final stale = Peer('Studio PC', '127.0.0.2', peer.port, receiverId.pin);
    final otherDevice = Peer(peer.name, peer.host, peer.port, senderId.pin);

    await expectLater(
      probeNearbyPeer(stale, [otherDevice]),
      throwsA(
        isA<TransferException>().having(
          (error) => error.message,
          'message',
          contains('No reply from ${stale.host}:${stale.port}'),
        ),
      ),
    );
    final connected = await probeNearbyPeer(stale, [stale, otherDevice, peer]);

    expect(connected.host, peer.host);
    expect(connected.port, peer.port);
    expect(connected.pin, receiverId.pin);
    expect(offers, 0);
  });

  test(
    'a stalled pairing connection reports the exact receiver address',
    () async {
      await startReceiver();
      final stalled = await ServerSocket.bind(local, 0);
      addTearDown(stalled.close);
      final sockets = <Socket>[];
      addTearDown(() {
        for (final socket in sockets) {
          socket.destroy();
        }
      });
      stalled.listen(sockets.add);

      await expectLater(
        probePeer(local, stalled.port, pin: receiverId.pin),
        throwsA(
          isA<TransferException>().having(
            (error) => error.message,
            'message',
            contains('No reply from $local:${stalled.port}'),
          ),
        ),
      );
    },
  );

  test(
    'encrypted batches preserve two folders, an archive and empty items',
    () async {
      await startReceiver();
      final archive = await content('media.zip', 256 * 1024);
      final video = await content('Work/Footage/wide.mov', 144 * 1024);
      final document = await content('Notes/brief.txt', 512);
      await Directory(p.join(temporary.path, 'Work', 'Empty')).create();
      await File(p.join(temporary.path, 'Notes', 'blank')).create();

      final sender = Sender(source, () => 'Pixel', senderId, () {});
      final job = await sender.create(
        peer,
        await buildManifest([
          archive.path,
          p.join(temporary.path, 'Work'),
          p.join(temporary.path, 'Notes'),
        ]),
        encrypted: true,
      );
      await sender.run(job);

      expect(job.error, isNull);
      expect(job.state, JobState.complete);
      expect(offers, 1);
      final received = receiver.jobs[job.id]!;
      expect(received.state, JobState.complete);
      expect(received.peer.pin, senderId.pin);
      final folder = destination.destination(received);
      for (final (file, relative) in [
        (archive, 'media.zip'),
        (video, 'Work/Footage/wide.mov'),
        (document, 'Notes/brief.txt'),
      ]) {
        expect(
          digest(await File(safePath(folder.path, relative)).readAsBytes()),
          digest(await file.readAsBytes()),
        );
      }
      expect(
        await Directory(safePath(folder.path, 'Work/Empty')).exists(),
        isTrue,
      );
      expect(await File(safePath(folder.path, 'Notes/blank')).length(), 0);
      expect((await destination.read()).single.state, JobState.complete);
      expect((await source.read()).single.peer.name, 'Studio PC');
    },
  );

  for (final (encrypted, size) in [
    (true, parallelFileMinimum + 731),
    (false, parallelFileMinimum + 731),
    (true, 4 * shortChunkSize + 731),
    (true, 4 * compactChunkSize + 731),
    (true, dualRangeMinimum),
    (true, mediumParallelMinimum - 1),
  ]) {
    test(
      'parallel ${encrypted ? 'TLS' : 'plaintext'} resumes out-of-order chunks after restart ($size bytes)',
      () async {
        final journal = _OutOfOrderJournal(
          destination.root,
          destination.received,
        );
        destination = journal;
        await startReceiver(plaintext: !encrypted);
        final file = await sparseContent('parallel.bin', size);
        expect(await file.length(), size);
        final sender = Sender(
          source,
          () => 'Pixel',
          senderId,
          () {},
          parallelism: 4,
        );
        final job = await sender.create(
          peer,
          await buildManifest([file.path]),
          encrypted: encrypted,
        );
        await sender.run(job);
        expect(job.state, JobState.interrupted, reason: job.error);
        expect(journal.laterChunk.isCompleted, isTrue);
        final finishedEarly = await journal.laterChunk.future;

        await receiver.stop();
        final incoming = (await journal.read()).single;
        expect(incoming.offsets.single, 0);
        if (size < compactParallelMinimum) {
          expect(incoming.parallelChunkBytes, shortChunkSize);
        }
        expect(incoming.completedChunks[0], contains(finishedEarly));
        expect(
          incoming.progress,
          greaterThanOrEqualTo(incoming.parallelChunkBytes),
        );

        journal.interruptFirst = false;
        await startReceiver(plaintext: !encrypted, jobs: [incoming]);
        final outgoing = (await source.read()).single;
        await sender.run(outgoing, endpoint: peer);
        expect(outgoing.state, JobState.complete, reason: outgoing.error);
        expect(offers, 1);
        expect(
          journal.writes.where((end) => end == finishedEarly),
          hasLength(1),
        );
        final received = File(
          p.join(journal.destination(incoming).path, 'parallel.bin'),
        );
        expect(
          await crypto.sha256.bind(received.openRead()).single,
          await crypto.sha256.bind(file.openRead()).single,
        );
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }

  test('old receiver checkpoints survive discarding out-of-order chunks for a sequential retry', () async {
    await startReceiver();
    final file = await sparseContent('fallback.bin', parallelFileMinimum);
    final sender = Sender(source, () => 'Pixel', senderId, () {});
    final outgoing = await sender.create(
      peer,
      await buildManifest([file.path]),
      encrypted: true,
    );
    final job = Job(
      id: outgoing.id,
      token: digestText(outgoing.token),
      peer: outgoing.peer,
      entries: outgoing.entries,
      encrypted: true,
      incoming: true,
      state: JobState.interrupted,
      created: outgoing.created,
    );
    await destination.write(job);
    for (final end in [
      2 * parallelChunkSize,
      parallelChunkSize,
      4 * parallelChunkSize,
    ]) {
      await destination.acknowledgeChunk(job, 0, end);
      job.recordChunk(0, end);
    }
    await destination.discardChunks(job, 0);
    final restored = (await destination.read()).single;
    expect(restored.offsets.single, 2 * parallelChunkSize);
    expect(restored.completedChunks, isEmpty);
    expect(restored.progress, restored.done);
  });

  test(
    'pause and resume after both peers reload from disk with a new endpoint',
    () async {
      await startReceiver();
      final file = await content('big.zip', chunkSize * 2 + 500);
      late Sender sender;
      Job? outgoing;
      sender = Sender(source, () => 'Pixel', senderId, () {
        final job = outgoing;
        if (job != null &&
            job.state == JobState.sending &&
            job.done >= chunkSize) {
          sender.pause(job);
        }
      });
      final job = await sender.create(
        peer,
        await buildManifest([file.path]),
        encrypted: true,
      );
      outgoing = job;
      await sender.run(job);
      expect(job.state, JobState.paused, reason: job.error);
      expect(job.done, chunkSize);
      expect(
        await destination.destination(receiver.jobs[job.id]!).exists(),
        isFalse,
      );
      await receiver.stop();

      final log = File(
        p.join(destination.root.path, 'transfers', 'in-${job.id}.offsets'),
      );
      await log.writeAsBytes([250, 251, 252], mode: FileMode.append);
      final persisted = await destination.read();
      expect(persisted.single.done, chunkSize);
      expect(persisted.single.state, JobState.interrupted);
      expect(await log.length(), 16);
      // Simulate bytes flushed before the matching checkpoint after a crash.
      final partial = File(
        safePath(destination.partial(persisted.single).path, 'big.zip'),
      );
      await partial.writeAsBytes(List.filled(768, 77), mode: FileMode.append);
      await startReceiver(jobs: persisted);

      final reloaded = (await source.read()).single;
      await Sender(
        source,
        () => 'Pixel',
        senderId,
        () {},
      ).run(reloaded, endpoint: peer);
      expect(reloaded.state, JobState.complete, reason: reloaded.error);
      expect(offers, 1);
      final finalFile = File(
        safePath(
          destination.destination(receiver.jobs[job.id]!).path,
          'big.zip',
        ),
      );
      expect(await finalFile.length(), await file.length());
      expect(
        digest(await finalFile.readAsBytes()),
        digest(await file.readAsBytes()),
      );
    },
  );

  test(
    'an interrupted socket leaves a recoverable receiver checkpoint',
    () async {
      Future<void>? closing;
      await startReceiver(
        onUpdate: () {
          if (closing == null &&
              receiver.jobs.values.any((job) => job.done >= chunkSize)) {
            closing = receiver.stop();
          }
        },
      );
      final file = await content('interrupted.bin', chunkSize + 890);
      final sender = Sender(source, () => 'Pixel', senderId, () {});
      final job = await sender.create(
        peer,
        await buildManifest([file.path]),
        encrypted: true,
      );
      await sender.run(job);
      await closing;
      expect(job.state, JobState.interrupted);
      final persisted = await destination.read();
      expect(persisted.single.done, chunkSize);
      await startReceiver(jobs: persisted);
      await sender.run(job, endpoint: peer);
      expect(job.state, JobState.complete, reason: job.error);
      final target = File(
        safePath(
          destination.destination(receiver.jobs[job.id]!).path,
          'interrupted.bin',
        ),
      );
      expect(
        digest(await target.readAsBytes()),
        digest(await file.readAsBytes()),
      );
    },
  );

  for (final pauseOnReceiver in [false, true]) {
    test(
      pauseOnReceiver
          ? 'the receiving device can pause an active encrypted stream'
          : 'an encrypted stream resumes from disk after the socket is cut',
      () async {
        Future<void>? interruption;
        var checkpoint = 0;
        await startReceiver(
          onUpdate: () {
            final incoming = receiver.jobs.values.firstOrNull;
            if (incoming != null && incoming.done > 0 && checkpoint == 0) {
              checkpoint = incoming.done;
              interruption = pauseOnReceiver
                  ? receiver.setPaused(incoming, true)
                  : receiver.stop();
            }
          },
        );
        const size = streamUploadMinimum + 789;
        final file = await sparseContent('stream.bin', size);
        // Keep exercising the sequential stream and its resume path.
        final sender = Sender(
          source,
          () => 'Pixel',
          senderId,
          () {},
          parallelism: 1,
        );
        final job = await sender.create(
          peer,
          await buildManifest([file.path]),
          encrypted: true,
        );
        await sender.run(job);
        await interruption;
        expect(job.state, JobState.interrupted, reason: job.error);
        expect(job.done, 0);
        expect(checkpoint, greaterThan(chunkSize));
        expect(checkpoint, lessThan(size));

        final persisted = (await destination.read()).single;
        expect(persisted.done, checkpoint);
        if (pauseOnReceiver) {
          expect(persisted.state, JobState.paused);
          await receiver.setPaused(receiver.jobs[job.id]!, false);
        } else {
          expect(persisted.state, JobState.interrupted);
          await startReceiver(jobs: [persisted]);
        }

        await sender.run(job, endpoint: peer);
        expect(job.state, JobState.complete, reason: job.error);
        expect(offers, 1);
        final target = File(
          safePath(
            destination.destination(receiver.jobs[job.id]!).path,
            'stream.bin',
          ),
        );
        expect(await target.length(), size);
        expect(
          await crypto.sha256.bind(target.openRead()).single,
          await crypto.sha256.bind(file.openRead()).single,
        );
      },
    );
  }

  test(
    'plaintext requires receiver consent and preserves binary bytes',
    () async {
      await startReceiver();
      final file = await content('payload.bin', 64 * 1024);
      final sender = Sender(source, () => 'Pixel', senderId, () {});
      final job = await sender.create(
        peer,
        await buildManifest([file.path]),
        encrypted: false,
      );
      await sender.run(job);
      expect(job.error, 'Receiver requires encryption');
      expect(offers, 0);
      await receiver.stop();
      await startReceiver(plaintext: true);
      await sender.run(job, endpoint: peer);
      expect(job.state, JobState.complete, reason: job.error);
      final target = File(
        safePath(
          destination.destination(receiver.jobs[job.id]!).path,
          'payload.bin',
        ),
      );
      expect(
        digest(await target.readAsBytes()),
        digest(await file.readAsBytes()),
      );
    },
  );

  test('updated peers use larger checkpoints after the first range', () async {
    final checkpoints = <int>[];
    await startReceiver(
      plaintext: true,
      onUpdate: () {
        final done = receiver.jobs.values.firstOrNull?.done ?? 0;
        if (done > (checkpoints.lastOrNull ?? 0)) checkpoints.add(done);
      },
    );
    final file = File(p.join(temporary.path, 'large.bin'));
    final handle = await file.open(mode: FileMode.write);
    final size = 3 * chunkSize + 256;
    try {
      await handle.truncate(size);
      await handle.setPosition(size - 1);
      await handle.writeByte(42);
    } finally {
      await handle.close();
    }
    final sender = Sender(source, () => 'Pixel', senderId, () {});
    final job = await sender.create(
      peer,
      await buildManifest([file.path]),
      encrypted: false,
    );
    await sender.run(job);
    expect(job.state, JobState.complete, reason: job.error);
    expect(checkpoints.first, chunkSize);
    expect(checkpoints[1] - checkpoints.first, greaterThan(chunkSize));
    final target = File(
      p.join(destination.destination(receiver.jobs[job.id]!).path, 'large.bin'),
    );
    expect(
      digest(await target.readAsBytes()),
      digest(await file.readAsBytes()),
    );
  });

  test(
    'HTTPS bundle requires a saved checkpoint and retries every unsaved file',
    () async {
      final journal = _BlockedBundleJournal(
        destination.root,
        destination.received,
      );
      destination = journal;
      await startReceiver();
      final files = [
        for (var i = 0; i < 16; i++) await content('small-$i.bin', 4096 + i),
      ];
      final sender = Sender(
        source,
        () => 'Pixel',
        senderId,
        () {},
        parallelism: 1,
      );
      final outgoing = await sender.create(
        peer,
        await buildManifest(files.map((file) => file.path).toList()),
        encrypted: true,
      );
      await sender.run(outgoing);
      final incoming = receiver.jobs[outgoing.id]!;
      expect(outgoing.state, JobState.interrupted);
      expect(incoming.completedFiles, 0);
      expect(journal.batches, isEmpty);

      journal.fail = false;
      final transfers = <List<int>>[];
      final checkpoints = <List<int>>[];
      onUploadTiming =
          (
            n,
            b,
            size,
            first,
            sent,
            reply,
            open,
            source,
            consumer,
            readyFiles,
          ) => transfers.add([
            n,
            b,
            size,
            first,
            sent,
            reply,
            open,
            source,
            consumer,
            readyFiles,
          ]);
      onHttpsBundleCheckpoint = (n, b, added, journal, tail) =>
          checkpoints.add([n, b, added, journal, tail]);
      addTearDown(() {
        onUploadTiming = null;
        onHttpsBundleCheckpoint = null;
      });
      await sender.run(outgoing);
      expect(outgoing.state, JobState.complete, reason: outgoing.error);
      expect(
        journal.batches.expand((batch) => batch),
        List.generate(files.length, (i) => i),
      );
      expect(journal.batches.length, lessThan(files.length));
      expect(checkpoints.single[0], files.length);
      expect(checkpoints.single[1], journal.batches.length);
      final t = transfers.single;
      expect(t[0], outgoing.total);
      expect(t[1], 1);
      expect(t[2], outgoing.total);
      expect(t[3] <= t[4] && t[4] <= t[5], isTrue);
      expect(t[7] + t[8], lessThanOrEqualTo(t[4] + 1));
      expect(t[9], inInclusiveRange(0, 8));
      final folder = destination.destination(incoming);
      for (final file in files) {
        expect(
          await File(p.join(folder.path, p.basename(file.path))).readAsBytes(),
          await file.readAsBytes(),
        );
      }
    },
  );

  test('bundle read failure drains pending leases before retry', () async {
    var approved = false;
    await startReceiver(
      onOffer: (offer) {
        approved = true;
        offer.decide(true);
      },
    );
    final files = [
      for (var i = 0; i < 16; i++) await content('prefetch-$i.bin', 4096 + i),
    ];
    var fail = true;
    var opened = 0, closed = 0, peak = 0;
    var premature = false;
    final sender = Sender(
      source,
      () => 'Phone',
      senderId,
      () {},
      parallelism: 1,
      openSource: (path) async {
        if (!approved) premature = true;
        final ordinal = opened++;
        peak = max(peak, opened - closed);
        if (fail && ordinal == 0) {
          throw const FileSystemException('Source unavailable');
        }
        return (
          file: File(path),
          close: () async {
            await Future<void>.delayed(const Duration(milliseconds: 2));
            closed++;
          },
        );
      },
    );
    final job = await sender.create(
      peer,
      await buildManifest(files.map((f) => f.path).toList()),
      encrypted: true,
    );
    await sender.run(job);
    expect(job.state, JobState.interrupted);
    expect(opened, inInclusiveRange(2, 8));
    expect(closed, opened - 1);
    expect(receiver.jobs[job.id]!.completedFiles, 0);
    expect(premature, isFalse);
    fail = false;
    opened = closed = peak = 0;
    await sender.run(job);
    expect(job.state, JobState.complete, reason: job.error);
    expect(peak, inInclusiveRange(2, 8));
    expect(closed, files.length);
    expect(opened, closed);
    final folder = destination.destination(receiver.jobs[job.id]!);
    for (final f in files) {
      expect(
        await File(p.join(folder.path, p.basename(f.path))).readAsBytes(),
        await f.readAsBytes(),
      );
    }
  });

  test('declined bundle never starts source prefetch', () async {
    await startReceiver(accept: false);
    var opened = 0;
    final files = [
      for (var i = 0; i < 12; i++) await content('declined-$i.bin', 256 + i),
    ];
    final sender = Sender(
      source,
      () => 'Phone',
      senderId,
      () {},
      parallelism: 1,
      openSource: (path) async {
        opened++;
        return (file: File(path), close: null);
      },
    );
    final job = await sender.create(
      peer,
      await buildManifest(files.map((f) => f.path).toList()),
      encrypted: true,
    );
    await sender.run(job);
    expect(offers, 1);
    expect(opened, 0);
    expect(job.state, isNot(JobState.complete));
  });

  test('a paused file bundle resumes at complete file boundaries', () async {
    Future<void>? paused;
    await startReceiver(
      onUpdate: () {
        final incoming = receiver.jobs.values.firstOrNull;
        // Flushed files are acknowledged in batches, so the count can step
        // past 2.
        if (paused == null &&
            incoming != null &&
            incoming.completedFiles >= 2) {
          paused = receiver.setPaused(incoming, true);
        }
      },
    );
    final files = [
      for (var i = 1; i <= 10; i++) await content('bundle-$i.bin', i * 8193),
    ];
    final sender = Sender(
      source,
      () => 'Pixel',
      senderId,
      () {},
      parallelism: 1,
    );
    final outgoing = await sender.create(
      peer,
      await buildManifest(files.map((file) => file.path).toList()),
      encrypted: true,
    );
    await sender.run(outgoing);
    await paused;
    final incoming = receiver.jobs[outgoing.id]!;
    expect(incoming.state, JobState.paused);
    final kept = incoming.completedFiles;
    expect(kept, inInclusiveRange(2, 9));
    expect(outgoing.state, JobState.interrupted);

    await receiver.setPaused(incoming, false);
    await sender.run(outgoing);
    expect(outgoing.state, JobState.complete, reason: outgoing.error);
    final folder = destination.destination(incoming);
    for (final file in files) {
      final received = File(p.join(folder.path, p.basename(file.path)));
      expect(await received.readAsBytes(), await file.readAsBytes());
    }
  });

  test('four files in one batch make progress concurrently', () async {
    final parallel = _ParallelJournal(destination.root, destination.received);
    destination = parallel;
    await startReceiver();
    final files = [
      for (var index = 1; index <= maxParallelUploads; index++)
        await content('file-$index.bin', index * 64 * 1024),
    ];
    final sender = Sender(source, () => 'Pixel', senderId, () {});
    final job = await sender.create(
      peer,
      await buildManifest(files.map((file) => file.path).toList()),
      encrypted: true,
    );
    await sender.run(job);
    expect(job.state, JobState.complete, reason: job.error);
    expect(parallel.indices, {0, 1, 2, 3});
    final folder = destination.destination(receiver.jobs[job.id]!);
    for (final file in files) {
      final result = File(p.join(folder.path, p.basename(file.path)));
      expect(
        digest(await result.readAsBytes()),
        digest(await file.readAsBytes()),
      );
    }
  });

  test(
    'code transfer resumes over a new receiver-initiated connection',
    () async {
      await startReceiver(listen: false);
      final file = await content('code-transfer.bin', chunkSize + 512);
      late Sender sender;
      Job? job;
      var pauseOnce = true;
      sender = Sender(source, () => 'Phone', senderId, () {
        final outgoing = job;
        if (pauseOnce &&
            outgoing != null &&
            outgoing.state == JobState.sending &&
            outgoing.done >= chunkSize) {
          pauseOnce = false;
          sender.pause(outgoing);
        }
      });

      Future<void> connectAndSend() async {
        final invite = await PickupInvitation.open(local, senderId);
        try {
          final code = PickupCode.parse(invite.code.value);
          final receiving = dialPickup(code, receiverId, 'Laptop').then(
            (socket) => receiver.receiveConnected(
              socket,
              senderPinPrefix: code.pinPrefix,
            ),
          );
          final computer = await invite.request;
          final connection = await invite.accept(computer);
          try {
            job ??= await sender.create(
              computer,
              await buildManifest([file.path]),
              encrypted: true,
              receiverConnects: true,
            );
            await sender.run(
              job!,
              endpoint: computer,
              connectedSocket: connection,
            );
          } finally {
            connection.destroy();
          }
          await receiving.timeout(const Duration(seconds: 8));
        } finally {
          await invite.close();
        }
      }

      await connectAndSend();
      expect(receiver.port, isNull);
      expect(job!.state, JobState.paused, reason: job!.error);
      expect((await destination.read()).single.done, chunkSize);
      job = (await source.read()).single;
      expect(job!.receiverConnects, isTrue);
      await connectAndSend();
      expect(offers, 1);
      expect(job!.state, JobState.complete, reason: job!.error);
      final result = File(
        p.join(
          destination.destination(receiver.jobs[job!.id]!).path,
          'code-transfer.bin',
        ),
      );
      expect(
        digest(await result.readAsBytes()),
        digest(await file.readAsBytes()),
      );
    },
  );

  test('code receive rejects an offer from the wrong phone identity', () async {
    await startReceiver(listen: false);
    final invite = await PickupInvitation.open(local, senderId);
    try {
      final wrongPin = List.filled(64, '1').join();
      final code = PickupCode.forPhone(local, invite.code.port, wrongPin);
      final receiving = dialPickup(code, receiverId, 'Laptop').then(
        (socket) =>
            receiver.receiveConnected(socket, senderPinPrefix: code.pinPrefix),
      );
      final computer = await invite.request;
      final connection = await invite.accept(computer);
      try {
        final file = await content('wrong-phone.bin', 256);
        final sender = Sender(source, () => 'Phone', senderId, () {});
        final job = await sender.create(
          computer,
          await buildManifest([file.path]),
          encrypted: true,
          receiverConnects: true,
        );
        await sender.run(job, connectedSocket: connection);
        expect(job.state, JobState.interrupted);
        expect(
          job.error,
          'This offer does not match the phone’s connection code.',
        );
        expect(receiver.jobs, isEmpty);
        expect(offers, 0);
      } finally {
        connection.destroy();
      }
      await receiving.timeout(const Duration(seconds: 8));
    } finally {
      await invite.close();
    }
  });

  test('a corrupt plaintext range is discarded before retry', () async {
    await startReceiver(plaintext: true);
    final file = await content('verified.bin', 512 * 1024);
    final sender = Sender(source, () => 'Pixel', senderId, () {});
    final job = await sender.create(
      peer,
      await buildManifest([file.path]),
      encrypted: false,
    );
    final client = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..badCertificateCallback = (cert, _, _) => digest(cert.der) == peer.pin;
    addTearDown(() => client.close(force: true));

    Future<HttpClientResponse> post(
      String path, {
      Map<String, String> headers = const {},
      List<int> body = const [],
      int? plainPort,
    }) async {
      final request = await client.postUrl(
        Uri(
          scheme: plainPort == null ? 'https' : 'http',
          host: local,
          port: plainPort ?? peer.port,
          path: path,
        ),
      );
      headers.forEach(request.headers.set);
      request.contentLength = body.length;
      request.add(body);
      return request.close();
    }

    final offer = <String, dynamic>{
      'id': job.id,
      'token': job.token,
      'name': 'Pixel',
      'pin': senderId.pin,
      'encrypted': false,
      'entries': job.entries.map((entry) => entry.toJson()).toList(),
    };
    final accepted = await post(
      '/v1/offer',
      body: utf8.encode(
        jsonEncode({
          'offer': offer,
          'certificate': senderId.certificate,
          'signature': senderId.sign(peer.pin, offer),
        }),
      ),
    );
    expect(accepted.statusCode, HttpStatus.ok);
    await accepted.drain<void>();

    final payload = await file.readAsBytes();
    final setupResponse = await post(
      '/v1/plain-setup',
      headers: {'x-bytween-id': job.id, 'x-bytween-token': job.token},
    );
    expect(setupResponse.statusCode, HttpStatus.ok);
    final setup =
        jsonDecode(await utf8.decoder.bind(setupResponse).join()) as Map;
    final hash = digest(payload);
    final proof = plaintextChunkProof(
      setup['key'] as String,
      setup['ticket'] as String,
      0,
      0,
      payload.length,
      hash,
    );
    final tampered = await post(
      '/v1/plain-parallel',
      plainPort: setup['port'] as int,
      headers: {
        'x-bytween-id': job.id,
        'x-upload-ticket': setup['ticket'] as String,
        'x-index': '0',
        'x-offset': '1',
        'x-length': '${payload.length}',
        'x-sha256': hash,
        'x-chunk-proof': base64Url.encode(proof.bytes),
      },
      body: payload,
    );
    expect(tampered.statusCode, HttpStatus.forbidden);
    await tampered.drain<void>();
    expect(receiver.jobs[job.id]!.done, 0);

    final permitted = await post(
      '/v1/permit',
      headers: {
        'x-bytween-id': job.id,
        'x-bytween-token': job.token,
        'x-index': '0',
        'x-offset': '0',
        'x-length': '${payload.length}',
        'x-sha256': digest(payload),
      },
    );
    expect(permitted.statusCode, HttpStatus.ok);
    final permit = jsonDecode(await utf8.decoder.bind(permitted).join()) as Map;
    payload[0] ^= 1;
    final rejected = await post(
      '/v1/plain',
      plainPort: permit['port'] as int,
      headers: {'x-bytween-permit': permit['permit'] as String},
      body: payload,
    );
    expect(rejected.statusCode, 422);
    await rejected.drain<void>();
    final incoming = receiver.jobs[job.id]!;
    expect(incoming.done, 0);
    expect(
      await File(p.join(destination.partial(incoming).path, 'verified.bin'))
          .length(),
      0,
    );

    await sender.run(job);
    expect(job.state, JobState.complete, reason: job.error);
    final target = File(
      p.join(destination.destination(incoming).path, 'verified.bin'),
    );
    expect(
      digest(await target.readAsBytes()),
      digest(await file.readAsBytes()),
    );
  });

  test('a legacy receiver keeps the original maximum range size', () async {
    await startReceiver();
    final previous = await HttpServer.bindSecure(local, 0, receiverId.context);
    addTearDown(() => previous.close(force: true));
    final lengths = <int>[];
    var total = 0;
    previous.listen((request) async {
      await request.drain<void>();
      final result = switch (request.uri.path) {
        '/v1/offer' => {
          'state': 'receiving',
          'offsets': [0],
        },
        '/v1/chunk' => {'offset': total += request.contentLength},
        _ => {'state': 'complete'},
      };
      if (request.uri.path == '/v1/chunk') lengths.add(request.contentLength);
      request.response.write(jsonEncode(result));
      await request.response.close();
    });
    const size = streamUploadMinimum + 256;
    final file = await sparseContent('legacy.bin', size);
    final sender = Sender(source, () => 'Pixel', senderId, () {});
    final job = await sender.create(
      Peer(peer.name, local, previous.port, receiverId.pin),
      await buildManifest([file.path]),
      encrypted: true,
    );
    await sender.run(job);
    expect(job.state, JobState.complete, reason: job.error);
    expect(lengths, [...List.filled(size ~/ chunkSize, chunkSize), 256]);
  });

  test(
    'an immediate offer reuses the exact verified probe connection once',
    () async {
      await startReceiver(listen: false);
      final endpoint = await HttpServer.bindSecure(
        local,
        0,
        receiverId.context,
      );
      addTearDown(() => endpoint.close(force: true));
      final ports = <int>[];
      endpoint.listen((req) async {
        ports.add(req.connectionInfo!.remotePort);
        await req.drain<void>();
        req.response.write(
          jsonEncode(
            req.uri.path == '/v1/device'
                ? {'name': 'Local', 'pin': receiverId.pin}
                : {
                    'state': 'declined',
                    'offsets': [0],
                  },
          ),
        );
        await req.response.close();
      });
      final verified = await probePeer(
        local,
        endpoint.port,
        pin: receiverId.pin,
      );
      final sender = Sender(source, () => 'Phone', senderId, () {});
      final file = await content('reused.bin', 64);
      for (var i = 0; i < 2; i++) {
        final job = await sender.create(
          verified,
          await buildManifest([file.path]),
          encrypted: true,
        );
        await sender.run(
          job,
          endpoint: Peer('Discovered', local, endpoint.port, receiverId.pin),
        );
        expect(job.state, JobState.declined, reason: job.error);
      }
      expect(ports, hasLength(3));
      expect(ports[0], ports[1]);
      expect(ports[2], isNot(ports[0]));
    },
  );

  test(
    'a live recheck uses the exact peer once and validates every reply',
    () async {
      await startReceiver(listen: false);
      final server = await HttpServer.bindSecure(local, 0, receiverId.context);
      addTearDown(() => server.close(force: true));
      final ports = <int>[];
      server.listen((request) async {
        ports.add(request.connectionInfo!.remotePort);
        await request.drain<void>();
        request.response.write(
          jsonEncode({
            'name': 'Test',
            'pin': ports.length == 4 ? senderId.pin : receiverId.pin,
          }),
        );
        await request.response.close();
      });
      final original = await probePeer(local, server.port, pin: receiverId.pin);
      final fresh = await recheckPeer(original);
      expect(ports[0], ports[1]);
      await recheckPeer(original);
      expect(ports[2], isNot(ports[0]));
      await expectLater(
        recheckPeer(fresh),
        throwsA(
          isA<TransferException>().having((e) => e.status, 'status', 403),
        ),
      );
      expect(ports[3], ports[0]);
      expect(ports, hasLength(4));
    },
  );

  test('a second peer object cannot borrow an idle connection', () async {
    await startReceiver(listen: false);
    final server = await HttpServer.bindSecure(local, 0, receiverId.context);
    addTearDown(() => server.close(force: true));
    final ports = <int>[];
    server.listen((request) async {
      ports.add(request.connectionInfo!.remotePort);
      await request.drain<void>();
      request.response.write(
        jsonEncode({'name': 'Test', 'pin': receiverId.pin}),
      );
      await request.response.close();
    });
    final saved = await probePeer(local, server.port, pin: receiverId.pin);
    await recheckPeer(Peer(saved.name, local, server.port, saved.pin));
    expect(ports[0], isNot(ports[1]));
    await recheckPeer(saved);
    expect(ports[2], ports[0]);
  });

  test('mobile batch workers require compatible peers and large batches', () {
    int minimum(
      Map<String, dynamic> caps, {
      bool mobile = true,
      int files = 12,
      int total = 24 * 1024 * 1024,
    }) => encryptedWorkerMinimum(
      caps,
      mobile: mobile,
      fileCount: files,
      total: total,
    );
    const caps = {'smallWorkerTls': true, 'batchWorkerTls': batchWorkerMinimum};
    expect(minimum(caps), batchWorkerMinimum);
    expect(minimum(caps, files: 1), smallWorkerMinimum);
    expect(minimum(caps, mobile: false), smallWorkerMinimum);
    expect(minimum(caps, total: maxBundleBytes), smallWorkerMinimum);
    expect(minimum({'smallWorkerTls': true}), smallWorkerMinimum);
    expect(minimum({'batchWorkerTls': 0}), compactParallelMinimum);
    expect(minimum({}), compactParallelMinimum);
  });

  test('mobile connection authenticates before exposing a socket', () async {
    await startReceiver();
    final uri = Uri(
      scheme: 'https',
      host: local,
      port: peer.port,
      path: '/v1/device',
    );
    final impostor = Peer('Wrong', local, peer.port, senderId.pin);
    final wrong = await connectMobile(impostor, uri);
    await expectLater(wrong.socket, throwsA(isA<HandshakeException>()));
    await expectLater(
      connectMobile(peer, uri.replace(scheme: 'http')),
      throwsA(isA<HandshakeException>()),
    );
    await expectLater(
      connectMobile(peer, uri.replace(port: 1)),
      throwsA(isA<HandshakeException>()),
    );
    // Serial requests must wait for the first socket to return to the pool
    // even when the response stream and pool release finish on different ticks.
    final client = HttpClient()
      ..maxConnectionsPerHost = 1
      ..findProxy = ((_) => 'DIRECT')
      ..connectionFactory = (uri, _, _) => connectMobile(peer, uri);
    addTearDown(() => client.close(force: true));
    final timings = <int>[];
    onTransportReady = (tcp, tls) => timings.addAll([tcp, tls]);
    addTearDown(() {
      onTransportReady = null;
    });
    for (var i = 0; i < 2; i++) {
      final response = await (await client.getUrl(uri)).close();
      expect(response.certificate, isNotNull);
      final data = jsonDecode(await utf8.decoder.bind(response).join());
      expect(data['pin'], peer.pin);
    }
    expect(timings, hasLength(2));
    expect(timings, everyElement(isNonNegative));
  });

  for (final finish in [false, true]) {
    test(
      'a fresh pinned endpoint carries a whole small batch (inline finish: $finish)',
      () async {
        await startReceiver(listen: false);
        final server = await HttpServer.bindSecure(
          local,
          0,
          receiverId.context,
        );
        addTearDown(() => server.close(force: true));
        final ports = <int>[];
        final paths = <String>[];
        final payload = <int>[];
        server.listen((req) async {
          ports.add(req.connectionInfo!.remotePort);
          paths.add(req.uri.path);
          await for (final bytes in req) {
            if (req.uri.path == '/v1/bundle') payload.addAll(bytes);
          }
          req.response.write(
            jsonEncode(switch (req.uri.path) {
              '/v1/device' => {'name': 'Local', 'pin': receiverId.pin},
              '/v1/offer' => {
                'state': 'receiving',
                'offsets': List.filled(8, 0),
                'parallelUploads': 4,
                'bundleUploads': true,
                'bundleFiles': 8,
                if (finish) 'finishBundle': true,
              },
              '/v1/bundle' => {
                if (req.headers.value('x-finish-bundle') == '1')
                  'state': 'complete',
                'completed': req.headers
                    .value('x-file-indexes')!
                    .split(',')
                    .map(int.parse)
                    .toList(),
              },
              _ => {'state': 'complete'},
            }),
          );
          await req.response.close();
        });
        final sender = Sender(source, () => 'Phone', senderId, () {});
        final files = [
          for (var i = 0; i < 8; i++) await content('single-$i.bin', 32 + i),
        ];
        final saved = Peer('Saved', local, server.port, receiverId.pin);
        final job = await sender.create(
          saved,
          await buildManifest(files.map((f) => f.path).toList()),
          encrypted: true,
        );
        final verified = await probePeer(
          local,
          server.port,
          pin: receiverId.pin,
        );
        await sender.run(job, endpoint: verified);
        expect(job.state, JobState.complete, reason: job.error);
        expect(job.peer.name, 'Saved');
        expect(paths, [
          '/v1/device',
          '/v1/offer',
          '/v1/bundle',
          if (!finish) '/v1/finish',
        ]);
        expect(ports.toSet(), hasLength(1));
        expect(payload, [
          for (final f in files.reversed) ...await f.readAsBytes(),
        ]);
      },
    );
  }
  test(
    'large photo bundles release read-ahead and preserve every file',
    () async {
      await startReceiver();
      final files = [
        for (var i = 0; i < 32; i++)
          await sparseContent('photo-$i.bin', maxBundleFileBytes, first: i),
      ];
      final sender = Sender(source, () => 'Phone', senderId, () {});
      final job = await sender.create(
        peer,
        await buildManifest(files.map((f) => f.path).toList()),
        encrypted: true,
      );
      final routes = <String>[];
      onUploadAcknowledged = routes.add;
      try {
        await sender.run(job);
      } finally {
        onUploadAcknowledged = null;
      }
      expect(job.state, JobState.complete, reason: job.error);
      expect(routes, List.filled(4, 'bundle'));
      final incoming = receiver.jobs[job.id]!;
      expect(incoming.completedFiles, files.length);
      for (final file in files) {
        final copy = File(
          p.join(destination.destination(incoming).path, p.basename(file.path)),
        );
        expect(
          await crypto.sha256.bind(copy.openRead()).single,
          await crypto.sha256.bind(file.openRead()).single,
        );
      }
    },
  );

  test('an odd-sized bundle checkpoints the tail before publication', () async {
    await startReceiver();
    final files = [
      for (var i = 0; i < 19; i++) await content('odd-$i.bin', i + 11),
    ];
    final sender = Sender(
      source,
      () => 'Phone',
      senderId,
      () {},
      parallelism: 1,
    );
    final job = await sender.create(
      peer,
      await buildManifest(files.map((f) => f.path).toList()),
      encrypted: true,
    );
    await sender.run(job);
    expect(job.state, JobState.complete, reason: job.error);
    final incoming = receiver.jobs[job.id]!;
    expect(incoming.state, JobState.complete);
    expect(incoming.completedFiles, 19);
    for (final file in files) {
      final copy = File(
        p.join(destination.destination(incoming).path, p.basename(file.path)),
      );
      expect(await copy.readAsBytes(), await file.readAsBytes());
    }
  });

  test(
    'pausing aborts a stalled upload without advancing the checkpoint',
    () async {
      await startReceiver();
      final stalled = await HttpServer.bindSecure(local, 0, receiverId.context);
      addTearDown(() => stalled.close(force: true));
      final arrived = Completer<void>();
      stalled.listen((request) async {
        if (request.uri.path == '/v1/chunk') {
          arrived.complete();
          return;
        }
        await request.drain<void>();
        request.response.write(
          jsonEncode({
            'state': 'receiving',
            'offsets': [0],
          }),
        );
        await request.response.close();
      });
      final file = await content('stalled.bin', chunkSize + 256);
      final sender = Sender(source, () => 'Pixel', senderId, () {});
      final job = await sender.create(
        Peer(peer.name, local, stalled.port, receiverId.pin),
        await buildManifest([file.path]),
        encrypted: true,
      );
      final running = sender.run(job);
      await arrived.future.timeout(const Duration(seconds: 5));
      sender.pause(job);
      await running.timeout(const Duration(seconds: 5));
      expect(job.state, JobState.paused);
      expect(job.done, 0);
      expect(job.progress, 0);
    },
  );

  test(
    'wrong certificate pin and declined offer cannot upload files',
    () async {
      await startReceiver(accept: false);
      final file = await content('private.txt', 1024);
      final sender = Sender(source, () => 'Pixel', senderId, () {});
      final wrong = Peer('Imposter', local, receiver.port!, senderId.pin);
      final entries = await buildManifest([file.path]);
      final wrongJob = await sender.create(wrong, entries, encrypted: true);
      await sender.run(wrongJob);
      expect(wrongJob.state, JobState.interrupted);
      expect(receiver.jobs, isEmpty);
      expect(offers, 0);
      final declined = await sender.create(peer, entries, encrypted: true);
      await sender.run(declined);
      expect(declined.state, JobState.declined, reason: declined.error);
      expect(
        await destination.partial(receiver.jobs[declined.id]!).exists(),
        isFalse,
      );
    },
  );

  test('rejects a stale QR invite before offering a transfer', () async {
    await startReceiver();
    final current = receiver.invite('192.168.0.40');
    final scanned = Peer.parseQr(current.value);
    final paired = Peer(
      peer.name,
      peer.host,
      peer.port,
      scanned.pin,
      invite: scanned.invite,
    );
    receiver.invite('192.168.0.40'); // Rotates the outstanding invite.
    final file = await content('offer.txt', 300);
    final sender = Sender(source, () => 'Laptop', senderId, () {});
    final job = await sender.create(
      paired,
      await buildManifest([file.path]),
      encrypted: true,
    );
    await sender.run(job);
    expect(job.error, 'Pairing code expired. Scan a new code.');
    expect(offers, 0);
  });

  test(
    'saved devices persist only verified endpoints and survive reload',
    () async {
      await startReceiver();
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(paths, (_) async => temporary.path);
      FlutterSecureStorage.setMockInitialValues({
        'peer-tls-identity-v1': jsonEncode({
          'cert': senderId.certificate,
          'key': senderId.privateKey,
        }),
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(paths, null);
        FlutterSecureStorage.setMockInitialValues({});
      });
      final app = await AppState.load();
      final invite = Peer(
        peer.name,
        peer.host,
        peer.port,
        peer.pin,
        invite: secret(),
      );
      await expectLater(
        app.saveDevice(invite),
        throwsA(isA<TransferException>()),
      );
      await app.trust(invite);
      await app.saveDevice(invite);
      expect(app.autoAccepts(peer.pin), isFalse);
      await app.setAutoAccept(peer.pin, true);
      await app.setSaveFolder(destination.received.path);

      final restored = await AppState.load();
      expect(restored.autoAccepts(peer.pin), isTrue);
      if (Platform.isLinux || Platform.isWindows) {
        expect(
          restored.journal.saveFolder.path,
          await destination.received.resolveSymbolicLinks(),
        );
      }
      expect(restored.savedDevices.single.toJson(), peer.toJson());
      expect(restored.savedDevices.single.invite, isNull);
      await receiver.stop();
      await startReceiver();
      await restored.trust(
        await probePeer(peer.host, peer.port, pin: peer.pin),
      );
      expect((await AppState.load()).savedDevices.single.port, peer.port);

      await restored.removeSavedDevice(peer.pin);
      final removed = await AppState.load();
      expect(removed.savedDevices, isEmpty);
      expect(removed.verified, contains(peer.pin));
      await removed.saveDevice(peer);
      expect(removed.autoAccepts(peer.pin), isFalse);
      await removed.setAutoAccept(peer.pin, true);
      await removed.forgetDevices();
      final forgotten = await AppState.load();
      expect(forgotten.savedDevices, isEmpty);
      expect(forgotten.verified, isEmpty);
      expect(forgotten.autoAccepts(peer.pin), isFalse);
    },
  );

  test(
    'new Downloads default keeps old records and respects custom folders',
    () async {
      await startReceiver();
      final state = AppState(destination, receiverId, [], 'Device', false);
      addTearDown(state.dispose);
      final file = await content('small.txt', 2048);
      final sender = Sender(source, () => 'Phone', senderId, () {});
      Future<Job> transfer() async {
        final job = await sender.create(
          peer,
          await buildManifest([file.path]),
          encrypted: true,
        );
        await sender.run(job);
        expect(job.state, JobState.complete, reason: job.error);
        return job;
      }

      final old = await transfer();
      final downloads = await temporary.createTemp('Local Downloads ');
      final path = p.join(await downloads.resolveSymbolicLinks(), 'Bytween');
      await destination.configureDownloads(downloads);
      expect(destination.saveFolder.path, path);
      expect(await Directory(path).exists(), isFalse);
      final current = await transfer();
      final custom = await temporary.createTemp('Special ');
      await state.setSaveFolder(custom.path);
      final chosen = await transfer();
      await state.setSaveFolder(null);
      expect(destination.saveFolder.path, path);
      final restored = Journal(destination.root, destination.received);
      final records = await restored.read();
      for (final e in {
        old.id: destination.received.path,
        current.id: path,
        chosen.id: await custom.resolveSymbolicLinks(),
      }.entries) {
        final folder = restored.destination(
          records.singleWhere((job) => job.id == e.key),
        );
        expect(folder.parent.path, e.value);
        expect(
          await File(p.join(folder.path, 'small.txt')).readAsBytes(),
          await file.readAsBytes(),
        );
      }
    },
  );

  test('missing Downloads and existing files or links never redirect received data', () async {
    final downloads = Directory(p.join(temporary.path, 'missing'));
    await destination.configureDownloads(downloads);
    expect(destination.saveFolder, destination.received);
    await downloads.create();
    final path = p.join(downloads.path, 'Bytween');
    final existing = await File(path).writeAsString('original');
    await destination.configureDownloads(downloads);
    expect(destination.saveFolder, destination.received);
    expect(await existing.readAsString(), 'original');
    if (!Platform.isWindows) {
      final other = await temporary.createTemp('other');
      await existing.delete();
      await destination.configureDownloads(downloads);
      await Link(path).create(other.path);
      await expectLater(
        destination.prepareSaveFolder(),
        throwsA(isA<FileSystemException>()),
      );
      await destination.configureDownloads(downloads);
      expect(destination.saveFolder, destination.received);
      expect(await other.list().length, 0);
    }
  });

  test(
    'selected folder sticks to each batch across changes and restart',
    () async {
      await startReceiver();
      final state = AppState(destination, receiverId, [], 'TV', false);
      final file = await content('example.txt', 1024);
      final custom = await temporary.createTemp('My files ');
      final sender = Sender(source, () => 'Phone', senderId, () {});
      await state.setSaveFolder(custom.path);
      final first = await sender.create(
        peer,
        await buildManifest([file.path]),
        encrypted: true,
      );
      await sender.run(first);
      expect(first.state, JobState.complete, reason: first.error);
      await state.setSaveFolder(null);
      final second = await sender.create(
        peer,
        await buildManifest([file.path]),
        encrypted: true,
      );
      await sender.run(second);
      expect(second.state, JobState.complete, reason: second.error);
      final reloaded = Journal(destination.root, destination.received);
      final records = await reloaded.read();
      for (final send in [first, second]) {
        final received = records.singleWhere((job) => job.id == send.id);
        final path = reloaded.destination(received);
        expect(
          path.parent.path,
          send == first
              ? await custom.resolveSymbolicLinks()
              : destination.received.path,
        );
        expect(
          await File(p.join(path.path, 'example.txt')).readAsBytes(),
          await file.readAsBytes(),
        );
      }
      expect(await custom.list().length, 1);
      await expectLater(
        state.setSaveFolder(file.path),
        throwsA(isA<TransferException>()),
      );
      expect(destination.selectedFolder, isNull);
      state.dispose();
    },
  );

  test('auto-accept needs an opted-in signed sender and encryption', () async {
    final state = AppState(destination, receiverId, [], 'TV', true);
    receiver = state.receiver;
    await receiver.start(port: 0, host: local);
    peer = await probePeer(local, receiver.port!, pin: receiverId.pin);
    final known = Peer('Phone', local, defaultPort, senderId.pin);
    await expectLater(
      state.setAutoAccept(known.pin, true),
      throwsA(isA<TransferException>()),
    );
    await state.saveVerifiedDevice(known);
    state.addListener(() {
      if (state.offer case final request?) {
        if (!request.decided) {
          offers++;
          request.decide(true);
        }
      }
    });
    final file = await content('demo.txt', 256);
    Future<void> send(Identity id, {bool encrypted = true}) async {
      final sender = Sender(source, () => 'Phone', id, () {});
      final job = await sender.create(
        peer,
        await buildManifest([file.path]),
        encrypted: encrypted,
      );
      await sender.run(job);
      expect(job.state, JobState.complete, reason: job.error);
    }

    await send(senderId);
    expect(offers, 1);
    await state.setAutoAccept(known.pin, true);
    await send(senderId);
    expect(offers, 1);
    await send(Identity.generate());
    expect(offers, 2);
    await send(senderId, encrypted: false);
    expect(offers, 3);
    await state.removeSavedDevice(known.pin);
    await send(senderId);
    expect(offers, 4);
    state.dispose();
  });

  test(
    'Android saves a copy after receipt and keeps the inbox on permission loss',
    () async {
      final state = AppState(destination, receiverId, [], 'TV', false);
      receiver = state.receiver;
      await receiver.start(port: 0, host: local);
      peer = await probePeer(local, receiver.port!, pin: receiverId.pin);
      await state.saveVerifiedDevice(
        Peer('Phone', local, defaultPort, senderId.pin),
      );
      await state.setAutoAccept(senderId.pin, true);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(platformFiles, (call) async {
        if (call.method == 'saveReceived') {
          final args = call.arguments as Map;
          calls.add(args['uri'] as String);
          if (!await Directory(args['source'] as String).exists()) {
            throw StateError('Missing batch');
          }
          if (calls.length > 1) throw PlatformException(code: 'denied');
          return 'Download/Bytween/transfer';
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(platformFiles, null),
      );
      final file = await content('x.txt', 42);
      final sender = Sender(source, () => 'Phone', senderId, () {});
      for (final target in ['downloads', 'content://provider/tree/abc', null]) {
        await state.setAndroidFolder(target, target == null ? null : 'folder');
        final job = await sender.create(
          peer,
          await buildManifest([file.path]),
          encrypted: true,
        );
        await sender.run(job);
        expect(job.state, JobState.complete, reason: job.error);
        final incoming = receiver.jobs[job.id]!;
        for (
          var i = 0;
          i < 50 && incoming.copyStatus == 'Saving a copy…';
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(
          incoming.copyStatus,
          target == null
              ? isNull
              : target == 'downloads'
              ? contains('Copy saved')
              : contains('Could not copy'),
        );
        expect(
          await File(p.join(destination.destination(incoming).path, 'x.txt'))
              .readAsBytes(),
          await file.readAsBytes(),
        );
      }
      expect(calls, ['downloads', 'content://provider/tree/abc']);
      state.dispose();
    },
  );

  test('a fresh QR invite is accepted and consumed once', () async {
    await startReceiver();
    final qr = receiver.invite('192.168.0.40');
    final scanned = Peer.parseQr(qr.value);
    final paired = Peer(
      peer.name,
      peer.host,
      peer.port,
      scanned.pin,
      invite: scanned.invite,
    );
    final pairedBack = <Peer>[];
    receiver.onInvitePaired = pairedBack.add;
    final file = await content('invite.txt', 1234);
    final sender = Sender(source, () => 'Laptop', senderId, () {});
    final entries = await buildManifest([file.path]);
    final accepted = await sender.create(paired, entries, encrypted: true);
    await sender.run(accepted);
    expect(accepted.state, JobState.complete, reason: accepted.error);
    final reused = await sender.create(paired, entries, encrypted: true);
    await sender.run(reused);
    expect(reused.error, 'Pairing code expired. Scan a new code.');
    expect(offers, 1);
    expect(pairedBack.map((p) => p.pin), [senderId.pin]);
  });

  test(
    'cancelling a paused send removes partial files on the receiver',
    () async {
      await startReceiver();
      final file = await content('discard.bin', chunkSize + 10);
      late Sender sender;
      Job? outgoing;
      sender = Sender(source, () => 'Laptop', senderId, () {
        final job = outgoing;
        if (job != null &&
            job.state == JobState.sending &&
            job.done >= chunkSize) {
          sender.pause(job);
        }
      });
      final job = await sender.create(
        peer,
        await buildManifest([file.path]),
        encrypted: true,
      );
      outgoing = job;
      await sender.run(job);
      expect(job.state, JobState.paused, reason: job.error);
      final incoming = receiver.jobs[job.id]!;
      expect(await destination.partial(incoming).exists(), isTrue);
      await sender.cancel(job);
      expect(job.state, JobState.cancelled);
      expect(incoming.state, JobState.cancelled);
      final recovered = destination.completedPartial(incoming);
      expect(
        await File(p.join(recovered.path, 'discard.bin')).exists(),
        isFalse,
      );
      expect(await destination.partial(incoming).exists(), isFalse);
    },
  );

  for (final keep in [true, false]) {
    test(
      'paused export survives cancellation with keep completed set to $keep',
      () async {
        await startReceiver();
        final first = await content('done.bin', 128);
        final second = await content('partial.bin', chunkSize + 10);
        late Sender sender;
        Job? outgoing;
        sender = Sender(source, () => 'Laptop', senderId, () {
          final job = outgoing;
          if (job != null &&
              job.state == JobState.sending &&
              job.offsets[0] == 128) {
            sender.pause(job);
          }
        }, parallelism: 1);
        final job = await sender.create(
          peer,
          await buildManifest([first.path, second.path]),
          encrypted: true,
        );
        outgoing = job;
        await sender.run(job);
        expect(job.state, JobState.paused);
        final incoming = receiver.jobs[job.id]!;
        final exported = await receiver.exportCompleted(incoming);
        expect(
          await File(p.join(exported.path, 'done.bin')).readAsBytes(),
          await first.readAsBytes(),
        );
        expect(
          await File(p.join(exported.path, 'partial.bin')).exists(),
          isFalse,
        );
        expect(await destination.partial(incoming).exists(), isTrue);
        await sender.cancel(job);
        expect(job.state, JobState.cancelled);
        expect(incoming.state, JobState.cancelled);
        expect(incoming.fileChoicePending, isTrue);
        expect((await destination.read()).single.fileChoicePending, isTrue);
        await receiver.forget(incoming);
        expect(receiver.jobs.containsKey(incoming.id), isTrue);
        await sender.run(job);
        await sender.run(job, reconnect: true);
        expect(job.state, JobState.cancelled);
        expect(offers, 1);
        await receiver.cancel(incoming, keepCompleted: keep);
        expect(incoming.fileChoicePending, isFalse);
        expect(
          incoming.state,
          keep ? JobState.cancelledKept : JobState.cancelled,
        );
        final recovered = destination.completedPartial(incoming);
        expect(await recovered.exists(), keep);
        if (keep) {
          expect(
            await File(p.join(recovered.path, 'done.bin')).readAsBytes(),
            await first.readAsBytes(),
          );
          expect(
            await File(p.join(recovered.path, 'partial.bin')).exists(),
            isFalse,
          );
        }
        expect(await destination.partial(incoming).exists(), isFalse);
        await receiver.forget(incoming);
        expect(await exported.exists(), isTrue);
        expect(await recovered.exists(), keep);
      },
    );
  }

  for (final initiatedBy in ['sender', 'receiver', 'offline sender']) {
    test('permanent cancellation by $initiatedBy survives restart', () async {
      await startReceiver();
      final file = await content('unfinished.bin', chunkSize * 4 + 10);
      late Sender sender;
      Job? outgoing;
      Future<void>? stop;
      var triggered = false;
      sender = Sender(source, () => 'Laptop', senderId, () {
        final job = outgoing;
        if (triggered ||
            job == null ||
            job.state != JobState.sending ||
            job.done < chunkSize) {
          return;
        }
        triggered = true;
        if (initiatedBy == 'sender') {
          stop = sender.cancel(job);
        } else if (initiatedBy == 'receiver') {
          stop = receiver.cancel(receiver.jobs[job.id]!, keepCompleted: false);
        } else {
          sender.pause(job);
        }
      }, parallelism: 1);
      final job = await sender.create(
        peer,
        await buildManifest([file.path]),
        encrypted: true,
      );
      outgoing = job;
      await sender.run(job);
      expect(triggered, isTrue);
      await stop;
      final offline = initiatedBy == 'offline sender';
      if (offline) {
        expect(job.state, JobState.paused);
        await receiver.stop();
        job.state = JobState.interrupted;
        job.autoResume = true;
        await sender.cancel(job);
      }
      expect(job.state, JobState.cancelled, reason: job.error);
      expect(job.autoResume, isFalse);
      final restored = (await source.read()).single;
      expect(restored.state, JobState.cancelled);
      expect(restored.cancelNoticePending, offline);
      expect(restored.autoResume, isFalse);
      if (offline) {
        await startReceiver(jobs: await destination.read());
        await sender.deliverCancellation(restored, endpoint: peer);
        expect(restored.cancelNoticePending, isFalse);
      }
      await sender.run(restored, reconnect: true);
      await sender.run(restored);
      expect(offers, 1);
      expect(restored.state, JobState.cancelled);
      final incoming = receiver.jobs[job.id]!;
      expect(incoming.state, JobState.cancelled);
      expect(await destination.partial(incoming).exists(), isFalse);
      expect((await destination.read()).single.state, JobState.cancelled);
    });
  }

  test('retrying Keep completed recovers files finished after a failed cancellation', () async {
    final failingJournal = _FailCancellationWriteJournal(
      destination.root,
      destination.received,
    );
    destination = failingJournal;
    await startReceiver();
    final first = await content('first.bin', 128);
    final second = await content('second.bin', 256);
    final third = await content('third.bin', 512);
    late Sender sender;
    late Job outgoing;
    var pauseAfter = 1;
    sender = Sender(source, () => 'Laptop', senderId, () {
      if (outgoing.state == JobState.sending &&
          outgoing.completedFiles == pauseAfter) {
        sender.pause(outgoing);
      }
    }, parallelism: 1);
    outgoing = await sender.create(
      peer,
      await buildManifest([first.path, second.path, third.path]),
      encrypted: true,
    );
    await sender.run(outgoing);
    var incoming = receiver.jobs[outgoing.id]!;
    await expectLater(
      receiver.cancel(incoming),
      throwsA(isA<FileSystemException>()),
    );
    expect(await destination.completedPartial(incoming).exists(), isFalse);
    await receiver.stop();
    await startReceiver(jobs: await destination.read());

    pauseAfter = 2;
    await sender.run(outgoing, endpoint: peer);
    incoming = receiver.jobs[outgoing.id]!;
    expect(incoming.completedFiles, 2);
    failingJournal.failPublication = true;
    await expectLater(
      receiver.cancel(incoming),
      throwsA(isA<FileSystemException>()),
    );
    expect(incoming.state, JobState.cancelledKept);
    expect(await destination.partial(incoming).exists(), isTrue);
    await receiver.stop();
    await startReceiver(jobs: await destination.read());
    incoming = receiver.jobs[outgoing.id]!;
    final recovered = await receiver.exportCompleted(incoming);
    expect(
      await File(p.join(recovered.path, 'first.bin')).readAsBytes(),
      await first.readAsBytes(),
    );
    expect(
      await File(p.join(recovered.path, 'second.bin')).readAsBytes(),
      await second.readAsBytes(),
    );
    expect(await File(p.join(recovered.path, 'third.bin')).exists(), isFalse);
    expect(await destination.partial(incoming).exists(), isFalse);
  });

  test('an active send can withdraw an offer awaiting approval', () async {
    final offered = Completer<ReceiveOffer>();
    await startReceiver(onOffer: offered.complete);
    final file = await content('withdraw.bin', 128);
    final sender = Sender(source, () => 'Laptop', senderId, () {});
    final job = await sender.create(
      peer,
      await buildManifest([file.path]),
      encrypted: true,
    );
    final running = sender.run(job);
    final offer = await offered.future;
    expect(sender.isRunning(job), isTrue);
    await sender.cancel(job);
    await running;
    expect(job.state, JobState.cancelled);
    expect(offer.job.state, JobState.declined);
    expect(await destination.partial(offer.job).exists(), isFalse);
  });

  group('shared network and delivery boundaries', () {
    Future<Job> prepare(Sender sender, List<File> files) async => sender.create(
      peer,
      await buildManifest(files.map((f) => f.path).toList()),
      encrypted: true,
    );

    test(
      'no staging while approval is pending, even for a repeat sender',
      () async {
        final second = Completer<ReceiveOffer>();
        await startReceiver(
          onOffer: (offer) {
            if (offers == 1) {
              offer.decide(true);
            } else {
              second.complete(offer);
            }
          },
        );
        final sender = Sender(source, () => 'Phone', senderId, () {});
        final file = await content('repeat.bin', 1200);
        final first = await prepare(sender, [file]);
        await sender.run(first);
        expect(first.state, JobState.complete);
        final next = await prepare(sender, [file]);
        final sending = sender.run(next);
        final pending = await second.future.timeout(const Duration(seconds: 5));
        try {
          expect(next.done, 0);
          expect(await destination.partial(pending.job).exists(), isFalse);
          expect(await destination.destination(pending.job).exists(), isFalse);
        } finally {
          pending.decide(false);
          await sending;
        }
        expect(next.state, JobState.declined);
        expect(next.autoResume, isFalse);
        expect(offers, 2);
        expect(await destination.destination(pending.job).exists(), isFalse);
        final original = destination.destination(receiver.jobs[first.id]!);
        expect(
          await File(p.join(original.path, 'repeat.bin')).readAsBytes(),
          await file.readAsBytes(),
        );
      },
    );

    test(
      'closing Receive during review leaves no published or partial files',
      () async {
        final review = Completer<ReceiveOffer>();
        await startReceiver(onOffer: review.complete);
        final sender = Sender(source, () => 'Phone', senderId, () {});
        final job = await prepare(sender, [
          await content('waiting.bin', 16384),
        ]);
        final sending = sender.run(job);
        final offer = await review.future.timeout(const Duration(seconds: 5));
        await receiver.stop();
        await sending.timeout(const Duration(seconds: 8));
        await offer.settled;
        expect(receiver.port, isNull);
        expect(job.state, isNot(JobState.complete));
        expect(job.done, 0);
        expect(job.autoResume, isFalse);
        expect(await destination.partial(offer.job).exists(), isFalse);
        expect(await destination.destination(offer.job).exists(), isFalse);
      },
    );

    test('a changed selection cannot be reported as delivered', () async {
      await startReceiver();
      final sender = Sender(source, () => 'Phone', senderId, () {});
      final file = await content('changed.bin', 8192);
      final job = await prepare(sender, [file]);
      await file.writeAsBytes([123]);
      await sender.run(job);
      expect(job.state, JobState.interrupted);
      expect(job.autoResume, isFalse);
      expect(job.error, isNotEmpty);
      expect(
        await destination.destination(receiver.jobs[job.id]!).exists(),
        isFalse,
      );
    });

    test('simultaneous identical filenames stay in separate batches', () async {
      await startReceiver();
      final sender = Sender(source, () => 'Phone', senderId, () {});
      final files = [
        await content('left/report.bin', 256),
        await content('right/report.bin', 257),
      ];
      final jobs = [
        for (final file in files) await prepare(sender, [file]),
      ];
      await Future.wait(jobs.map((job) => sender.run(job)));
      expect(offers, 2);
      for (var i = 0; i < jobs.length; i++) {
        final job = jobs[i];
        expect(job.state, JobState.complete, reason: job.error);
        final folder = destination.destination(receiver.jobs[job.id]!);
        expect(
          await File(p.join(folder.path, 'report.bin')).readAsBytes(),
          await files[i].readAsBytes(),
        );
      }
    });

    test(
      'same-name device with a different identity cannot resume a job',
      () async {
        await startReceiver();
        final sender = Sender(source, () => 'Phone', senderId, () {});
        final job = await prepare(sender, [await content('pending.bin', 2048)]);
        job.state = JobState.interrupted;
        final changed = Peer(peer.name, peer.host, peer.port, senderId.pin);
        await expectLater(
          sender.run(job, endpoint: changed),
          throwsA(isA<TransferException>()),
        );
        expect(job.peer.pin, receiverId.pin);
        expect(offers, 0);
        expect(job.done, 0);
        expect(receiver.jobs, isEmpty);
      },
    );
  });

  test('rejects an altered signed offer', () async {
    await startReceiver();
    final body = <String, dynamic>{
      'id': secret(),
      'token': secret(),
      'name': 'Pixel',
      'pin': senderId.pin,
      'encrypted': true,
      'entries': const <Map<String, Object?>>[],
    };
    final signature = senderId.sign(peer.pin, body);
    body['name'] = 'Another device';
    final client = HttpClient(
      context: SecurityContext(withTrustedRoots: false),
    );
    client.badCertificateCallback = (cert, _, _) =>
        digest(cert.der) == peer.pin;
    try {
      final request = await client.postUrl(
        Uri(scheme: 'https', host: local, port: peer.port, path: '/v1/offer'),
      );
      request.write(
        jsonEncode({
          'offer': body,
          'signature': signature,
          'certificate': senderId.certificate,
        }),
      );
      final response = await request.close();
      expect(response.statusCode, 403);
      await response.drain<void>();
      expect(offers, 0);
    } finally {
      client.close(force: true);
    }
  });
}
