import 'models.dart';

const verificationPath = '/v1/verify-device';
const verificationKind = 'verify-device-v1';

/// Each control operation has its own bounded, one-use challenge pool.
class LocalChallenges {
  final _issued = <String, ({String host, Duration at})>{};
  final _clock = Stopwatch()..start();

  String challenge(String host) {
    if (_issued.length >= 128) _issued.remove(_issued.keys.first);
    final id = secret();
    _issued[id] = (host: host, at: _clock.elapsed);
    return id;
  }

  void reset() => _issued.clear();

  bool consume(String host, Object? challenge) {
    final ticket = _issued.remove(challenge);
    return ticket != null &&
        ticket.host == host &&
        _clock.elapsed - ticket.at <= const Duration(seconds: 20);
  }
}
