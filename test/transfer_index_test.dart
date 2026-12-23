import 'package:bytween/core/models.dart';
import 'package:bytween/ui/transfer_index.dart';
import 'package:flutter_test/flutter_test.dart';

Job item(int i, {String name = 'Laptop', String pin = 'alpha'}) => Job(
  id: 'job$i',
  token: 't',
  peer: Peer(name, '127.0.0.1', 1234, pin),
  entries: const [
    Entry('Folder', 0, directory: true),
    Entry('Folder/Readme.PDF', 500),
    Entry('Folder/empty', 0),
  ],
  encrypted: true,
  incoming: false,
  state: JobState.sending,
  created: DateTime.utc(2026, 1, i),
);

void main() {
  test('fresh progress and paused state use the same search results', () {
    final a = item(1);
    final index = TransferIndex();
    final rows = index.select([a], 'readme.pdf', null);
    expect(rows.active.single, same(a));
    a.offsets[1] = 50;
    a.state = JobState.paused;
    final updated = index.select([a], 'readme.pdf', null);
    expect(updated.active, same(rows.active));
    expect(updated.active.single.progress, 50);
    expect(updated.active.single.state, JobState.paused);
    a.state = JobState.complete;
    final terminal = index.select([a], 'readme.pdf', null);
    expect(terminal.active, isEmpty);
    expect(terminal.history.single, same(a));
    a.state = JobState.interrupted;
    expect(index.select([a], 'readme.pdf', null).active.single, same(a));
  });
  test(
    'updates membership, removed filters, device names and newest-first order',
    () {
      final a = item(1), b = item(2, pin: 'beta', name: 'TV');
      final jobs = [a, b];
      final index = TransferIndex();
      expect(index.select(jobs, '', null).active, [b, a]);
      expect(index.select(jobs, '', 'beta').active, [b]);
      b.peer = const Peer('New TV', '127.0.0.1', 1234, 'gamma');
      final renamed = index.select(jobs, 'new', 'beta');
      expect(renamed.activeFilter, isNull);
      expect(renamed.devices['gamma'], 'New TV');
      expect(renamed.active, [b]);
      expect(index.select(jobs, 'folder', 'alpha').active, [a]);
      final replacement = item(1);
      jobs[0] = replacement;
      expect(
        index.select(jobs, 'folder', 'alpha').active.single,
        same(replacement),
      );
      jobs.removeLast();
      expect(index.select(jobs, 'missing', null).history, isEmpty);
      expect(index.select(jobs, '', 'gamma').activeFilter, isNull);
      jobs.clear();
      final empty = index.select(jobs, '', null);
      expect(empty.devices, isEmpty);
      expect(empty.active, isEmpty);
    },
  );
  test(
    'one frame counts empty files and ignores directories and partial data',
    () {
      final a = item(1);
      expect(a.completedFiles, 1);
      a.offsets[1] = 200;
      a.speed = 100;
      expect(a.etaAtProgress(a.progress), const Duration(seconds: 3));
      expect(a.etaAtProgress(a.progress), a.eta);
      a.offsets[1] = 500;
      expect(a.completedFiles, 2);
      expect(a.etaAtProgress(a.progress), isNull);
      a.state = JobState.cancelled;
      expect(a.completedFiles, 1);
      expect(a.etaAtProgress(10), isNull);
    },
  );
}
