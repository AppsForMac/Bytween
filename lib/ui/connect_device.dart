import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../tv/tv_platform.dart';
import '../core/models.dart';
import '../core/pickup.dart';
import '../core/receiver.dart';
import '../core/sender.dart';
import 'my_qr_sheet.dart';
import 'pairing.dart';
import 'theme.dart';

/// Shared "Connect a device" flow (v3 contract).
///
/// Opens a sheet that lets the user pair with another Bytween device: pick a
/// nearby device and compare its code, scan its QR, show this device's QR,
/// receive from a phone with a code, or add it by address. The device is
/// verified, trusted and saved. Returns the saved [Peer], or null if the user
/// cancelled.
Future<Peer?> showConnectDeviceSheet(
  BuildContext context,
  AppState app, {
  String? reason,
  bool? tv,
}) => showModalBottomSheet<Peer>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  backgroundColor: context.palette.panel,
  constraints: const BoxConstraints(maxWidth: 560),
  builder: (_) => ConnectDeviceSheet(
    app: app,
    reason: reason,
    tv: tv ?? TvPlatform.detected,
  ),
);

/// Connects to [value], asks the user to compare verification codes when the
/// device is not verified yet, then trusts it (and saves it with [save]).
///
/// Returns the device with the address that answered, or null when the user
/// said the codes do not match. Throws a [TransferException] when the device
/// cannot be reached.
Future<Peer?> pairPeer(
  BuildContext context,
  AppState app,
  Peer value, {
  bool useDiscoveredAddresses = false,
  bool save = true,
}) async {
  if (value.pin == app.identity.pin) {
    throw const TransferException('This is your own device.');
  }
  final verified = value.invite != null || app.verified.contains(value.pin);
  final Peer found;
  try {
    found = await app.connect(
      value,
      useDiscoveredAddresses: useDiscoveredAddresses,
    );
  } on TransferException catch (error) {
    if (error.status != 503) rethrow;
    throw TransferException(
      'Could not reach ${value.name}. Open Bytween on it, check that Receive is on in My QR, and use the same Wi-Fi on both. Guest Wi-Fi may keep devices apart.',
      503,
    );
  }
  // A plain paired device can use the connection just verified by connect().
  // Invitations must remain separate from direct, reusable transports.
  final peer = value.invite == null
      ? found
      : Peer(
          found.name,
          found.host,
          found.port,
          found.pin,
          invite: value.invite,
        );
  if (!verified) {
    if (!context.mounted) return null;
    unawaited(app.sender.requestVerification(peer));
    final matched = await confirmCode(context, peer);
    if (!matched) return null;
  }
  await app.trust(peer);
  if (save) {
    await app.saveDevice(peer);
  }
  return peer;
}

/// Asks the user to compare [peer]'s verification code with the one shown in
/// My QR on that device.
Future<bool> confirmCode(BuildContext context, Peer peer) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(
          'Verify ${peer.name}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Compare this code with the one on the other screen. If no request appears, open My QR there.',
            ),
            const SizedBox(height: 14),
            SelectableText(
              peer.code,
              style: TextStyle(
                color: context.palette.teal,
                fontSize: 22,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.5,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Codes match'),
          ),
        ],
      ),
    ) ??
    false;

class ConnectDeviceSheet extends StatefulWidget {
  const ConnectDeviceSheet({
    super.key,
    required this.app,
    this.reason,
    this.tv = false,
  });

  final AppState app;
  final String? reason;
  final bool tv;

  @override
  State<ConnectDeviceSheet> createState() => _ConnectDeviceSheetState();
}

class _ConnectDeviceSheetState extends State<ConnectDeviceSheet> {
  AppState get app => widget.app;
  String? _busy;
  String? _error;

  bool get _desktop =>
      Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  @override
  void initState() {
    super.initState();
    unawaited(app.discover().catchError((_) {}));
  }

  /// Runs one step at a time, so double taps do nothing, and shows failures
  /// inside the sheet.
  Future<void> _run(String key, Future<void> Function() work) async {
    if (_busy != null) return;
    setState(() {
      _busy = key;
      _error = null;
    });
    try {
      await work();
    } catch (error) {
      if (mounted) setState(() => _error = userError(error));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _pair(Peer peer, {bool useDiscoveredAddresses = false}) async {
    final saved = await pairPeer(
      context,
      app,
      peer,
      useDiscoveredAddresses: useDiscoveredAddresses,
    );
    if (saved != null && mounted) Navigator.pop(context, saved);
  }

  Future<void> _scan() async {
    final value = await scanSendQr(context);
    if (value == null || !mounted) return;
    if (PickupQr.matches(value)) {
      throw const TransferException(
        'That QR is for sending from a phone. On the phone, add files on Send, then scan it.',
      );
    }
    await _pair(Peer.parseQr(value));
  }

  Future<void> _address() async {
    final peer = await manualPeer(context);
    if (peer != null && mounted) await _pair(peer);
  }

  Future<void> _phoneCode() async {
    final navigator = Navigator.of(context);
    final host = navigator.overlay?.context;
    navigator.pop();
    if (host == null || !host.mounted) return;
    await receiveFromPhone(host, app, useQr: false).catchError((Object error) {
      if (host.mounted) {
        ScaffoldMessenger.maybeOf(host)
            ?.showSnackBar(SnackBar(content: Text(userError(error))));
      }
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app,
    builder: (context, _) {
      final nearby = app.nearby
          .where(
            (peer) =>
                peer.pin != app.identity.pin && !app.isDeviceSaved(peer.pin),
          )
          .toList();
      final busy = _busy != null;
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Connect a device',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 6),
            Text(
              widget.reason ?? 'Pair once and the device is saved for next time. Both devices need Bytween on the same network.',
              style: TextStyle(color: context.palette.muted),
            ),
            if (busy) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
            ],
            if (_error case final error?) ...[
              const SizedBox(height: 12),
              Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 16),
            SectionTitle(
              'Nearby',
              trailing: IconButton(
                tooltip: 'Search again',
                icon: const Icon(Icons.refresh),
                onPressed: busy
                    ? null
                    : () => _run('refresh', () => app.discover(refresh: true)),
              ),
            ),
            if (nearby.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  app.discoveryNotice ?? 'No new devices found yet. Open Bytween on the other device with Receive on.',
                  style: TextStyle(color: context.palette.muted),
                ),
              ),
            for (final peer in nearby)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                leading: Icon(
                  app.verified.contains(peer.pin)
                      ? Icons.verified_outlined
                      : Icons.devices_outlined,
                  color: app.verified.contains(peer.pin)
                      ? context.palette.teal
                      : null,
                ),
                title: Tooltip(
                  message: peer.name,
                  child: Text(
                    peer.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                subtitle: Text(
                  peer.host,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: context.palette.muted),
                ),
                trailing: _busy == peer.pin
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.chevron_right),
                onTap: busy
                    ? null
                    : () => _run(
                        peer.pin,
                        () => _pair(peer, useDiscoveredAddresses: true),
                      ),
              ),
            const SizedBox(height: 8),
            const Divider(),
            if (!widget.tv)
              _option(
                key: 'scan',
                icon: Icons.qr_code_scanner,
                title: qrUsesImage ? 'Open a QR image' : 'Scan a QR code',
                subtitle: 'Use the QR in My QR on the other device.',
                onTap: _scan,
              ),
            _option(
              key: 'show',
              icon: Icons.qr_code_2,
              title: 'Show my QR',
              subtitle: 'Let the other device scan this one.',
              onTap: () => showMyQrSheet(context, app, offerConnect: false),
            ),
            if (_desktop)
              _option(
                key: 'code',
                icon: Icons.dialpad,
                title: 'Type a phone code',
                subtitle: 'Receive from a phone that shows a code under Send to computer with a code.',
                onTap: _phoneCode,
              ),
            _option(
              key: 'address',
              icon: Icons.lan_outlined,
              title: 'Add by address',
              subtitle: 'Type the IP address and port shown in My QR.',
              onTap: _address,
            ),
          ],
        ),
      );
    },
  );

  Widget _option({
    required String key,
    required IconData icon,
    required String title,
    required String subtitle,
    required Future<void> Function() onTap,
  }) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
    leading: Icon(icon, color: context.palette.accent),
    title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: Text(subtitle, style: TextStyle(color: context.palette.muted)),
    trailing: _busy == key
        ? const SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : null,
    onTap: _busy != null ? null : () => _run(key, onTap),
  );
}
