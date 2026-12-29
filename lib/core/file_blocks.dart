import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// Default disk read size for sending a file over the network. Each read
/// costs an event-loop turn and an IO-pool hop, so 64 KiB reads (the
/// `File.openRead` default) cap throughput well below what a socket carries.
const fileBlockSize = 1024 * 1024;

/// Optional local counters. Source wait only counts time exposed to the
/// consumer. A suspended yield includes scheduling and socket backpressure.
class UploadWaits {
  final source = Stopwatch();
  final consumer = Stopwatch();
  int readyFiles = 0;
}

/// Reads `[start, end)` of [file] in [blockSize] blocks. The next read starts
/// while the consumer handles the current block. A short read means the file
/// shrank; it throws [changed] (a [FileSystemException] by default).
Stream<Uint8List> readFileBlocks(
  File file,
  int start,
  int end, {
  int blockSize = fileBlockSize,
  Object Function()? changed,
  UploadWaits? waits,
}) async* {
  if (end <= start) return;
  waits?.source.start();
  final handle = await file.open();
  Future<Uint8List>? next;
  try {
    if (start > 0) await handle.setPosition(start);
    var cursor = start;
    next = handle.read(min(blockSize, end - cursor));
    while (true) {
      final data = await next!;
      next = null;
      if (data.isEmpty) throw changed?.call() ?? const FileSystemException();
      cursor += data.length;
      if (cursor < end) {
        next = handle.read(min(blockSize, end - cursor));
        // Observe errors even if the consumer pauses or cancels at yield.
        next.ignore();
      }
      waits?.source.stop();
      waits?.consumer.start();
      yield data;
      waits?.consumer.stop();
      waits?.source.start();
      if (cursor >= end) break;
    }
  } finally {
    // A cancelled reader can leave one read in flight; it must settle before
    // the handle closes.
    await next?.then<void>((_) {}, onError: (Object _) {});
    await handle.close();
    waits?.source.stop();
  }
}
