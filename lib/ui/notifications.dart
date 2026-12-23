// OS notifications and window attention for incoming requests (v3 shell).
//
// In the foreground, incoming requests appear as in-app cards. When the app is
// in the background or minimised, Bytween also posts an OS notification with
// Accept and Decline, sets a dock or taskbar badge with the pending count, and
// asks for attention (dock bounce, taskbar flash, urgency hint).

import 'dart:async';
import 'dart:ffi' show DynamicLibrary;
import 'dart:io';

import '../portable.dart';

import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../core/models.dart';

/// Native window attention: badge, bounce or flash, and focus.
const attentionChannel = MethodChannel(
  'io.github.appsformac.bytween/attention',
);

const _portName = 'bytween_notification_actions';
const _offerCategory = 'bytween_offer';
const _doneCategory = 'bytween_done';

/// What the user chose on a notification.
class NotificationTap {
  const NotificationTap(this.kind, this.id, [this.action]);

  /// `offer` for an incoming request or `done` for a finished transfer.
  final String kind;

  /// The transfer id.
  final String id;

  /// `accept`, `decline` or `open`; null when the body was clicked.
  final String? action;

  /// Reads a plugin response. Windows reports the clicked button's arguments
  /// (`action|kind:id`) as the action id and the payload for a body click.
  static NotificationTap? parse(String? actionId, String? payload) {
    var action = actionId ?? '';
    var target = payload ?? '';
    final bar = action.indexOf('|');
    if (bar >= 0) {
      target = action.substring(bar + 1);
      action = action.substring(0, bar);
    } else if (action == target) {
      action = '';
    }
    final colon = target.indexOf(':');
    if (colon <= 0 || colon == target.length - 1) return null;
    return NotificationTap(
      target.substring(0, colon),
      target.substring(colon + 1),
      action.isEmpty ? null : action,
    );
  }

  @override
  String toString() => '$kind:$id${action == null ? '' : ' ($action)'}';
}

/// Stable notification id for a transfer within this process.
int notificationId(String kind, String id) =>
    Object.hash(kind, id) & 0x3fffffff;

/// Decline and other background actions on Android and iOS run in a separate
/// isolate; forward them to the app's isolate when it is alive.
@pragma('vm:entry-point')
void bytweenNotificationBackground(NotificationResponse response) {
  IsolateNameServer.lookupPortByName(_portName)
      ?.send(<String?>[response.actionId, response.payload]);
}

// Wine lacks the WinRT toast manager. The plugin can terminate the process
// inside its native initializer before a Dart exception can be caught.
// Keep in-app requests, taskbar attention and focus available independently.
bool canInitializeToasts({
  required bool windows,
  required bool Function(String) providesSymbol,
}) => !windows || !providesSymbol('wine_get_version');

class AppNotifications {
  AppNotifications._();

  static final instance = AppNotifications._();

  final _plugin = FlutterLocalNotificationsPlugin();
  final _taps = StreamController<NotificationTap>.broadcast();
  final _launch = <NotificationTap>[];
  Future<bool>? _ready;
  int _badge = -1;

  /// Notification clicks and actions, in the app's isolate.
  Stream<NotificationTap> get taps => _taps.stream;

  /// Supported on this platform and not running under `flutter test`.
  static bool get supported =>
      !kIsWeb &&
      !Platform.environment.containsKey('FLUTTER_TEST') &&
      (Platform.isAndroid ||
          Platform.isIOS ||
          Platform.isMacOS ||
          Platform.isWindows ||
          Platform.isLinux);

  /// A tap that launched the app, if any. Read once.
  NotificationTap? takeLaunchTap() =>
      _launch.isEmpty ? null : _launch.removeAt(0);

  Future<bool> initialize() => _ready ??= _initialize();

  Future<bool> _initialize() async {
    if (portable) return false;
    if (!supported) return false;
    try {
      if (!canInitializeToasts(
        windows: Platform.isWindows,
        providesSymbol: (name) =>
            DynamicLibrary.open('ntdll.dll').providesSymbol(name),
      )) {
        return false;
      }
      final darwin = DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
        notificationCategories: [
          DarwinNotificationCategory(
            _offerCategory,
            actions: [
              DarwinNotificationAction.plain(
                'accept',
                'Accept',
                options: {DarwinNotificationActionOption.foreground},
              ),
              DarwinNotificationAction.plain(
                'decline',
                'Decline',
                options: {DarwinNotificationActionOption.destructive},
              ),
            ],
          ),
          DarwinNotificationCategory(
            _doneCategory,
            actions: [
              DarwinNotificationAction.plain(
                'open',
                'Open',
                options: {DarwinNotificationActionOption.foreground},
              ),
            ],
          ),
        ],
      );
      if (Platform.isAndroid || Platform.isIOS) {
        IsolateNameServer.removePortNameMapping(_portName);
        final port = ReceivePort();
        IsolateNameServer.registerPortWithName(port.sendPort, _portName);
        port.listen((message) {
          if (message is List && message.length == 2) {
            _emit(message[0] as String?, message[1] as String?);
          }
        });
      }
      final initialized = await _plugin.initialize(
        settings: InitializationSettings(
          android: const AndroidInitializationSettings('@mipmap/ic_launcher'),
          iOS: darwin,
          macOS: darwin,
          linux: const LinuxInitializationSettings(
            defaultActionName: 'Open Bytween',
          ),
          windows: const WindowsInitializationSettings(
            appName: 'Bytween',
            appUserModelId: 'GoodReco.Bytween',
            guid: '6f1d6c3e-2b0a-4f4e-9d55-5c2b7a9e8d41',
          ),
        ),
        onDidReceiveNotificationResponse: (response) =>
            _emit(response.actionId, response.payload),
        onDidReceiveBackgroundNotificationResponse:
            bytweenNotificationBackground,
      );
      if (initialized == false) return false;
      final launch = await _plugin.getNotificationAppLaunchDetails();
      final response = launch?.notificationResponse;
      if (launch?.didNotificationLaunchApp == true && response != null) {
        final tap = NotificationTap.parse(response.actionId, response.payload);
        if (tap != null) _launch.add(tap);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  void _emit(String? actionId, String? payload) {
    final tap = NotificationTap.parse(actionId, payload);
    if (tap != null) _taps.add(tap);
  }

  /// Asks for permission to post notifications where the OS requires it.
  Future<bool> requestPermission() async {
    if (!await initialize()) return false;
    try {
      if (Platform.isAndroid) {
        return await _plugin
                .resolvePlatformSpecificImplementation<
                  AndroidFlutterLocalNotificationsPlugin
                >()
                ?.requestNotificationsPermission() ??
            false;
      }
      if (Platform.isIOS) {
        return await _plugin
                .resolvePlatformSpecificImplementation<
                  IOSFlutterLocalNotificationsPlugin
                >()
                ?.requestPermissions(alert: true, badge: true, sound: true) ??
            false;
      }
      if (Platform.isMacOS) {
        return await _plugin
                .resolvePlatformSpecificImplementation<
                  MacOSFlutterLocalNotificationsPlugin
                >()
                ?.requestPermissions(alert: true, badge: true, sound: true) ??
            false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Posts an incoming request with Accept and Decline.
  Future<void> showOffer(Job job, {int pending = 1}) async {
    if (!await initialize()) return;
    final payload = 'offer:${job.id}';
    final what = job.fileCount == 1 ? job.title : '${job.fileCount} files';
    final body =
        '${job.peer.name} wants to send $what'
        ' (${readableSize(job.total)}).';
    await _show(
      notificationId('offer', job.id),
      'Incoming transfer',
      body,
      payload,
      NotificationDetails(
        android: const AndroidNotificationDetails(
          'incoming_requests',
          'Incoming requests',
          channelDescription: 'Transfers that other devices ask to send.',
          importance: Importance.high,
          priority: Priority.high,
          category: AndroidNotificationCategory.message,
          timeoutAfter: 90000,
          actions: [
            AndroidNotificationAction(
              'accept',
              'Accept',
              showsUserInterface: true,
            ),
            AndroidNotificationAction('decline', 'Decline'),
          ],
        ),
        iOS: DarwinNotificationDetails(
          categoryIdentifier: _offerCategory,
          threadIdentifier: 'offers',
          badgeNumber: pending,
          interruptionLevel: InterruptionLevel.timeSensitive,
        ),
        macOS: DarwinNotificationDetails(
          categoryIdentifier: _offerCategory,
          threadIdentifier: 'offers',
          badgeNumber: pending,
        ),
        linux: const LinuxNotificationDetails(
          urgency: LinuxNotificationUrgency.critical,
          defaultActionName: 'Review',
          actions: [
            LinuxNotificationAction(key: 'accept', label: 'Accept'),
            LinuxNotificationAction(key: 'decline', label: 'Decline'),
          ],
        ),
        windows: WindowsNotificationDetails(
          actions: [
            WindowsAction(content: 'Accept', arguments: 'accept|$payload'),
            WindowsAction(content: 'Decline', arguments: 'decline|$payload'),
          ],
        ),
      ),
    );
  }

  /// Posts "Transfer finished" with an Open action.
  Future<void> showFinished(Job job) async {
    if (!await initialize()) return;
    final payload = 'done:${job.id}';
    await _show(
      notificationId('done', job.id),
      'Transfer finished',
      '${job.title} from ${job.peer.name} · ${readableSize(job.total)}',
      payload,
      NotificationDetails(
        android: const AndroidNotificationDetails(
          'finished_transfers',
          'Finished transfers',
          channelDescription: 'Received files that are ready to open.',
          actions: [
            AndroidNotificationAction('open', 'Open', showsUserInterface: true),
          ],
        ),
        iOS: const DarwinNotificationDetails(
          categoryIdentifier: _doneCategory,
          threadIdentifier: 'finished',
        ),
        macOS: const DarwinNotificationDetails(
          categoryIdentifier: _doneCategory,
          threadIdentifier: 'finished',
        ),
        linux: const LinuxNotificationDetails(
          defaultActionName: 'Show',
          actions: [LinuxNotificationAction(key: 'open', label: 'Open')],
        ),
        windows: WindowsNotificationDetails(
          actions: [WindowsAction(content: 'Open', arguments: 'open|$payload')],
        ),
      ),
    );
  }

  Future<void> _show(
    int id,
    String title,
    String body,
    String payload,
    NotificationDetails details,
  ) async {
    try {
      await _plugin.show(
        id: id,
        title: title,
        body: body,
        payload: payload,
        notificationDetails: details,
      );
    } catch (_) {
      // Notifications are a convenience; the in-app card still works.
    }
  }

  /// Removes the notification of a request that was answered or expired.
  Future<void> clearOffer(String id) async {
    if (!await initialize()) return;
    try {
      await _plugin.cancel(id: notificationId('offer', id));
    } catch (_) {
      // Windows without package identity cannot remove toasts.
    }
  }

  /// Shows [count] on the dock or taskbar icon; zero clears it.
  Future<void> setBadge(int count) async {
    if (!supported || count == _badge) return;
    _badge = count;
    if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
      await _native('setBadge', count);
    }
  }

  /// Bounces the dock icon, flashes the taskbar button or sets the urgency
  /// hint while the window is not focused.
  Future<void> requestAttention({bool critical = true}) async {
    if (!supported) return;
    if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
      await _native('requestAttention', critical);
    }
  }

  /// Brings the window to the front after a notification click.
  Future<void> focusApp() async {
    if (!supported) return;
    if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
      await _native('focus');
    }
  }

  Future<void> _native(String method, [Object? arguments]) async {
    try {
      await attentionChannel.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      // Older runners without the attention channel.
    } on PlatformException {
      // Badges and attention requests are best effort.
    }
  }
}
