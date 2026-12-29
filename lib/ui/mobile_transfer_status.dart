import 'dart:async';
import 'dart:io';

import '../app_state.dart';
import '../core/models.dart';

class MobileTransferStatus {
  MobileTransferStatus(this.app);

  final AppState app;
  final _session = <Job>{};
  Timer? _timer;
  bool _published = false;

  void update() {
    if (_timer != null) return;
    _publish();
  }

  void _publish() {
    final current = {
      ...app.jobs.where(
        (job) =>
            !job.incoming &&
            app.sender.isRunning(job) &&
            (job.state == JobState.waiting || job.state == JobState.sending),
      ),
      ...app.receiver.jobs.values.where(
        (job) =>
            job.state == JobState.receiving ||
            job.copyStatus == 'Saving a copy…',
      ),
    };

    // Keep the Android foreground service alive for data transfer. Chat
    // needs neither an iOS Live Activity nor a final system notification.
    if (Platform.isIOS) current.removeWhere((job) => job.chat);
    if (current.isEmpty) {
      _timer?.cancel();
      _timer = null;
      if (_session.isEmpty && _published) return;
      final previous = _session.where((job) => !job.chat).toList();
      _session.clear();
      final state = previous.isEmpty
          ? 'idle'
          : previous.every((job) => job.state == JobState.complete)
          ? 'complete'
          : previous.any((job) => job.state == JobState.paused)
          ? 'paused'
          : previous.any((job) => job.state == JobState.interrupted)
          ? 'interrupted'
          : previous.every((job) => job.state == JobState.declined)
          ? 'declined'
          : 'stopped';
      _send(state, previous);
      return;
    }

    _session.addAll(current);
    _timer ??= Timer.periodic(
      Duration(seconds: Platform.isIOS ? 2 : 1),
      (_) => _publish(),
    );
    _send(
      current.every((job) => job.state == JobState.waiting)
          ? 'waiting'
          : current.every((job) => job.incoming)
          ? 'receiving'
          : current.every((job) => !job.incoming)
          ? 'sending'
          : 'transferring',
      _session
          .where(
            (job) => current.contains(job) || job.state == JobState.complete,
          )
          .toList(),
    );
  }

  void _send(String state, List<Job> jobs) {
    _published = true;
    var total = 0;
    var received = 0;
    var eta = 0;
    var knowsEta = jobs.isNotEmpty;
    final transferring =
        state == 'sending' || state == 'receiving' || state == 'transferring';
    for (final job in jobs) {
      total += job.total;
      final bytes = job.state == JobState.complete
          ? job.total
          : job.progress.clamp(0, job.total);
      received += bytes;
      if (!transferring || bytes == job.total) continue;
      final seconds = job.etaAtProgress(bytes)?.inSeconds;
      if (seconds == null) {
        knowsEta = false;
      } else if (seconds > eta) {
        eta = seconds;
      }
    }
    final percent = state == 'complete'
        ? 100
        : total == 0 || state == 'waiting'
        ? null
        : (received * 100 ~/ total).clamp(0, 99);
    platformFiles.invokeMethod<void>('updateTransferStatus', {
      'state': state,
      'count': jobs.length,
      'percent': percent,
      'etaSeconds': knowsEta && eta > 0 ? eta : null,
    }).ignore();
  }

  void dispose() {
    _timer?.cancel();
    _send('idle', const []);
  }
}
