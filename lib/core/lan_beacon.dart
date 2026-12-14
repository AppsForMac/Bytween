// DNS-SD is primary. Limited IPv4 broadcasts help when multicast is filtered.
// Hints carry no secrets, invitations or paths and never establish trust.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'models.dart';

typedef LanHint = ({Peer peer, String os, int folders, bool receives});

class LanBeacon {
  LanBeacon(this.self, this.changed);
  final String self;
  final void Function() changed;
  static const port = 47438;
  static const _query = 'DD4?';
  static final _broadcast = InternetAddress('255.255.255.255');
  final _records = <(String, String), (LanHint, DateTime)>{};
  Iterable<LanHint> get hints => _records.values.map((r) => r.$1);
  RawDatagramSocket? _socket;
  bool _opening = false, _disposed = false;
  Timer? _timer, _debounce;
  List<int>? _announcement;
  final _clock = Stopwatch()..start();
  int _lastReply = -2000;

  static LanHint? parse(List<int> bytes, String source) {
    if (bytes.length > 512 || !isLocal(source) || source.startsWith('127.')) {
      return null;
    }
    try {
      final data = jsonDecode(utf8.decode(bytes));
      if (data case [
        'DD4',
        String pin,
        String name,
        int port,
        String os,
        int count,
        bool receives,
      ]) {
        if (!isPin(pin) ||
            port < 1 ||
            port > 65535 ||
            count < 0 ||
            count > 999 ||
            name.trim().isEmpty ||
            name.length > 80 ||
            RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]')
                .hasMatch(name) ||
            !RegExp(r'^[a-z]{2,12}$').hasMatch(os)) {
          return null;
        }
        return (
          peer: Peer(name, source, port, pin),
          os: os,
          folders: count,
          receives: receives,
        );
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  Future<void> refresh() async {
    if (_disposed ||
        _opening ||
        Platform.isIOS ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    if (_socket == null) {
      _opening = true;
      try {
        final s = await RawDatagramSocket.bind(
          InternetAddress.anyIPv4,
          port,
          reuseAddress: false,
        );
        if (_disposed) {
          s.close();
          return;
        }
        _socket = s;
        s.broadcastEnabled = true;
        s.writeEventsEnabled = false;
        s.listen(
          (event) {
            if (event != RawSocketEvent.read || _disposed) return;
            final packet = s.receive();
            if (packet == null ||
                packet.port != port ||
                packet.data.length > 512) {
              return;
            }
            final address = packet.address.address;
            if (!isLocal(address) || address.startsWith('127.')) return;
            if (packet.data.length == 4 &&
                String.fromCharCodes(packet.data) == _query) {
              if (_clock.elapsedMilliseconds - _lastReply >= 1500) _announce();
              return;
            }
            final hint = parse(packet.data, address);
            if (hint == null || hint.peer.pin == self) return;
            final key = (hint.peer.pin, address);
            final prev = _records[key]?.$1;
            if (prev == null && _records.length >= 96) return;
            _records[key] = (hint, DateTime.now());
            if (prev == null ||
                prev.peer.port != hint.peer.port ||
                prev.peer.name != hint.peer.name ||
                prev.folders != hint.folders ||
                prev.receives != hint.receives ||
                prev.os != hint.os) {
              _debounce ??= Timer(const Duration(milliseconds: 60), () {
                _debounce = null;
                changed();
              });
            }
          },
          onError: (Object _) {},
          onDone: () {
            if (_socket == s) {
              _socket = null;
              _timer?.cancel();
              _records.clear();
              if (!_disposed) changed();
            }
          },
        );
        _timer = Timer.periodic(const Duration(seconds: 15), (_) {
          final before = _records.length;
          final now = DateTime.now();
          _records.removeWhere(
            (_, r) => now.difference(r.$2) > const Duration(seconds: 32),
          );
          if (before != _records.length) changed();
          _announce();
        });
      } on SocketException {
        _socket?.close();
        _socket = null;
        return;
      } finally {
        _opening = false;
      }
    }
    _send(ascii.encode(_query));
    _announce();
  }

  void publish(String name, int servicePort, int count, bool receives) {
    _announcement = utf8.encode(
      jsonEncode([
        'DD4',
        self,
        name,
        servicePort,
        Platform.operatingSystem,
        count.clamp(0, 999),
        receives,
      ]),
    );
    _announce();
  }

  void withdraw() {
    _announcement = null;
  }

  void _announce() {
    if (_announcement == null || _socket == null) return;
    _lastReply = _clock.elapsedMilliseconds;
    _send(_announcement!);
  }

  void _send(List<int> bytes) {
    try {
      _socket?.send(bytes, _broadcast, port);
    } on SocketException {
      /* DNS-SD remains available. */
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _debounce?.cancel();
    _socket?.close();
    _socket = null;
    _records.clear();
  }
}
