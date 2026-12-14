import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../core/pickup.dart';
import '../core/receiver.dart';
import '../core/sender.dart';
import 'connect_device.dart';
import 'device_qr.dart';
import 'incoming_requests.dart' show myQrRouteName;
import 'pickup.dart';
import 'theme.dart';
import 'network_check.dart';

/// A phone connection started from "Receive from a phone". [withQr] is true
/// when the phone scanned this computer's receive QR, so no code check is
/// needed.
typedef PhoneConnection = ({bool withQr, String code});

/// The phone connection in progress, if any.
final phoneConnection = ValueNotifier<PhoneConnection?>(null);

bool get acceptsPhonePickup =>
    Platform.isWindows || Platform.isMacOS || Platform.isLinux;

/// Shows this device's pairing QR, name and address, the Receive switch,
/// "Receive from a phone" and (on Windows) network settings.
Future<void> showMyQrSheet(
  BuildContext context,
  AppState app, {
  bool offerConnect = true,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  backgroundColor: context.palette.panel,
  constraints: const BoxConstraints(maxWidth: 560),
  routeSettings: const RouteSettings(name: myQrRouteName),
  builder: (_) => MyQrSheet(app: app, offerConnect: offerConnect),
);

/// Receives from a phone, by this computer's receive QR ([useQr]) or by the
/// code the phone shows. Completes when the transfer ends.
Future<void> receiveFromPhone(
  BuildContext context,
  AppState app, {
  required bool useQr,
}) async {
  if (phoneConnection.value != null) {
    throw const TransferException('Datadash is already connected to a phone.');
  }
  PickupQr? ticket;
  PickupCode? phone;
  if (useQr) {
    final created = ticket = PickupQr.create(app.name, app.identity);
    final dismissed = Completer<void>();
    try {
      phone = await showReceiveQr(
        context,
        created,
        app.findPickup(created, dismissed.future),
      );
    } finally {
      dismissed.complete();
    }
  } else {
    phone = await enterPickupCode(context);
  }
  if (phone == null) return;
  phoneConnection.value = (withQr: ticket != null, code: app.verificationCode);
  try {
    await app.receiveByCode(phone, qr: ticket);
  } finally {
    phoneConnection.value = null;
  }
}

class MyQrSheet extends StatefulWidget {
  const MyQrSheet({super.key, required this.app, this.offerConnect = true});

  final AppState app;

  /// Shows "Connect a device" (off when opened from that sheet).
  final bool offerConnect;

  @override
  State<MyQrSheet> createState() => _MyQrSheetState();
}

class _MyQrSheetState extends State<MyQrSheet> {
  AppState get app => widget.app;
  Timer? _refresh;
  bool _switching = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _keepFresh();
    // Pairing QRs expire after two minutes; replace them while visible.
    _refresh = Timer.periodic(const Duration(seconds: 5), (_) => _keepFresh());
  }

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
  }

  void _keepFresh() {
    if (!mounted || !app.listening || app.local == null) return;
    final qr = app.qr;
    final soon = DateTime.now().add(const Duration(seconds: 10));
    if (qr == null || qr.expires.isBefore(soon)) app.refreshQr();
  }

  Future<void> _run(Future<void> Function() work) async {
    try {
      setState(() => _error = null);
      await work();
    } catch (error) {
      if (mounted) setState(() => _error = userError(error));
    }
  }

  Future<void> _setReceive(bool value) async {
    if (_switching) return;
    setState(() => _switching = true);
    try {
      await _run(() => app.receive(value));
      _keepFresh();
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([app, phoneConnection]),
    builder: (context, _) {
      final peer = app.local;
      final invite = app.qr;
      final phone = phoneConnection.value;
      final address = peer == null ? null : '${peer.host}:${peer.port}';
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'My QR',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                StatusBadge(
                  phone != null
                      ? 'Connected to phone'
                      : app.listening
                      ? 'Receive on'
                      : 'Receive off',
                  color: app.listening || phone != null
                      ? context.palette.teal
                      : context.palette.muted,
                  icon: app.listening ? Icons.wifi : Icons.wifi_off,
                ),
              ],
            ),
            const SizedBox(height: 16),
            Center(
              child: invite != null && peer != null
                  ? DeviceQr(
                      data: invite.value,
                      size: 220,
                      semanticLabel: 'Pairing QR code for ${app.name}',
                    )
                  : Container(
                      width: 220,
                      height: 220,
                      decoration: BoxDecoration(
                        border: Border.all(color: context.palette.line),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      alignment: Alignment.center,
                      padding: const EdgeInsets.all(20),
                      child: Text(
                        !app.listening
                            ? 'Turn on Receive to show your QR.'
                            : peer == null
                            ? 'Join Wi-Fi or Ethernet to show your QR.'
                            : 'Making a new QR…',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: context.palette.muted),
                      ),
                    ),
            ),
            const SizedBox(height: 12),
            Tooltip(
              message: app.name,
              child: Text(
                app.name,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 17,
                ),
              ),
            ),
            if (address != null) ...[
              const SizedBox(height: 2),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: SelectableText(
                      address,
                      maxLines: 1,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: context.palette.teal),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Copy address',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.copy_outlined, size: 18),
                    onPressed: () =>
                        Clipboard.setData(ClipboardData(text: address)),
                  ),
                ],
              ),
              Text(
                'Code ${peer!.code}',
                textAlign: TextAlign.center,
                style: TextStyle(color: context.palette.muted),
              ),
              if (app.addresses.length > 1) ...[
                const SizedBox(height: 6),
                DropdownButton<int>(
                  value: app.addressIndex,
                  isExpanded: true,
                  items: [
                    for (var i = 0; i < app.addresses.length; i++)
                      DropdownMenuItem(
                        value: i,
                        child: Text(
                          '${app.addresses[i]} · ${app.addressInterfaces[app.addresses[i]]}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) => app.refreshQr(index: value),
                ),
              ],
              const SizedBox(height: 8),
              Text(
                'On the other device, choose Add device on Send and scan this QR.',
                textAlign: TextAlign.center,
                style: TextStyle(color: context.palette.muted),
              ),
            ],
            if (_error case final error?) ...[
              const SizedBox(height: 10),
              Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 12),
            const Divider(),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Receive'),
              subtitle: const Text(
                'Nearby devices can ask to send to this device. Stays on after restarts.',
              ),
              value: app.listening,
              onChanged: _switching ? null : _setReceive,
            ),
            if (acceptsPhonePickup) ...[
              const Divider(),
              const SizedBox(height: 8),
              const SectionTitle('Receive from a phone'),
              const SizedBox(height: 6),
              Text(
                phone == null
                    ? 'Works on Wi-Fi that lets devices reach each other, without an administrator prompt.'
                    : phone.withQr
                    ? 'The phone verified this computer. Accept the transfer when it arrives.'
                    : 'Check that the phone shows this code, then tap Codes match there.',
                style: TextStyle(color: context.palette.muted),
              ),
              if (phone != null && !phone.withQr) ...[
                const SizedBox(height: 6),
                SelectableText(
                  phone.code,
                  style: TextStyle(
                    color: context.palette.teal,
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
              if (phone == null) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: () => _run(
                        () => receiveFromPhone(context, app, useQr: true),
                      ),
                      icon: const Icon(Icons.qr_code),
                      label: const Text('Show receive QR'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _run(
                        () => receiveFromPhone(context, app, useQr: false),
                      ),
                      icon: const Icon(Icons.dialpad),
                      label: const Text('Enter phone code'),
                    ),
                  ],
                ),
              ],
            ],
            if (widget.offerConnect) ...[
              const SizedBox(height: 12),
              const Divider(),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.add_link, color: context.palette.accent),
                title: const Text('Connect a device'),
                subtitle: const Text(
                  'Scan another device, type a code or add an address.',
                ),
                onTap: () => _run(() async {
                  final saved = await showConnectDeviceSheet(context, app);
                  if (saved != null && context.mounted) {
                    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                      SnackBar(content: Text('${saved.name} is saved.')),
                    );
                  }
                }),
              ),
            ],
            if (Platform.isWindows) ...[
              const Divider(),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('Windows network settings'),
                subtitle: const Text(
                  'If other devices cannot find this PC, check the network and firewall.',
                ),
                children: [NetworkCheckCard(app: widget.app)],
              ),
            ],
          ],
        ),
      );
    },
  );
}
