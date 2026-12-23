import '../core/models.dart';

/// Owned by a single Transfers page. Only the ordering and group membership
/// are cached. Tiles read progress, status and available actions from live jobs.
class TransferIndex {
  List<({Job job, Peer peer, bool terminal})> _source = const [];
  List<Job> _sorted = const [];
  Map<String, String> _devices = const {};
  String? _filter;
  String _query = '';
  TransferGroups? _groups;

  bool _sameJobs(Iterable<Job> jobs) {
    var i = 0;
    for (final job in jobs) {
      if (i >= _source.length) return false;
      final old = _source[i++];
      if (!identical(old.job, job) ||
          !identical(old.peer, job.peer) ||
          old.terminal != job.state.terminal) {
        return false;
      }
    }
    return i == _source.length;
  }

  TransferGroups select(Iterable<Job> jobs, String query, String? filter) {
    if (!_sameJobs(jobs)) {
      _source = [
        for (final job in jobs)
          (job: job, peer: job.peer, terminal: job.state.terminal),
      ];
      _sorted = [for (final row in _source) row.job]
        ..sort((a, b) => b.created.compareTo(a.created));
      _devices = {for (final job in _sorted) job.peer.pin: job.peer.name};
      _groups = null;
    }
    final selected = _devices.containsKey(filter) ? filter : null;
    if (_query == query && _filter == selected && _groups != null) {
      return _groups!;
    }
    _query = query;
    _filter = selected;
    final active = <Job>[], history = <Job>[];
    for (final job in _sorted) {
      if (selected != null && job.peer.pin != selected) continue;
      // Job manifests are fixed for the lifetime of a transfer.
      if (query.isNotEmpty &&
          !job.title.toLowerCase().contains(query) &&
          !job.peer.name.toLowerCase().contains(query) &&
          !job.entries.any((e) => e.path.toLowerCase().contains(query))) {
        continue;
      }
      (job.state.terminal ? history : active).add(job);
    }
    return _groups = (
      active: active,
      history: history,
      devices: _devices,
      activeFilter: selected,
    );
  }
}

typedef TransferGroups = ({
  List<Job> active,
  List<Job> history,
  Map<String, String> devices,
  String? activeFilter,
});
