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
    if (Platform.isWindows) {
      return DynamicLibrary.open('$dir\\bytween_lanes.dll');
    }
    if (Platform.isMacOS) {
      // The Go toolchain targets 13+. Older or unknown systems keep Dart.
      final version = RegExp(r'\b(\d+)\.')
          .firstMatch(Platform.operatingSystemVersion);
      if (version == null || int.parse(version[1]!) < 13) return null;
      if (const bool.fromEnvironment('MAC_LANES_LAB')) {
        return DynamicLibrary.open('$dir/lib/libbytween_lanes.dylib');
      }
      if (dir.endsWith('/Contents/MacOS')) {
        return DynamicLibrary.open('$dir/../Frameworks/libbytween_lanes.dylib');
      }
    }
  } on ArgumentError {
    return null;
  }
  return null;
}
