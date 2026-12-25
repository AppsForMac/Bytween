// Linux can start writing completed pages while the next bytes arrive.
// This is only a hint. The file and journal flushes remain mandatory.
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

class _Linux {
  final library = DynamicLibrary.process();
  late final open = library
      .lookupFunction<
        Int32 Function(Pointer<Utf8>, Int32, VarArgs<(Int32,)>),
        int Function(Pointer<Utf8>, int, int)
      >('open');
  late final close = library
      .lookupFunction<Int32 Function(Int32), int Function(int)>('close');
  late final write = library
      .lookupFunction<
        Int32 Function(Int32, Int64, Int64, Uint32),
        int Function(int, int, int, int)
      >('sync_file_range');
}

final _linux = _Linux();

class Writeback {
  Writeback._(this._fd, this._start);
  final int _fd;
  int _start;

  static Writeback? start(File file, int offset) {
    if (!Platform.isLinux || Abi.current() != Abi.linuxX64) return null;
    final path = file.path.toNativeUtf8();
    try {
      // Require all symbols before opening. Read-only, non-blocking, no
      // symlinks and no inheritance by spawned processes on Linux x86-64.
      _linux.write;
      _linux.close;
      final fd = _linux.open(path, 0x80000 | 0x20000 | 0x800, 0);
      return fd < 0 ? null : Writeback._(fd, offset);
    } on ArgumentError {
      return null;
    } finally {
      malloc.free(path);
    }
  }

  void submitted(int end) {
    final size = end - _start;
    // Submit early enough to overlap writes even on a single 8 MiB range.
    if (size < 2 * 1024 * 1024) return;
    _linux.write(_fd, _start, size, 2); // SYNC_FILE_RANGE_WRITE
    _start = end;
  }

  void close() => _linux.close(_fd);
}
