import 'dart:async';

/// Coordinate only native writes to the same staged file. A flush of that
/// file can stall other Windows writers. Give already running siblings one
/// worker poll to finish before starting it. Never share a durability result.
class RangeWrites {
  final _active = <Object>{};
  Completer<bool>? _waiting;
  Timer? _timer;

  RangeWrite begin() {
    final write = RangeWrite._(this);
    _active.add(write);
    return write;
  }

  void _release(bool drained) {
    _timer?.cancel();
    _timer = null;
    final waiting = _waiting;
    _waiting = null;
    waiting?.complete(drained);
  }

  void _leave(RangeWrite write) {
    if (_active.remove(write) && _active.isEmpty) _release(true);
  }
}

class RangeWrite {
  RangeWrite._(this._group);
  final RangeWrites _group;

  /// Leave on failure or cancellation too. A sibling must still perform
  /// its own flush and journal append whether we succeeded or failed.
  void leave() => _group._leave(this);

  Future<({int others, bool drained})> beforeFlush() async {
    if (!_group._active.contains(this)) throw StateError('Write ended');
    leave();
    final others = _group._active.length;
    if (others == 0) return (others: 0, drained: true);
    final waiting = _group._waiting ??= Completer<bool>();
    // Later arrivals must not extend an earlier writer's deadline.
    _group._timer ??= Timer(
      const Duration(milliseconds: 3),
      () => _group._release(false),
    );
    return (others: others, drained: await waiting.future);
  }
}
