import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

typedef _Clone = Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Uint32);
typedef _Link = Int32 Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _WinLink = Int32 Function(
  Pointer<Utf16>,
  Pointer<Utf16>,
  Pointer<Void>,
);

// A clone is independent even if the original changes while a send is queued.
bool tryClone(String source, String target) {
  if (!Platform.isMacOS) return false;
  try {
    final clone = DynamicLibrary.process()
        .lookupFunction<
          _Clone,
          int Function(Pointer<Utf8>, Pointer<Utf8>, int)
        >('clonefile');
    return using(
      (arena) =>
          clone(
            source.toNativeUtf8(allocator: arena),
            target.toNativeUtf8(allocator: arena),
            0,
          ) ==
          0,
    );
  } on ArgumentError {
    return false;
  }
}

// Only for immutable completed files in a cancelled receive. Keep the original
// name until the journal commits, so a failed cancellation can still resume.
bool linkRecovery(String source, String target) {
  try {
    if (Platform.isWindows) {
      final link = DynamicLibrary.open('kernel32.dll')
          .lookupFunction<
            _WinLink,
            int Function(Pointer<Utf16>, Pointer<Utf16>, Pointer<Void>)
          >('CreateHardLinkW');
      return using(
        (arena) =>
            link(
              target.toNativeUtf16(allocator: arena),
              source.toNativeUtf16(allocator: arena),
              nullptr,
            ) !=
            0,
      );
    }
    final link = DynamicLibrary.process()
        .lookupFunction<_Link, int Function(Pointer<Utf8>, Pointer<Utf8>)>(
          'link',
        );
    return using(
      (arena) =>
          link(
            source.toNativeUtf8(allocator: arena),
            target.toNativeUtf8(allocator: arena),
          ) ==
          0,
    );
  } on ArgumentError {
    return false;
  }
}
