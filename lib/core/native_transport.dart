import 'dart:ffi';
import 'dart:io';

final nativeTransport = _load();

DynamicLibrary? _load() {
  if (const bool.fromEnvironment('BYTWEEN_PORTABLE')) return null;
  try {
    const name = 'libbytween_lanes.so';
    if (Platform.isAndroid) return DynamicLibrary.open(name);
    final dir = File(Platform.resolvedExecutable).parent.path;
    if (Platform.isLinux) return DynamicLibrary.open('$dir/lib/$name');
    if (Platform.isMacOS && const bool.fromEnvironment('MAC_LANES_LAB')) {
      return DynamicLibrary.open('$dir/lib/libbytween_lanes.dylib');
    }
  } on ArgumentError {
    return null;
  }
  return null;
}
