import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:nsd/nsd.dart' as nsd;
import 'package:path/path.dart' as p;

import '../app_state.dart';
import '../core/models.dart';
import '../core/pickup.dart';
import '../core/receiver.dart';
import '../core/sender.dart';
import 'chat.dart';
import 'clipboard_text.dart';
import 'connect_device.dart';
import 'desktop_dock.dart';
import 'device.dart';
import 'glass.dart';
import 'collection.dart';
import 'incoming_requests.dart';
import 'mobile_transfer_status.dart';
import 'my_qr_sheet.dart';
import 'network_check.dart';
import 'notifications.dart';
import 'pairing.dart';
import 'pickup.dart';
import 'theme.dart';
import 'send_controls.dart';
import 'transfers.dart';
import 'transfer_dock.dart';

// Preserve picker order. Avoid scanning the entire draft for each new path.
void appendDraftPaths(List<String> draft, Iterable<String> paths) {
  final known = draft.toSet();
  for (final path in paths) {
    if (known.add(path)) draft.add(path);
  }
}

class Home extends StatefulWidget {
  const Home({super.key, required this.state, this.tv = false});
  final bool tv;

  final AppState state;

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
  AppState get app => widget.state;
  final items = <String>[];
  final scanPeers = <String, Peer>{};
  Peer? recipient;
  bool working = false;
  bool dragging = false;
  bool preparingFiles = false;
  DesktopDock? _desktopDock;
  MobileTransferStatus? _mobileStatus;
  bool _dockUpdateScheduled = false;
  bool _mobileDropHover = false;
  final _pendingMobileDrops = <String>[];
  Timer? _queueTimer;
  int page = 0;
  Peer? _viewedDevice;
  String? _transferDevice;

  bool get sendingPhone => Platform.isAndroid || Platform.isIOS;
  bool get receivesNativeShares =>
      sendingPhone || DesktopDock.supported || Platform.isLinux;
  bool get hasDraft => items.isNotEmpty;

  static const _wordmark = Row(
    children: [
      BrandMark(size: 31),
      SizedBox(width: 10),
      Flexible(
        child: Text(
          'Bytween',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 19,
            fontWeight: FontWeight.w700,
            letterSpacing: -.8,
          ),
        ),
      ),
    ],
  );

  static const nav = [
    (Icons.send_outlined, 'Send'),
    (Icons.swap_vert_rounded, 'Transfers'),
    (Icons.settings_outlined, 'Settings'),
    (Icons.forum_outlined, 'Chats'),
  ];
  static const sendPageIndex = 0;
  static const transfersPageIndex = 1;
  static const chatsPageIndex = 3;

  void _openChat(Peer peer) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (route) => DirectChat(
          app: app,
          peer: peer,
          transfers: () {
            Navigator.of(route).pop();
            _navigate(transfersPageIndex, transferDevice: peer.pin);
          },
        ),
      ),
    );
  }

  StreamSubscription<String>? _shellNavigation;
  bool _openingSheet = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final life = WidgetsBinding.instance.lifecycleState;
    app.chat.foreground(life == null || life == AppLifecycleState.resumed);
    unawaited(runNetworkSelfCheck(context, app)); // v3 winreach
    if (DesktopDock.supported) {
      _desktopDock = DesktopDock(
        onDrop: (paths) => action(() async {
          if (working) {
            throw const TransferException(
              'Wait for the current file selection.',
            );
          }
          setState(() {
            page = 0;
            _viewedDevice = null;
          });
          await drop(paths);
        }),
        onDraft: () => setState(() {
          page = 0;
          _viewedDevice = null;
        }),
        onTransfers: () => _navigate(transfersPageIndex),
      )..start();
    }
    if (sendingPhone) {
      final status = _mobileStatus = MobileTransferStatus(app);
      app.addListener(status.update);
      platformFiles
          .invokeMethod<void>('configureMobileDrop', app.journal.imports.path)
          .ignore();
      status.update();
    }
    if (receivesNativeShares) {
      platformFiles.setMethodCallHandler((call) async {
        if (!mounted) return;
        if (call.method == 'shareAvailable') {
          _checkShare();
        }
        if (call.method == 'mobileDropHover') {
          setState(() => _mobileDropHover = call.arguments == true);
        }
        if (call.method == 'mobileDropFiles') {
          _pendingMobileDrops.addAll(List<String>.from(call.arguments as List));
          _applyMobileDrops();
        }
        if (call.method == 'mobileDropError') {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(call.arguments as String)));
        }
        if (call.method == 'openTransfers') {
          _navigate(transfersPageIndex);
        }
        if (call.method == 'pauseActiveTransfers') {
          await action(app.pauseActiveTransfers);
        }
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => _checkShare());
    }
    unawaited(app.discover());
    app.transferProgress.addListener(_updateDesktopProgress);
    app.addListener(_scheduleQueue);
    _scheduleQueue();
    // Receive is on by default and survives restarts and network changes.
    app.startAutoReceive();
    _shellNavigation = shellNavigation.stream.listen((route) {
      if (mounted && route == shellOpenTransfers) {
        // Show Transfers itself: close My QR and pushed pages (such as
        // viewers) on top of Home, but keep a dialog the user is answering.
        Navigator.of(context).popUntil(closesForShellNavigation);
        _navigate(transfersPageIndex);
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_shellNavigation?.cancel());
    app.transferProgress.removeListener(_updateDesktopProgress);
    app.removeListener(_scheduleQueue);
    _queueTimer?.cancel();
    _desktopDock?.dispose();
    if (receivesNativeShares) platformFiles.setMethodCallHandler(null);
    if (_mobileStatus case final status?) {
      platformFiles.invokeMethod<void>('configureMobileDrop').ignore();
      app.removeListener(status.update);
      status.dispose();
    }
    super.dispose();
  }

  final _askedAboutFiles = <String>{};
  bool _choosingFiles = false;

  void _askAboutCancelledFiles() {
    if (!mounted || _choosingFiles) return;
    final job = app.receiver.jobs.values
        .where(
          (j) =>
              !j.chat &&
              j.fileChoicePending &&
              !_askedAboutFiles.contains(j.id),
        )
        .firstOrNull;
    if (job == null) return;
    _choosingFiles = true;
    _askedAboutFiles.add(job.id);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        if (!mounted || !job.fileChoicePending) return;
        final keep = await confirmTransferCancellation(context, job);
        if (keep != null && mounted && job.fileChoicePending) {
          await action(() => app.cancel(job, keepCompleted: keep));
        }
      } finally {
        _choosingFiles = false;
        if (mounted) _askAboutCancelledFiles();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _scheduleQueue() {
    _askAboutCancelledFiles();
    if (app.jobs.any((job) => job.state == JobState.queued)) {
      _queueTimer ??= Timer.periodic(const Duration(seconds: 5), (_) {
        unawaited(action(app.drainQueue));
      });
    } else {
      _queueTimer?.cancel();
      _queueTimer = null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    app.chat.foreground(state == AppLifecycleState.resumed);
    if (state == AppLifecycleState.resumed) {
      unawaited(action(app.refreshNetwork));
      unawaited(app.checkReceive());
      _mobileStatus?.update();
      if (receivesNativeShares) _checkShare();
    }
  }

  bool _checkingShare = false;
  bool _sharePending = false;

  void _checkShare() {
    _sharePending = true;
    if (!mounted || working || _checkingShare) return;
    _sharePending = false;
    _checkingShare = true;
    unawaited(
      action(() async {
        try {
          final shared = await app.takeSharedItems(
            onText: (text) => addText(initial: text),
          );
          if (shared == null || !mounted) return;
          if (shared.isEmpty) return;
          final paths = await app.stageMac(shared);
          if (!mounted) return;
          setState(() {
            page = 0;
            _viewedDevice = null;
            if (paths.isNotEmpty) {
              appendDraftPaths(items, paths);
            }
          });
        } on MissingPluginException {
          // Running without the native file channel, such as in widget tests.
        } finally {
          if (Platform.isMacOS) {
            platformFiles.invokeMethod<void>('releaseSharedItems').ignore();
          }
          _checkingShare = false;
        }
      }),
    );
  }

  void _scheduleDockUpdate() {
    final dock = _desktopDock;
    if (dock == null || _dockUpdateScheduled) return;
    _dockUpdateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _dockUpdateScheduled = false;
      _updateDesktopProgress();
    });
  }

  void _updateDesktopProgress() {
    final dock = _desktopDock;
    if (dock == null || !mounted) return;
    dock.setEnabled(app.desktopDockEnabled);
    final jobs = app.dockJobs;
    dock.update(jobs: jobs, draftCount: items.length);
  }

  void _applyMobileDrops() {
    if (!mounted || working || _pendingMobileDrops.isEmpty) return;
    setState(() {
      page = 0;
      _viewedDevice = null;
      appendDraftPaths(items, _pendingMobileDrops);
      _pendingMobileDrops.clear();
    });
  }

  void _navigate(int index, {String? transferDevice}) {
    if (index == page &&
        _viewedDevice == null &&
        transferDevice == _transferDevice) {
      return;
    }
    setState(() {
      page = index;
      _viewedDevice = null;
      _transferDevice = transferDevice;
    });
  }

  Future<void> action(Future<void> Function() work) async {
    try {
      await work();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(userError(error))));
    } finally {
      if (_sharePending && !_checkingShare && !working) _checkShare();
      _applyMobileDrops();
    }
  }

  Future<bool> confirm(String title, String body, String label) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(label),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> selectPeer(
    Peer value, {
    bool useDiscoveredAddresses = false,
  }) async {
    final Peer? peer;
    try {
      peer = await pairPeer(
        context,
        app,
        value,
        useDiscoveredAddresses: useDiscoveredAddresses,
        save: false,
      );
    } on TransferException catch (error) {
      if (error.status != 503 || !mounted || !sendingPhone || !hasDraft) {
        rethrow;
      }
      final useCode = await confirm(
        'Could not reach ${value.name}',
        'On the computer, open My QR and choose Show receive QR. You can also connect with a phone code.',
        'Use a code',
      );
      if (useCode) await sendByCode();
      return;
    }
    if (peer case final selected? when mounted) {
      setState(() {
        scanPeers[selected.pin] = selected;
        recipient = selected;
      });
    }
  }

  /// Opens the shared pairing flow and selects the device it saves.
  Future<void> addDevice() async {
    if (_openingSheet) return;
    _openingSheet = true;
    try {
      final peer = await showConnectDeviceSheet(context, app, tv: widget.tv);
      if (peer == null || !mounted) return;
      setState(() {
        scanPeers[peer.pin] = peer;
        recipient = peer;
      });
    } finally {
      _openingSheet = false;
    }
  }

  Future<void> openMyQr() async {
    if (_openingSheet) return;
    _openingSheet = true;
    try {
      await showMyQrSheet(context, app);
    } finally {
      _openingSheet = false;
    }
  }

  Future<void> addText({String initial = '', bool paste = false}) async {
    if (!mounted || working) return;
    setState(() => working = true);
    try {
      final text = await composeClipboardText(
        context,
        initial: initial,
        paste: paste,
      );
      if (!mounted || text == null) return;
      final path = await stageClipboardText(app.journal, text);
      if (!mounted) {
        await app.removeUnusedImport(path);
        return;
      }
      setState(() {
        page = sendPageIndex;
        _viewedDevice = null;
        items.add(path);
      });
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> choose({required bool folder}) async {
    if (working) return;
    setState(() {
      working = true;
      preparingFiles = true;
    });
    try {
      final List<String> paths;
      if (app.supportsNativeImport) {
        paths = await app.importMobile(folder: folder);
      } else if (folder) {
        final chosen = await getDirectoryPath();
        paths = chosen == null ? [] : await app.stageMac([chosen]);
      } else {
        paths = await app.stageMac(
          (await openFiles()).map((file) => file.path).toList(),
        );
      }
      if (mounted) {
        setState(() => appendDraftPaths(items, paths));
      }
    } finally {
      if (mounted) {
        setState(() {
          working = false;
          preparingFiles = false;
        });
      }
    }
  }

  Future<void> drop(List<String> paths) async {
    if (working) return;
    setState(() {
      working = true;
      preparingFiles = true;
    });
    try {
      final staged = await app.stageMac(paths);
      if (mounted) {
        setState(() => appendDraftPaths(items, staged));
      }
    } finally {
      if (mounted) {
        setState(() {
          working = false;
          preparingFiles = false;
        });
      }
    }
  }

  Future<void> start({bool queued = false}) async {
    final peer = recipient;
    if (peer == null || !hasDraft || working) return;
    setState(() => working = true);
    try {
      final job = await app.createJob(
        peer,
        List.of(items),
        true,
        queued: queued,
      );
      if (!mounted) return;
      setState(() {
        items.clear();
        _visibleItems = 5;
        if (peer.invite != null) {
          final remembered = Peer(peer.name, peer.host, peer.port, peer.pin);
          scanPeers[peer.pin] = remembered;
          recipient = remembered;
        }
        page = transfersPageIndex;
        _transferDevice = peer.pin;
      });
      unawaited(
        action(queued ? app.drainQueue : () => app.run(job, endpoint: peer)),
      );
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> sendByCode([Job? resume, PickupQr? qr]) async {
    if (working || (resume == null && !hasDraft)) return;
    setState(() => working = true);
    PickupInvitation? invitation;
    Future<nsd.Registration>? announcement;
    SecureSocket? socket;
    try {
      invitation = await app.makePickupCode(qr: qr);
      if (qr != null) {
        announcement = app.advertisePickup(invitation);
        announcement.ignore();
      }
      if (!mounted) return;
      final peer = await approvePickup(context, invitation);
      if (peer == null || !mounted) return;
      if (resume != null && resume.peer.pin != peer.pin) {
        throw const TransferException(
          'Use the same computer to resume this transfer.',
        );
      }
      socket = await invitation.accept(peer);
      final job =
          resume ??
          (await app.createJob(
            peer,
            List.of(items),
            true,
            receiverConnects: true,
          ));
      if (!mounted) return;
      setState(() {
        if (resume == null) {
          items.clear();
          _visibleItems = 5;
        }
        page = transfersPageIndex;
        _transferDevice = peer.pin;
      });
      await app.run(
        job,
        endpoint: peer,
        connectedSocket: socket,
        connectedInvite: qr?.token,
      );
    } finally {
      announcement?.then<void>(nsd.unregister).ignore();
      socket?.destroy();
      await invitation?.close();
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> scanRecipient() async {
    final value = await scanSendQr(context);
    if (value == null || !mounted) return;
    if (PickupQr.matches(value)) {
      if (!sendingPhone || !hasDraft) {
        throw const TransferException(
          'On your phone, add files or text, then scan the computer’s receive QR.',
        );
      }
      await sendByCode(null, PickupQr.parse(value));
    } else {
      await selectPeer(Peer.parseQr(value));
    }
  }

  Future<void> resumePickup(Job job) async {
    if (widget.tv) return sendByCode(job);
    final scan = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reconnect to the computer'),
        content: const Text(
          'On the computer, open My QR and choose Show receive QR, or use a phone code.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Use phone code'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Scan QR'),
          ),
        ],
      ),
    );
    if (scan == null || !mounted) return;
    if (!scan) {
      await sendByCode(job);
      return;
    }
    final value = await scanReceiveInvitation(context);
    if (value != null && mounted) await sendByCode(job, PickupQr.parse(value));
  }

  Future<void> connectionHelp() async {
    final report = _checkConnection();
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Check connection'),
        content: SizedBox(
          width: 390,
          child: FutureBuilder<String>(
            future: report,
            builder: (context, snapshot) => SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (snapshot.connectionState != ConnectionState.done)
                    const LinearProgressIndicator(),
                  Text(
                    snapshot.data ??
                        (snapshot.hasError
                            ? 'Network information is unavailable.'
                            : 'Checking this device…'),
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    'Open Bytween on both devices and join the same network. If a phone is sending to a computer, open My QR → Show receive QR on the computer and scan the code from the phone.\n\n'
                    'On guest Wi-Fi that separates devices, turn on your phone’s hotspot and join it from the other device. If you use a VPN, enable local network access.',
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          if (recipient case final peer?) // v3 winreach
            UnreachableHelpButton(app: app, peer: peer),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  Future<String> _checkConnection() async {
    await app.refreshAddresses();
    if (app.address == null) {
      return 'Bytween found no local IPv4 address. Join Wi-Fi or connect Ethernet. On Apple devices, allow Local Network access for Bytween in Settings.';
    }
    final peer = recipient;
    if (peer == null) {
      return 'This device is on ${app.address}. Select a nearby or saved device to check its connection.';
    }
    try {
      await app.connect(peer, useDiscoveredAddresses: true);
      return '${peer.name} is reachable and its identity matches.';
    } on TransferException catch (error) {
      if (error.status == 403) {
        return '${peer.name} has a different identity. Pair again with a QR from that device.';
      }
      return 'No connection to ${peer.name}. Check that Receive is on in My QR on that device and that it uses the same Wi-Fi.';
    } on Exception {
      return 'Bytween could not check ${peer.name}. Try pairing with a fresh QR.';
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([app, phoneConnection]),
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        _scheduleDockUpdate();
        final desktop =
            constraints.maxWidth >= 800 && constraints.maxHeight >= 520;
        final pairing = phoneConnection.value;
        final phoneCode = pairing != null && !pairing.withQr;
        final qr = desktop && !phoneCode ? _myQrButton() : null;
        final horizontal = desktop
            ? (constraints.maxWidth >= 1030 ? 38.0 : 22.0)
            : 16.0;
        final pinFooter =
            desktop &&
            page == sendPageIndex &&
            _viewedDevice == null &&
            !phoneCode &&
            constraints.maxHeight >= 590 &&
            MediaQuery.textScalerOf(context).scale(14) <= 17 &&
            MediaQuery.viewInsetsOf(context).bottom == 0;
        final content = SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1030),
              child: CustomScrollView(
                key: PageStorageKey((
                  page,
                  _viewedDevice?.pin,
                  _transferDevice,
                )),
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.symmetric(
                      horizontal: horizontal,
                      vertical: desktop
                          ? (_viewedDevice == null && !phoneCode
                                ? (constraints.maxHeight > 775 ? 30 : 14)
                                : 4)
                          : 12,
                    ),
                    sliver: SliverMainAxisGroup(
                      slivers: [
                        SliverList.list(
                          children: [
                            if (!widget.tv &&
                                sendingPhone &&
                                (_mobileDropHover ||
                                    constraints.maxWidth >= 600)) ...[
                              AnimatedContainer(
                                duration:
                                    MediaQuery.disableAnimationsOf(context)
                                    ? Duration.zero
                                    : const Duration(milliseconds: 200),
                                curve: Curves.easeOutCubic,
                                decoration: BoxDecoration(
                                  color: _mobileDropHover
                                      ? context.palette.accent.withValues(
                                          alpha: .14,
                                        )
                                      : context.palette.panel,
                                  border: Border.all(
                                    color: _mobileDropHover
                                        ? context.palette.accent
                                        : Colors.white12,
                                  ),
                                  borderRadius: BorderRadius.circular(18),
                                ),
                                child: ListTile(
                                  leading: Icon(
                                    Icons.move_to_inbox_outlined,
                                    color: context.palette.accent,
                                  ),
                                  title: Text(
                                    _mobileDropHover
                                        ? 'Drop to add to your draft'
                                        : items.isEmpty
                                        ? 'Drop files or folders'
                                        : '${items.length} ready to send',
                                  ),
                                  trailing: const Icon(Icons.chevron_right),
                                  onTap: () => setState(() {
                                    page = sendPageIndex;
                                    _viewedDevice = null;
                                  }),
                                ),
                              ),
                              const SizedBox(height: 16),
                            ],
                          ],
                        ),
                        if (page == transfersPageIndex)
                          TransfersPage(
                            tv: widget.tv,
                            key: ValueKey(_transferDevice),
                            app: app,
                            action: action,
                            confirm: confirm,
                            resumeByCode: (job) =>
                                action(() => resumePickup(job)),
                            initialDevice: _transferDevice,
                            headerAction: qr,
                          )
                        else
                          SliverToBoxAdapter(
                            child: switch (page) {
                              sendPageIndex when _viewedDevice != null =>
                                DevicePage(
                                  key: ValueKey(_viewedDevice!.pin),
                                  app: app,
                                  peer: _viewedDevice!,
                                  onBack: () => _navigate(sendPageIndex),
                                  onSend: (peer) {
                                    setState(() => recipient = peer);
                                    _navigate(sendPageIndex);
                                  },
                                  onTransfers: (pin) => _navigate(
                                    transfersPageIndex,
                                    transferDevice: pin,
                                  ),
                                  onQr: sendingPhone && !widget.tv
                                      ? scanRecipient
                                      : acceptsPhonePickup
                                      ? () => receiveFromPhone(
                                          context,
                                          app,
                                          useQr: true,
                                        )
                                      : null,
                                  hasDraft: hasDraft,
                                  confirm: confirm,
                                ),
                              sendPageIndex => sendPage(desktop, qr, pinFooter),
                              chatsPageIndex => Chats(
                                app: app,
                                open: _openChat,
                              ),
                              _ => settingsPage(qr),
                            },
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        final scaffold = GlassBackdrop(
          child: Scaffold(
            backgroundColor: Colors.transparent,
            appBar: desktop
                ? null
                : AppBar(
                    title: _wordmark,
                    titleSpacing: 18,
                    toolbarHeight: 56,
                    // A transparent app bar cannot infer the backdrop's brightness.
                    systemOverlayStyle:
                        Theme.of(context).brightness == Brightness.light
                        ? SystemUiOverlayStyle.dark
                        : SystemUiOverlayStyle.light,
                    backgroundColor: Colors.transparent,
                    scrolledUnderElevation: 0,
                    actions: [
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: _myQrButton(compact: true),
                      ),
                    ],
                  ),
            body: Stack(
              children: [
                desktop
                    ? Row(
                        children: [
                          RepaintBoundary(child: sidebar()),
                          const SizedBox(width: 1),
                          Expanded(
                            child: Column(
                              children: [
                                if (_viewedDevice != null || phoneCode)
                                  _topBar(),
                                Expanded(child: content),
                                if (pinFooter)
                                  SafeArea(
                                    top: false,
                                    child: ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxWidth: 1030,
                                      ),
                                      child: Padding(
                                        padding: EdgeInsets.fromLTRB(
                                          horizontal,
                                          0,
                                          horizontal,
                                          14,
                                        ),
                                        child: _sendFooter(desktop),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      )
                    : content,
                // The unfiltered Transfers page already has the live controls.
                // A second floating panel covers the last row on short screens.
                if (_desktopDock == null &&
                    (page != transfersPageIndex || _transferDevice != null))
                  if (app.dockJobs case final jobs when jobs.isNotEmpty)
                    ListenableBuilder(
                      listenable: app.transferProgress,
                      builder: (_, _) => TransferDock(
                        jobs: jobs,
                        onOpen: () => _navigate(transfersPageIndex),
                      ),
                    ),
              ],
            ),
            bottomNavigationBar: desktop
                ? null
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (page == sendPageIndex &&
                          _viewedDevice == null &&
                          hasDraft &&
                          recipient != null &&
                          MediaQuery.viewInsetsOf(context).bottom == 0)
                        Material(
                          color: context.palette.panel,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                            child: SizedBox(
                              width: double.infinity,
                              child: _primarySend(),
                            ),
                          ),
                        ),
                      NavigationBar(
                        backgroundColor: context.palette.panel.withValues(
                          alpha: MediaQuery.highContrastOf(context) ? 1 : .84,
                        ),
                        animationDuration: responseTime(context, 125),
                        selectedIndex: page.clamp(0, nav.length - 1),
                        onDestinationSelected: _navigate,
                        destinations: [
                          for (final item in nav)
                            NavigationDestination(
                              icon: item == nav[chatsPageIndex]
                                  ? ChatBadge(app, Icon(item.$1))
                                  : Icon(item.$1),
                              label: item.$2,
                            ),
                        ],
                      ),
                    ],
                  ),
          ),
        );
        return CallbackShortcuts(
          bindings: {
            for (var i = 0; i < nav.length; i++) ...{
              SingleActivator(
                LogicalKeyboardKey(LogicalKeyboardKey.digit1.keyId + i),
                meta: Platform.isMacOS,
                control: !Platform.isMacOS,
              ): () =>
                  _navigate(i),
            },
            SingleActivator(
              LogicalKeyboardKey.keyR,
              meta: Platform.isMacOS,
              control: !Platform.isMacOS,
              shift: true,
            ): () =>
                unawaited(openMyQr()),
          },
          child: Focus(
            autofocus: !widget.tv,
            skipTraversal: widget.tv,
            child: widget.tv
                ? SafeArea(minimum: const EdgeInsets.all(18), child: scaffold)
                : scaffold,
          ),
        );
      },
    ),
  );

  /// "My QR": this device's QR, name, address and Receive switch.
  Widget _myQrButton({bool compact = false}) {
    final on = app.listening;
    final label = on ? 'Receive is on' : 'Receive is off';
    return Tooltip(
      message: '$label · Show this device’s QR, name and address',
      child: compact
          ? TextButton.icon(
              onPressed: () => unawaited(openMyQr()),
              icon: Badge(
                isLabelVisible: on && compact,
                backgroundColor: context.palette.teal,
                smallSize: 7,
                child: const Icon(Icons.qr_code_2, size: 22),
              ),
              label: const Text('My QR'),
            )
          : OutlinedButton.icon(
              onPressed: () => unawaited(openMyQr()),
              icon: Badge(
                isLabelVisible: on && compact,
                backgroundColor: context.palette.teal,
                smallSize: 7,
                child: const Icon(Icons.qr_code_2, size: 20),
              ),
              label: const Text('My QR'),
            ),
    );
  }

  Widget _topBar() {
    final phone = phoneConnection.value;
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(36, 14, 24, 0),
        child: Row(
          children: [
            const Spacer(),
            if (phone != null && !phone.withQr) ...[
              Flexible(
                child: Tooltip(
                  message: 'Check that the phone shows this code',
                  child: StatusBadge(
                    'Phone code ${phone.code}',
                    color: context.palette.teal,
                    icon: Icons.smartphone,
                  ),
                ),
              ),
              const SizedBox(width: 12),
            ],
            _myQrButton(),
          ],
        ),
      ),
    );
  }

  Widget sidebar() {
    final c = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: MediaQuery.highContrastOf(context)
          ? c.panel
          : dark
          ? context.palette.ink.withValues(alpha: .48)
          : const Color(0x4cffffff),
      shape: Border(
        right: BorderSide(
          color: dark ? const Color(0x23ffffff) : const Color(0xaaffffff),
        ),
      ),
      child: SafeArea(
        child: SizedBox(
          width: MediaQuery.sizeOf(context).width >= 1030 ? 218 : 180,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              12,
              MediaQuery.sizeOf(context).height > 775 ? 38 : 22,
              12,
              12,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Padding(
                  padding: EdgeInsets.only(left: 10, bottom: 32),
                  child: _wordmark,
                ),
                Expanded(
                  child: SingleChildScrollView(
                    child: Column(
                      children: [
                        for (var i = 0; i < nav.length; i++)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Semantics(
                              selected: i == page,
                              button: true,
                              child: AnimatedContainer(
                                duration: responseTime(context, 115),
                                curve: Curves.easeOutCubic,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(11),
                                  color: i == page
                                      ? c.accent.withValues(
                                          alpha: dark ? .21 : .105,
                                        )
                                      : Colors.transparent,
                                ),
                                child: Material(
                                  color: Colors.transparent,
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(11),
                                    autofocus: widget.tv && i == 0,
                                    focusColor: c.accent.withValues(alpha: .42),
                                    onTap: () => _navigate(i),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 12,
                                      ),
                                      child: Row(
                                        children: [
                                          if (i == chatsPageIndex)
                                            ChatBadge(
                                              app,
                                              Icon(
                                                nav[i].$1,
                                                color: i == page
                                                    ? c.accent
                                                    : c.muted,
                                                size: 20,
                                              ),
                                            )
                                          else
                                            Icon(
                                              nav[i].$1,
                                              color: i == page
                                                  ? c.accent
                                                  : c.muted,
                                              size: 20,
                                            ),
                                          const SizedBox(width: 11),
                                          Expanded(
                                            child: Text(
                                              nav[i].$2,
                                              style: TextStyle(
                                                color: i == page
                                                    ? c.accent
                                                    : c.text,
                                                fontSize: 14,
                                                fontWeight: FontWeight.w600,
                                                letterSpacing: -.25,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const Divider(),
                const SizedBox(height: 10),
                InkWell(
                  onTap: () => unawaited(openMyQr()),
                  borderRadius: BorderRadius.circular(11),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
                    child: Row(
                      children: [
                        Icon(
                          Platform.isMacOS
                              ? Icons.laptop_mac_rounded
                              : Icons.computer_rounded,
                          size: 25,
                          color: c.muted,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Tooltip(
                                message: app.name,
                                child: Text(
                                  app.name,
                                  semanticsLabel: 'This device: ${app.name}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 3),
                              Row(
                                children: [
                                  Icon(
                                    Icons.circle,
                                    size: 7,
                                    color: app.listening ? c.teal : c.muted,
                                  ),
                                  const SizedBox(width: 5),
                                  Expanded(
                                    child: Text(
                                      app.listening
                                          ? 'Available to receive'
                                          : 'Receive is off',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: c.muted,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget sendPage(bool desktop, Widget? qr, bool pinFooter) {
    final size = MediaQuery.sizeOf(context);
    final short = size.height < 705 || size.width < 600;
    final c = context.palette;
    final supportsDrop =
        Platform.isMacOS || Platform.isWindows || Platform.isLinux;
    final compact = items.isNotEmpty;
    final addFiles = working ? null : () => action(() => choose(folder: false));
    final addFolder = working ? null : () => action(() => choose(folder: true));
    final spacious = desktop && size.height > 775;
    final gap = spacious ? 24.0 : 16.0;
    final title = Text(
      widget.tv ? app.name : 'Send files',
      style: Theme.of(context).textTheme.headlineLarge,
    );
    final pickers = Wrap(
      alignment: WrapAlignment.center,
      runSpacing: 5,
      spacing: 9,
      children: [
        if (widget.tv &&
            app.receiver.jobs.values.any(
              (j) => j.incoming && j.state == JobState.complete,
            ))
          OutlinedButton.icon(
            icon: const Icon(Icons.inbox_outlined),
            label: const Text('From inbox'),
            onPressed: working
                ? null
                : () => action(() async {
                    final batches =
                        app.receiver.jobs.values
                            .where(
                              (j) => j.incoming && j.state == JobState.complete,
                            )
                            .toList()
                          ..sort((a, b) => b.created.compareTo(a.created));
                    final batch = await showDialog<Job>(
                      context: context,
                      builder: (context) => Dialog(
                        child: SizedBox(
                          width: 480,
                          height: 420,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Padding(
                                padding: const EdgeInsets.all(20),
                                child: Text(
                                  'Send a received batch',
                                  style: Theme.of(context).textTheme.titleLarge,
                                ),
                              ),
                              Expanded(
                                child: ListView.builder(
                                  itemCount: batches.length,
                                  itemBuilder: (context, index) {
                                    final job = batches[index];
                                    return ListTile(
                                      autofocus: index == 0,
                                      title: Text(
                                        job.title,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      subtitle: Text(
                                        'From ${job.peer.name}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      onTap: () => Navigator.pop(context, job),
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                    if (batch == null || !mounted) return;
                    final dir = app.journal.destination(batch);
                    final paths = await dir
                        .list(followLinks: false)
                        .map((f) => f.path)
                        .toList();
                    if (mounted) {
                      setState(() => appendDraftPaths(items, paths));
                    }
                  }),
          ),
        FilledButton.icon(
          onPressed: addFiles,
          icon: const Icon(Icons.add_rounded),
          label: const Text('Add files'),
        ),
        OutlinedButton.icon(
          onPressed: addFolder,
          icon: const Icon(Icons.create_new_folder_outlined),
          label: const Text('Add folder'),
        ),
        if (!widget.tv)
          OutlinedButton.icon(
            icon: const Icon(Icons.content_paste_outlined),
            label: const Text('Paste text'),
            onPressed: working
                ? null
                : () => action(() => addText(paste: true)),
          ),
      ],
    );
    final dropTarget = AnimatedContainer(
      duration: responseTime(context),
      decoration: glassPane(
        context,
        radius: 24,
        raised: true,
        active: dragging,
      ),
      child: compact
          ? Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Column(
                children: [
                  _selection(),
                  const Divider(height: 22),
                  if (dragging)
                    Text(
                      'Drop to add more',
                      style: TextStyle(
                        color: c.accent,
                        fontWeight: FontWeight.w600,
                      ),
                    )
                  else
                    pickers,
                ],
              ),
            )
          : Stack(
              alignment: Alignment.topCenter,
              children: [
                Positioned.fill(
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: DropWaves(
                        c.accent,
                        spacious
                            ? 105
                            : short
                            ? 66
                            : 83,
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    10,
                    spacious
                        ? 29
                        : short
                        ? 10
                        : 16,
                    10,
                    spacious
                        ? 31
                        : short
                        ? 16
                        : 21,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: DropFolder(
                          dragging: dragging,
                          height: spacious
                              ? 152
                              : short
                              ? 98
                              : 124,
                          onPick: addFiles,
                        ),
                      ),
                      SizedBox(height: spacious ? 12 : 6),
                      Text(
                        dragging
                            ? 'Release to add to your draft'
                            : supportsDrop
                            ? 'Drop files or folders here'
                            : 'Choose files or folders',
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontSize: spacious ? 21 : 18,
                          color: dragging ? c.accent : c.text,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      SizedBox(height: spacious ? 18 : 12),
                      pickers,
                    ],
                  ),
                ),
              ],
            ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: title),
            ?qr,
          ],
        ),
        if (widget.tv) ...[
          const SizedBox(height: 10),
          Surface(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Icon(Icons.tv_rounded, color: c.accent),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    app.listening
                        ? 'Ready to receive  ·  ${app.verificationCode}'
                        : 'Receive is off',
                  ),
                ),
                if (!app.listening)
                  FilledButton(
                    onPressed: () => action(() => app.receive(true)),
                    child: const Text('Turn on'),
                  ),
              ],
            ),
          ),
        ],
        if (desktop) const SizedBox(height: 16),
        if (preparingFiles) ...[
          const LinearProgressIndicator(),
          const SizedBox(height: 5),
          const Text('Preparing selected files…'),
        ],
        if (supportsDrop)
          DropTarget(
            onDragEntered: (_) {
              if (!working) setState(() => dragging = true);
            },
            onDragExited: (_) => setState(() => dragging = false),
            onDragDone: (event) {
              setState(() => dragging = false);
              unawaited(
                action(
                  () => drop(event.files.map((file) => file.path).toList()),
                ),
              );
            },
            child: dropTarget,
          )
        else
          dropTarget,
        SizedBox(height: gap),
        _devices(),
        SizedBox(height: spacious ? 18 : 8),
        if (!pinFooter) _sendFooter(desktop),
      ],
    );
  }

  Widget _sendFooter(bool desktop) {
    final c = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(),
        const SizedBox(height: 12),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          runSpacing: 10,
          spacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Tooltip(
              message:
                  'Verify new devices by QR or compare codes on both screens.',
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.lock_outline_rounded, size: 15, color: c.muted),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      'Encrypted transfer',
                      style: TextStyle(color: c.muted, fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
            _sendButton(
              sticky:
                  !desktop &&
                  hasDraft &&
                  recipient != null &&
                  MediaQuery.viewInsetsOf(context).bottom == 0,
            ),
          ],
        ),
      ],
    );
  }

  Widget _devices() {
    final peers = {for (final peer in app.nearby) peer.pin: peer, ...scanPeers};
    final saved = app.savedDevices;
    final nearby = peers.values
        .where((peer) => !app.isDeviceSaved(peer.pin))
        .toList();
    final c = context.palette;
    final add = TextButton.icon(
      icon: const Icon(Icons.add_circle_outline_rounded),
      label: const Text('Add device'),
      onPressed: working ? null : () => action(addDevice),
    );
    final help = IconButton(
      onPressed: () => action(connectionHelp),
      tooltip: 'Check connection',
      icon: Icon(Icons.help_outline_rounded, size: 19, color: c.muted),
    );
    final refresh = IconButton(
      tooltip: 'Refresh discovery',
      icon: Icon(Icons.refresh_rounded, color: c.accent, size: 19),
      onPressed: () => action(() => app.discover(refresh: true)),
    );
    final savedList = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (saved.isNotEmpty) ...[
          LayoutBuilder(
            builder: (context, box) => SectionTitle(
              'Saved devices',
              trailing: box.maxWidth < 307
                  ? IconButton(
                      tooltip: 'Add device',
                      icon: Icon(
                        Icons.add_circle_outline_rounded,
                        color: c.accent,
                        size: 20,
                      ),
                      onPressed: working ? null : () => action(addDevice),
                    )
                  : add,
            ),
          ),
          for (final peer in saved) _savedDeviceTile(peer),
        ],
      ],
    );
    final nearbyList = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionTitle(
          'Nearby devices',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [help, refresh],
          ),
        ),
        if (nearby.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(
              app.discoveryNotice ??
                  (saved.isEmpty
                      ? 'Turn on Receive in My QR on the other device.'
                      : 'No other devices found. Check Receive in My QR.'),
              style: TextStyle(color: c.muted, height: 1.35),
            ),
          ),
        for (final peer in nearby)
          _deviceTile(
            peer,
            peer.host,
            () => selectPeer(
              peer,
              useDiscoveredAddresses: !scanPeers.containsKey(peer.pin),
            ),
          ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            if (saved.isEmpty) return nearbyList;
            if (constraints.maxWidth < 565 ||
                MediaQuery.textScalerOf(context).scale(14) > 17) {
              return Column(
                children: [savedList, const SizedBox(height: 10), nearbyList],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: savedList),
                const SizedBox(width: 24),
                Expanded(child: nearbyList),
              ],
            );
          },
        ),
        if (saved.isEmpty || (sendingPhone && !widget.tv)) ...[
          const SizedBox(height: 5),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 6,
            runSpacing: 4,
            children: [
              if (saved.isEmpty) add,
              if (sendingPhone && !widget.tv)
                TextButton.icon(
                  icon: const Icon(Icons.qr_code_scanner),
                  label: Text(qrUsesImage ? 'Open QR image' : 'Scan QR'),
                  onPressed: working ? null : () => action(scanRecipient),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _savedDeviceTile(Peer peer) {
    final nearby = app.nearbyDevice(peer.pin);
    final endpoint = nearby ?? peer;
    return _deviceTile(
      peer,
      nearby == null ? 'Last seen · ${peer.host}' : 'Nearby · ${nearby.host}',
      () async => setState(() => recipient = endpoint),
      saved: true,
    );
  }

  Widget _deviceTile(
    Peer peer,
    String subtitle,
    Future<void> Function() select, {
    bool saved = false,
  }) {
    final verified = app.verified.contains(peer.pin);
    final selected = recipient?.pin == peer.pin;
    final c = context.palette;
    final os = app.peerPlatforms[peer.pin];
    final symbol = switch (os) {
      'macos' => Icons.laptop_mac_rounded,
      'windows' || 'linux' => Icons.desktop_windows_outlined,
      'android' || 'ios' => Icons.phone_iphone_rounded,
      'tv' || 'androidtv' => Icons.tv_rounded,
      _ => Icons.devices_rounded,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: AnimatedContainer(
        duration: responseTime(context, 155),
        decoration: glassPane(context, radius: 16, active: selected),
        child: Material(
          color: Colors.transparent,
          child: ListTile(
            contentPadding: const EdgeInsets.only(left: 13, right: 6),
            minLeadingWidth: 36,
            horizontalTitleGap: 12,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(15),
            ),
            selected: selected,
            selectedColor: c.text,
            leading: Stack(
              clipBehavior: Clip.none,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: c.accent.withValues(alpha: .10),
                  ),
                  child: Icon(symbol, size: 22, color: c.accent),
                ),
                if (verified)
                  Positioned(
                    bottom: -2,
                    right: -2,
                    child: Tooltip(
                      message: 'Verified',
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: c.panel,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.verified_rounded,
                          color: c.teal,
                          size: 16,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            title: Tooltip(
              message: peer.name,
              waitDuration: const Duration(milliseconds: 400),
              child: Text(
                peer.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                  letterSpacing: -.25,
                ),
              ),
            ),
            subtitle: Tooltip(
              message: subtitle,
              waitDuration: const Duration(milliseconds: 400),
              child: Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: c.muted, fontSize: 13),
              ),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (selected)
                  Icon(Icons.check_circle_rounded, size: 19, color: c.accent),
                if (saved)
                  ChatBadge(
                    app,
                    IconButton(
                      tooltip: 'Chat with ${peer.name}',
                      icon: const Icon(
                        Icons.chat_bubble_outline_rounded,
                        size: 20,
                      ),
                      onPressed: () => _openChat(peer),
                    ),
                    pin: peer.pin,
                  ),
                if (saved)
                  IconButton(
                    tooltip: 'Open ${peer.name} details',
                    icon: const Icon(Icons.chevron_right),
                    onPressed: working
                        ? null
                        : () => setState(() => _viewedDevice = peer),
                  )
                else if (verified)
                  IconButton(
                    tooltip: 'Save ${peer.name}',
                    icon: const Icon(Icons.bookmark_add_outlined, size: 21),
                    onPressed: working
                        ? null
                        : () => action(() async {
                            setState(() => working = true);
                            try {
                              await app.saveDevice(peer);
                            } finally {
                              if (mounted) {
                                setState(() => working = false);
                              }
                            }
                          }),
                  ),
              ],
            ),
            onTap: working
                ? null
                : selected
                ? () => setState(() => recipient = null)
                : () => action(select),
          ),
        ),
      ),
    );
  }

  Widget _sendButton({required bool sticky}) => Wrap(
    alignment: WrapAlignment.end,
    spacing: 8,
    runSpacing: 8,
    children: [
      if (sendingPhone && hasDraft)
        OutlinedButton.icon(
          onPressed: working ? null : () => action(sendByCode),
          icon: const Icon(Icons.laptop_windows),
          label: const Text('Send to computer with a code'),
        ),
      if (hasDraft && app.isDeviceSaved(recipient?.pin ?? ''))
        OutlinedButton.icon(
          onPressed: working ? null : () => action(() => start(queued: true)),
          icon: const Icon(Icons.schedule),
          label: const Text('Queue for later'),
        ),
      if (!sticky) _primarySend(),
    ],
  );
  Widget _primarySend() => FilledButton.icon(
    onPressed: working || recipient == null || !hasDraft
        ? null
        : () => action(start),
    label: Text(
      recipient == null ? 'Send files' : 'Send to ${recipient!.name}',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
    icon: const Icon(Icons.send_outlined),
  );

  Widget _selection() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SectionTitle(
        'Selected items',
        trailing: Text(
          '${items.length}',
          style: TextStyle(color: context.palette.muted),
        ),
      ),
      const SizedBox(height: 10),
      for (final path in items.take(_visibleItems))
        ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: DraftIcon(key: ValueKey(path), path: path),
          title: Tooltip(
            message: path,
            waitDuration: const Duration(milliseconds: 400),
            child: Text(
              p.basename(path),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          trailing: IconButton(
            tooltip: 'Remove ${p.basename(path)}',
            onPressed: working
                ? null
                : () => action(() async {
                    setState(() => items.remove(path));
                    await app.removeUnusedImport(path);
                  }),
            icon: const Icon(Icons.close, size: 18),
          ),
        ),
      if (items.length > _visibleItems)
        TextButton(
          onPressed: () => setState(() => _visibleItems += 20),
          child: Text('Show more (${items.length - _visibleItems} left)'),
        ),
    ],
  );
  int _visibleItems = 5;

  Widget settingsPage(Widget? qr) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      PageTitle('Settings', '', action: qr),
      const SizedBox(height: 18),
      Surface(
        child: LayoutBuilder(
          builder: (context, box) {
            const title = SectionTitle('Appearance');
            final choices = ChoiceStrip<String>(
              value: app.appearance.value,
              options: const [
                ('system', 'System'),
                ('light', 'Light'),
                ('dark', 'Dark'),
              ],
              onChanged: (v) => action(() => app.setAppearance(v)),
            );
            final modes =
                box.maxWidth >= 520 &&
                    MediaQuery.textScalerOf(context).scale(14) <= 17
                ? Row(
                    children: [
                      const Expanded(child: title),
                      SizedBox(width: 300, child: choices),
                    ],
                  )
                : Column(
                    children: [title, const SizedBox(height: 12), choices],
                  );
            return Column(
              children: [
                modes,
                const SizedBox(height: 16),
                const Divider(),
                CollectionPicker(
                  value: app.collection.value,
                  onChanged: (c) => action(() => app.setCollection(c)),
                ),
              ],
            );
          },
        ),
      ),
      const SizedBox(height: 16),
      Surface(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SectionTitle('This device'),
            const SizedBox(height: 9),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Device name'),
              subtitle: Text(
                app.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.edit_outlined),
              onTap: () => action(() async {
                final name = await showDialog<String>(
                  context: context,
                  builder: (_) => _DeviceNameDialog(app.name),
                );
                if (name != null) await app.updateSettings(deviceName: name);
              }),
            ),
            if (_desktopDock != null) ...[
              const Divider(),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Desktop notch (Experimental)'),
                subtitle: const Text(
                  'Show a drop target and transfer progress at the top of your screen. Off by default.',
                ),
                value: app.desktopDockEnabled,
                onChanged: (enabled) =>
                    action(() => app.setDesktopDockEnabled(enabled)),
              ),
            ],
            if (Platform.isAndroid) ...[
              const Divider(),
              ListTile(
                contentPadding: EdgeInsets.zero,

                trailing: const Icon(Icons.open_in_new),
                title: const Text('Transfer notifications'),
                subtitle: const Text(
                  'See active transfers and pause them from Android notifications.',
                ),
                onTap: () => action(() async {
                  await platformFiles.invokeMethod<void>(
                    'openTransferNotificationSettings',
                  );
                }),
              ),
            ],
            const Divider(),
            ListTile(
              contentPadding: EdgeInsets.zero,

              trailing: const Icon(Icons.verified_user_outlined),
              title: const Text('Forget verified devices'),
              subtitle: Text('${app.verified.length} verified on this device'),
              onTap: app.verified.isEmpty
                  ? null
                  : () => action(() async {
                      if (await confirm(
                        'Forget verified devices?',
                        'This removes saved devices and their verification. You’ll verify them the next time you send.',
                        'Forget',
                      )) {
                        await app.forgetDevices();
                        if (mounted) {
                          setState(() {
                            recipient = null;
                            scanPeers.clear();
                          });
                        }
                      }
                    }),
            ),
            const Divider(),
            ListTile(
              contentPadding: EdgeInsets.zero,

              trailing: const Icon(Icons.history_outlined),
              title: const Text('Clear finished history'),
              subtitle: Text(
                Platform.isAndroid || Platform.isIOS
                    ? 'Received files and their inbox entries stay.'
                    : 'Removes finished transfers from this list. Received files stay.',
              ),
              onTap: () => action(() async {
                if (await confirm(
                  'Clear finished history?',
                  Platform.isAndroid || Platform.isIOS
                      ? 'Received files stay in the inbox. Export them before uninstalling Bytween.'
                      : 'Finished transfers will disappear from history. Received files will stay on this device.',
                  'Clear history',
                )) {
                  await app.clearHistory();
                }
              }),
            ),
          ],
        ),
      ),
      const SizedBox(height: 16),
      _receiveSettings(),
      ...[const SizedBox(height: 16), NetworkCheckCard(app: app)], // winreach
    ],
  );

  Future<void> _chooseFolder() async {
    if (!Platform.isAndroid) {
      final path = await getDirectoryPath();
      if (path != null) await app.setSaveFolder(path);
      return;
    }
    try {
      final selection = await platformFiles.invokeMapMethod<String, String>(
        'chooseSaveFolder',
        app.journal.received.path,
      );
      if (selection != null) {
        await app.setAndroidFolder(selection['uri']!, selection['label']!);
      }
    } on PlatformException catch (error) {
      throw TransferException(
        error.code == 'picker'
            ? 'No system folder picker on this device. Use Downloads if available.'
            : 'Choose a writable subfolder and allow access.',
      );
    }
  }

  Future<void> _downloads() async {
    if (await platformFiles.invokeMethod<bool>('supportsDownloads') != true) {
      throw const TransferException(
        'Choose a folder instead on Android 9 or earlier.',
      );
    }
    await app.setAndroidFolder('downloads', 'Downloads/Bytween');
  }

  Widget _receiveSettings() {
    final folder = Platform.isAndroid
        ? app.androidLabel ?? 'Bytween inbox'
        : app.journal.saveFolder.path;
    final desktop = Platform.isMacOS || Platform.isWindows || Platform.isLinux;
    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionTitle('Receiving files'),
          const SizedBox(height: 9),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Receive'),
            subtitle: const Text(
              'Allow requests from nearby devices, even after a restart.',
            ),
            value: app.listening,
            onChanged: (value) => action(() => app.receive(value)),
          ),
          const Divider(),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Notifications'),
            subtitle: const Text(
              'Show requests and completed transfers while the app is in the background.',
            ),
            value: app.notificationsEnabled,
            onChanged: (value) => action(() async {
              final allowed =
                  value && await AppNotifications.instance.requestPermission();
              await app.setNotificationsEnabled(allowed);
              if (value && !allowed && mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      'Allow notifications in system settings to receive alerts.',
                    ),
                  ),
                );
              }
            }),
          ),
          const Divider(),
          ListTile(
            contentPadding: EdgeInsets.zero,

            title: const Text('Save location'),
            subtitle: Tooltip(
              message: folder,
              child: Text(
                folder,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: context.palette.muted),
              ),
            ),
            trailing: desktop
                ? IconButton(
                    tooltip: 'Open folder',
                    icon: const Icon(Icons.open_in_new),
                    onPressed: () => action(() async {
                      final location = await app.journal.prepareSaveFolder();
                      await Process.start(
                        Platform.isWindows
                            ? 'explorer.exe'
                            : Platform.isLinux
                            ? 'xdg-open'
                            : '/usr/bin/open',
                        [location.path],
                        mode: ProcessStartMode.detached,
                      );
                    }),
                  )
                : Platform.isAndroid
                ? null
                : IconButton(
                    tooltip: 'Copy location',
                    icon: const Icon(Icons.copy_outlined),
                    onPressed: () =>
                        Clipboard.setData(ClipboardData(text: folder)),
                  ),
          ),
          if (Platform.isMacOS)
            const Text(
              'New transfers use this folder. Existing files and paused transfers stay where they are.',
            ),
          if (Platform.isWindows || Platform.isLinux || Platform.isAndroid) ...[
            Text(
              Platform.isAndroid
                  ? 'Completed transfers stay in the inbox. Choose a folder to save an additional copy automatically. This uses extra space.'
                  : 'New transfers use this folder. Existing files and paused transfers stay where they are.',
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.folder_open_outlined),
                  onPressed: () => action(_chooseFolder),
                  label: const Text('Choose folder'),
                ),
                if (Platform.isAndroid)
                  OutlinedButton(
                    onPressed: () => action(_downloads),
                    child: const Text('Use Downloads'),
                  ),
                if (app.hasCustomFolder)
                  TextButton(
                    onPressed: () => action(
                      () => Platform.isAndroid
                          ? app.setAndroidFolder(null, null)
                          : app.setSaveFolder(null),
                    ),
                    child: Text(
                      Platform.isAndroid ? 'Inbox only' : 'Restore default',
                    ),
                  ),
              ],
            ),
          ],
          const Divider(),
          const SectionTitle('Auto-accept'),
          const SizedBox(height: 8),
          Text(
            app.savedDevices.isEmpty
                ? 'Save a verified device first. All new senders need approval.'
                : 'Allow encrypted transfers without asking for each file. Only enable this for devices you trust.',
          ),
          for (final peer in app.savedDevices)
            SwitchListTile(
              key: ValueKey('auto-${peer.pin}'),
              contentPadding: EdgeInsets.zero,
              title: Text(peer.name),
              subtitle: Text(peer.code),
              value: app.autoAccepts(peer.pin),
              onChanged: (enabled) => action(() async {
                if (!enabled ||
                    await confirm(
                      'Auto-accept from ${peer.name}?',
                      'Check the device code ${peer.code}. While Receive is on, this device can save files without asking and use up storage.',
                      'Allow',
                    )) {
                  await app.setAutoAccept(peer.pin, enabled);
                }
              }),
            ),
          const Divider(),
          const ListTile(
            contentPadding: EdgeInsets.zero,
            trailing: Icon(Icons.shield_outlined),
            title: Text('App transfers are encrypted'),
          ),
          const Divider(),
          ListTile(
            contentPadding: EdgeInsets.zero,
            trailing: const Icon(Icons.qr_code_2),
            title: const Text('Receive from a phone'),
            subtitle: const Text(
              'Show this device’s QR, address and phone options.',
            ),
            onTap: () => unawaited(openMyQr()),
          ),
        ],
      ),
    );
  }
}

class _DeviceNameDialog extends StatefulWidget {
  const _DeviceNameDialog(this.name);
  final String name;
  @override
  State<_DeviceNameDialog> createState() => _DeviceNameDialogState();
}

class _DeviceNameDialogState extends State<_DeviceNameDialog> {
  late final controller = TextEditingController(text: widget.name);
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Device name'),
    content: TextField(
      controller: controller,
      autofocus: true,
      maxLength: 32,
      onSubmitted: (value) => Navigator.pop(context, value),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, controller.text),
        child: const Text('Save'),
      ),
    ],
  );
}
