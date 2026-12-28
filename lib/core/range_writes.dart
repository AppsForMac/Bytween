import 'dart:async';

/// One file's active native writes. On Windows, flushing a handle can stall
/// positional writes through other handles to that file. Let the current
/// writers finish together before competing with them for a disk flush.
///
/// This controls when each caller starts its own flush. Neither the end of
/// a wave nor its deadline grants permission to acknowledge any payload.
class RangeWrites {
  int _writing = 0;
  Completer<void>? _waiting;
  Timer? _deadline;

  void start() => _writing++;

  // Leave the writer count even on disconnect or a failed native write.
  void leave() {
    if (_writing == 0) throw StateError('No active range');
    if (--_writing == 0) _release();
  }

  Future<void>? ready() {
    leave();
    if (_writing == 0) return null;
    // A stalled sibling must never hold the ready ranges indefinitely.
    // Later arrivals cannot restart the first writer's deadline.
    _deadline ??= Timer(const Duration(milliseconds: 50), _release);
    return (_waiting ??= Completer<void>()).future;
  }

  void _release() {
    _deadline?.cancel();
    _deadline = null;
    _waiting?.complete();
    _waiting = null;
  }
}
