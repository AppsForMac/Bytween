import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

/// A single producer owns the stream. Every completed save returns its own
/// file and byte budget, even when an earlier file is still flushing.
/// A slot becoming free says nothing about the durable checkpoint position.
class BundleWrites {
  BundleWrites(this.fileLimit, this.byteLimit);

  final int fileLimit;
  final int byteLimit;
  int _active = 0;
  int _bytes = 0;
  Completer<void>? _changed;
  AsyncError? _failure;

  void check() {
    final failure = _failure;
    if (failure != null) {
      Error.throwWithStackTrace(failure.error, failure.stackTrace);
    }
  }

  bool fits(int size) {
    check();
    if (size < 0 || size > byteLimit) {
      throw RangeError.range(size, 0, byteLimit);
    }
    return _active < fileLimit && _bytes + size <= byteLimit;
  }

  Future<void> get changed => (_changed ??= Completer<void>()).future;

  void start(int size, Future<void> Function() save) {
    if (!fits(size)) throw StateError('Bundle write limit exceeded');
    _active++;
    _bytes += size;
    unawaited(_run(size, save));
  }

  Future<void> _run(int size, Future<void> Function() save) async {
    try {
      await save();
    } catch (error, stack) {
      _failure ??= AsyncError(error, stack);
    } finally {
      _bytes -= size;
      _active--;
      _changed?.complete();
      _changed = null;
    }
  }

  // Cleanup must settle every writer even when reading or saving failed.
  Future<void> settle() async {
    while (_active != 0) {
      await changed;
    }
  }
}

/// Only the gap-free prefix can be recorded. When many files finish during
/// a slow journal flush, the entire ready prefix can share the next append.
List<int> readyFiles(List<int> order, int acknowledged, Set<int> flushed) {
  var end = acknowledged;
  while (end < order.length && flushed.contains(order[end])) {
    end++;
  }
  return order.sublist(acknowledged, end);
}

/// Copy fragments directly into their final bounded allocation. Holding views
/// of many TLS records until the last fragment arrives can retain whole records
/// and require a second file-sized allocation at the end.
class BundleBuffer {
  BundleBuffer(this.size);

  final int size;
  int length = 0;
  Uint8List? _bytes;

  int append(Uint8List block, int offset) {
    final count = min(size - length, block.length - offset);
    if (count <= 0) return 0;
    if (count == size &&
        offset == 0 &&
        block.lengthInBytes == size &&
        block.buffer.lengthInBytes == size) {
      _bytes = block;
    } else {
      (_bytes ??= Uint8List(
        size,
      )).setRange(length, length + count, block, offset);
    }
    length += count;
    return count;
  }

  Uint8List takeBytes() {
    if (length != size || _bytes == null) throw StateError('Incomplete file');
    final result = _bytes!;
    _bytes = null;
    return result;
  }
}
