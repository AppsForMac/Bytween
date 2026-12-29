part of 'app_state.dart';

/// Text stays in memory. Files stay in the normal transfer journal, so
/// resuming, cancelling or clearing a transfer updates the same chat card.
class ChatItem {
  ChatItem.message(this.text, this.incoming) : job = null, at = DateTime.now();
  ChatItem.file(Job file)
    : text = null,
      job = file,
      at = file.created,
      incoming = file.incoming;
  final String? text;
  final Job? job;
  final bool incoming;
  final DateTime at;
}

class ChatSession extends ChangeNotifier {
  ChatSession(this._app);
  final AppState _app;
  final _messages = <String, List<ChatItem>>{};
  final _pending = <Job, ReceiveOffer>{};
  final _seen = <String, ({Presence state, DateTime at})>{};
  final _unread = <String, int>{};
  final _refreshing = <String>{};
  final _confirmed = <String, Peer>{};
  bool _foreground = true;
  String? _open;

  bool allowed(String pin) =>
      !_app._disposed &&
      _app.listening &&
      _app.verified.contains(pin) &&
      _app.isDeviceSaved(pin);
  int unread(String pin) => _unread[pin] ?? 0;
  int get unreadCount => _unread.values.fold(0, (a, b) => a + b);
  ReceiveOffer? request(Job job) => _pending[job];

  List<ChatItem> thread(String pin) {
    if (!_app.isDeviceSaved(pin)) return [];
    final files = {
      ..._pending.keys,
      ..._app.transferRecords.where((j) => j.chat && j.peer.pin == pin),
    };
    return [
      ...?_messages[pin],
      for (final job in files)
        if (job.peer.pin == pin) ChatItem.file(job),
    ]..sort((a, b) => b.at.compareTo(a.at));
  }

  void foreground(bool value) {
    _foreground = value;
    if (value && _open != null) read(_open!);
  }

  void view(String? pin) {
    _open = pin;
    if (pin != null && _foreground) read(pin);
  }

  void read(String pin) {
    if (!_app._disposed && _unread.remove(pin) != null) notifyListeners();
  }

  void forget(String pin) {
    _messages.remove(pin);
    _unread.remove(pin);
    _confirmed.remove(pin);
    _seen.remove(pin);
    for (final request in _pending.values.where((p) => p.job.peer.pin == pin)) {
      request.expire();
    }
    notifyListeners();
  }

  void _arrived(String pin) {
    if (!_foreground || _open != pin) _unread[pin] = unread(pin) + 1;
  }

  void _append(String pin, String text, bool incoming) {
    final messages = _messages[pin] ??= [];
    if (messages.length >= 200) messages.removeAt(0);
    messages.add(ChatItem.message(text, incoming));
    if (incoming) _arrived(pin);
  }

  void offer(ReceiveOffer value) {
    final job = value.job;
    final pin = job.peer.pin;
    if (!allowed(pin)) {
      value.decide(false);
      return;
    }
    _pending[job] = value;
    _arrived(pin);
    unawaited(
      value.settled.then((_) {
        _pending.remove(job);
        if (_app._disposed) return;
        _app._offerSettled(value);
        notifyListeners();
      }),
    );
    if (_app.autoAccepts(pin)) value.decide(true);
    notifyListeners();
  }

  Presence presence(String pin) {
    final last = _seen[pin];
    if (!allowed(pin) ||
        last == null ||
        DateTime.now().difference(last.at).inSeconds >= 30) {
      return Presence.offline;
    }
    return last.state;
  }

  Presence incoming(String pin, String? text, Presence sender) {
    if (text != null) _append(pin, text, true);
    _seen[pin] = (state: sender, at: DateTime.now());
    notifyListeners();
    return _foreground ? Presence.online : Presence.away;
  }

  // A discovery announcement is only an address hint. Try other known
  // addresses for a probe, but never retry a potentially delivered message.
  Future<void> refresh(Peer peer) async {
    final pin = peer.pin;
    if (!_foreground || !allowed(pin) || !_refreshing.add(pin)) return;
    final before = _seen[pin];
    try {
      final tried = <(String, int)>{};
      for (final target in [
        ?_confirmed[pin],
        ?_app.nearbyDevice(pin),
        ?_app._savedDevices[pin],
      ]) {
        if (!tried.add((target.host, target.port))) continue;
        if (!allowed(pin) || !_foreground) return;
        try {
          final state = await _app.sender.chat(
            target,
            away: false,
            allowed: () => allowed(pin) && _foreground,
          );
          if (!allowed(pin)) return;
          _confirmed[pin] = target;
          if (_seen[pin] == before) {
            _seen[pin] = (state: state, at: DateTime.now());
          }
          notifyListeners();
          return;
        } on Exception {
          // An offline device or a previous build can still receive regular files.
        }
      }
      if (_seen[pin] == before) {
        _seen.remove(pin);
        _confirmed.remove(pin);
        if (!_app._disposed) notifyListeners();
      }
    } finally {
      _refreshing.remove(pin);
    }
  }

  Future<void> send(Peer peer, String text) async {
    final pin = peer.pin;
    final target = _confirmed[pin] ?? _app.nearbyDevice(pin) ?? peer;
    final state = await _app.sender.chat(
      target,
      away: !_foreground,
      text: text,
      allowed: () => allowed(pin),
    );
    if (!allowed(pin)) return;
    _confirmed[pin] = target;
    _seen[pin] = (state: state, at: DateTime.now());
    _append(pin, text, false);
    notifyListeners();
  }

  Future<void> sendFiles(Peer peer, List<String> paths) async {
    final pin = peer.pin;
    final Peer target;
    final Job job;
    try {
      if (!allowed(pin)) throw const TransferException('Chat unavailable.');
      target = await _app.connect(
        _confirmed[pin] ?? _app.nearbyDevice(pin) ?? peer,
        useDiscoveredAddresses: true,
      );
      // Older versions reject the signed chat file kind. Never downgrade to
      // a regular offer that would surface a popup on the other device.
      job = await _app.createJob(target, paths, true, chat: true);
    } catch (_) {
      // The transfer journal takes ownership only after creation succeeds.
      if (_app.supportsNativeImport || Platform.isMacOS) {
        for (final path in paths) {
          _app.removeUnusedImport(path).ignore();
        }
      }
      rethrow;
    }
    await _app.run(job, endpoint: target);
  }
}
