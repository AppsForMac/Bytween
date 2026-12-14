// A worker owns exactly one file range. Its result is never a checkpoint.
// The receiver must still sync the file and persist its journal in Dart.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import 'identity.dart';
import 'models.dart';

class _Bindings {
  _Bindings(DynamicLibrary lib)
    : start = lib
          .lookupFunction<
            Int64 Function(Pointer<Utf8>),
            int Function(Pointer<Utf8>)
          >('BytweenStart'),
      poll = lib
          .lookupFunction<Int64 Function(Int64, Int32), int Function(int, int)>(
            'BytweenPoll',
          );
  final int Function(Pointer<Utf8>) start;
  final int Function(int, int) poll;
}

_Bindings? _load() {
  if (const bool.fromEnvironment('BYTWEEN_PORTABLE')) return null;
  if (!Platform.isLinux && !Platform.isAndroid) return null;
  try {
    const name = 'libbytween_lanes.so';
    final path = Platform.isAndroid
        ? name
        : '${File(Platform.resolvedExecutable).parent.path}/lib/$name';
    return _Bindings(DynamicLibrary.open(path));
  } on ArgumentError {
    return null;
  }
}

final _bindings = _load();
int completedWorkerRanges = 0;
bool get hasRangeWorkers => _bindings != null;

class RangeWorker {
  RangeWorker._(this.id);
  final int id;
  int get port => id & 65535;
  static int _next = 0;
  static RangeWorker? open({
    required File file,
    required String host,
    required String ticket,
    required int offset,
    required int length,
    required bool encrypted,
    Identity? receiver,
    Peer? peer,
    int port = 0,
  }) {
    if (!hasRangeWorkers || !isLocal(host) || !isId(ticket)) return null;
    if (receiver == null &&
        (peer == null ||
            peer.host != host ||
            !isPin(peer.pin) ||
            port < 1024 ||
            port > 65535)) {
      return null;
    }
    const tvLab = bool.fromEnvironment('TV_LAB');
    for (var i = 0; i < (tvLab && receiver != null ? 12 : 1); i++) {
      final bytes = utf8.encode(
        jsonEncode({
          'path': file.absolute.path,
          'host': host,
          'offset': offset,
          'length': length,
          'ticket': ticket,
          'plain': !encrypted,
          'port': receiver != null && tvLab ? 47500 + (_next++ % 12) : port,
          if (receiver != null) ...{
            'cert': receiver.certificate,
            'key': receiver.privateKey,
          },
          if (peer != null) 'pin': peer.pin,
        }),
      );
      final raw = calloc<Uint8>(bytes.length + 1);
      try {
        raw.asTypedList(bytes.length).setAll(0, bytes);
        final id = _bindings!.start(raw.cast());
        if (id > 0) return RangeWorker._(id);
      } finally {
        raw.asTypedList(bytes.length).fillRange(0, bytes.length, 0);
        calloc.free(raw);
      }
    }
    return null;
  }

  Future<bool> finish(
    bool Function() stopped,
    void Function(int) progress,
  ) async {
    var previous = 0;
    var done = false;
    try {
      while (true) {
        final n = _bindings!.poll(id, stopped() ? 1 : 0);
        if (n < 0) {
          done = true;
          if (n == -1) completedWorkerRanges++;
          return n == -1;
        }
        if (n > previous) {
          progress(n - previous);
          previous = n;
        }
        await Future<void>.delayed(const Duration(milliseconds: 3));
      }
    } finally {
      if (!done) {
        while (_bindings!.poll(id, 1) >= 0) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      }
    }
  }
}
