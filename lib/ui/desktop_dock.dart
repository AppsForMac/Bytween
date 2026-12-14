import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/models.dart';

/// Bridges the Flutter draft and transfer state to the native drop target.
class DesktopDock {
  DesktopDock({
    required this.onDrop,
    required this.onDraft,
    required this.onTransfers,
  });

  static const _channel = MethodChannel(
    'io.github.appsformac.datadash/desktop_dock',
  );
  static bool get supported => Platform.isMacOS || Platform.isWindows;

  final Future<void> Function(List<String>) onDrop;
  final VoidCallback onDraft;
  final VoidCallback onTransfers;

  Map<String, Object?>? _lastUpdate;
  bool _enabled = true;
  bool _started = false;

  void start() {
    if (!supported || _started) return;
    _started = true;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'dropFiles':
          final paths = List<String>.from(call.arguments as List);
          if (paths.isNotEmpty) await onDrop(paths);
        case 'openDraft':
          onDraft();
        case 'openTransfers':
          onTransfers();
      }
    });
  }

  void setEnabled(bool enabled) {
    if (_enabled == enabled) return;
    _enabled = enabled;
    if (_started) unawaited(_send('setEnabled', enabled));
  }

  void dispose() {
    if (!_started) return;
    _started = false;
    _channel.setMethodCallHandler(null);
    unawaited(_send('setEnabled', false));
  }

  void update({required List<Job> jobs, required int draftCount}) {
    if (!_started) return;
    final transfers = jobs.where((job) {
      return switch (job.state) {
        JobState.sending || JobState.receiving || JobState.waiting => true,
        _ => false,
      };
    }).toList();
    final job = transfers.firstOrNull;
    final total = transfers.fold(0, (sum, job) => sum + job.total);
    final done = transfers.fold(0, (sum, job) => sum + job.progress);
    final percent = total == 0 ? 0 : (done * 100 ~/ total).clamp(0, 100);
    final String status;
    if (transfers.length > 1) {
      status = '${transfers.length} active transfers';
    } else if (job == null) {
      status = draftCount == 0
          ? 'Drop files or folders'
          : '$draftCount ready to send';
    } else if (job.state == JobState.waiting) {
      status = 'Awaiting approval';
    } else {
      status = job.incoming ? 'Receiving' : 'Sending';
    }
    final payload = <String, Object?>{
      'enabled': _enabled,
      'active': transfers.isNotEmpty,
      'status': status,
      'title': transfers.length == 1 ? job!.title : '',
      'percent': percent,
      'draftCount': draftCount,
    };
    if (mapEquals(_lastUpdate, payload)) return;
    _lastUpdate = payload;
    unawaited(_send('update', payload));
  }

  Future<void> _send(String method, Object? value) async {
    try {
      await _channel.invokeMethod<void>(method, value);
    } on MissingPluginException {
      // The app can run without a desktop host, including in widget tests.
    } on PlatformException {
      // File selection and transfer controls remain available in the app.
    }
  }
}
