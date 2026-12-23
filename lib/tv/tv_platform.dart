import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Dart side of the 'bytween/platform' channel (Android only; other
/// platforms answer with safe defaults).
class TvPlatform {
  TvPlatform._();

  static const channel = MethodChannel('bytween/platform');

  static bool? _isTv;
  static bool get detected => _isTv ?? false;

  /// True on Android TV, Google TV and Fire TV. Cached after the first call.
  static Future<bool> isTv() async {
    if (_isTv case final known?) return known;
    if (kIsWeb || !Platform.isAndroid) return _isTv = false;
    try {
      return _isTv = await channel.invokeMethod<bool>('isTv') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Free bytes on the volume holding the app cache, or null if unknown.
  static Future<int?> freeBytes() async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      return await channel.invokeMethod<int>('freeBytes');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// The device name set in Android settings (or the model), if known.
  static Future<String?> deviceName() async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      return await channel.invokeMethod<String>('deviceName');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @visibleForTesting
  static void debugReset() => _isTv = null;
}
