// Incoming transfer requests: in-app cards with Accept and Decline, OS
// notifications while Bytween is in the background, and the pending count
// on the dock or taskbar (v3 shell).

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../core/models.dart';
import '../core/receiver.dart';
import 'notifications.dart';
import 'completion.dart';
import 'theme.dart';

/// Requests from the shell layer to Home, such as "show Transfers" after
/// accepting a request or tapping a finished-transfer notification.
final shellNavigation = StreamController<String>.broadcast();

const shellOpenTransfers = 'transfers';

/// Route name of the My QR sheet, so shell navigation can close it.
const myQrRouteName = '/my-qr';

/// `popUntil` predicate for "show Transfers": closes the My QR sheet and
/// pages pushed over Home, and stops at Home or at any other sheet or dialog
/// (the user may be typing or pairing there).
bool closesForShellNavigation(Route<dynamic> route) {
  if (route.isFirst) return true;
  if (route.settings.name == myQrRouteName) return false;
  return route is! PageRoute;
}

/// Hosts the incoming-request cards above every route, so they stay visible
/// over sheets and dialogs, and drives notifications, badges and attention.
class IncomingRequestsHost extends StatefulWidget {
  const IncomingRequestsHost({
    super.key,
    required this.app,
    required this.navigatorKey,
    this.tv = false,
    required this.child,
  });

  /// Null until the app state has loaded.
  final AppState? app;
  final GlobalKey<NavigatorState> navigatorKey;
  final bool tv;
  final Widget child;

  @override
  State<IncomingRequestsHost> createState() => _IncomingRequestsHostState();
}

class _IncomingRequestsHostState extends State<IncomingRequestsHost>
    with WidgetsBindingObserver {
  final _notifications = AppNotifications.instance;
  final _notified = <ReceiveOffer>{};
  final _jobStates = Expando<JobState>();
  Timer? _dismiss;
  Job? _receipt;
  bool _hadOffers = false;
  String? _comparison;

  // Visit the live collections directly. No listing, sorting, file lookups or
  // second progress listener to power a single completion.
  Iterable<Job> _jobs(AppState app) sync* {
    for (final job in app.jobs) {
      if (!job.incoming) yield job;
    }
    yield* app.receiver.jobs.values;
  }

  final _answering = <ReceiveOffer>{};
  ReceiveOffer? _showing;
  StreamSubscription<NotificationTap>? _taps;
  AppState? _app;

  bool get _foreground {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _attach(widget.app);
  }

  @override
  void didUpdateWidget(IncomingRequestsHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != widget.app) _attach(widget.app);
  }

  void _attach(AppState? app) {
    _app?.removeListener(_changed);
    _app = app;
    _comparison = null;
    _dismiss?.cancel();
    _receipt = null;
    if (app == null) return;
    for (final job in _jobs(app)) {
      _jobStates[job] = job.state;
    }
    app.addListener(_changed);
    if (AppNotifications.supported) {
      _taps ??= _notifications.taps.listen(_tapped);
      unawaited(
        _notifications.initialize().then((ready) {
          if (!ready || !mounted) return;
          if (_notifications.takeLaunchTap() case final tap?) _tapped(tap);
        }),
      );
    }
    _changed();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _app?.removeListener(_changed);
    _dismiss?.cancel();
    unawaited(_taps?.cancel());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // The cards are visible again; clear notifications already answered
      // and stop asking for attention.
      _notified.removeWhere((offer) => offer.isSettled);
    }
  }

  void _changed() {
    final app = _app;
    if (app == null) return;
    final pending = app.pendingOffers.where((offer) => !offer.decided).toList();
    for (final offer in _notified.toList()) {
      if (!pending.contains(offer)) {
        _notified.remove(offer);
        unawaited(_notifications.clearOffer(offer.job.id));
      }
    }
    for (final offer in pending) {
      if (_notified.add(offer)) {
        if (!_foreground && app.notificationsEnabled) {
          unawaited(
            _notifications.showOffer(offer.job, pending: pending.length),
          );
        }
        unawaited(_notifications.requestAttention());
      }
    }
    final previous = _receipt;
    if (pending.isNotEmpty && _receipt != null) {
      _dismiss?.cancel();
      _receipt = null;
    }
    unawaited(_notifications.setBadge(pending.length));
    var started = false;
    for (final job in _jobs(app)) {
      final before = _jobStates[job];
      if (before == job.state) continue;
      _jobStates[job] = job.state;
      if (job.transferring &&
          before != JobState.sending &&
          before != JobState.receiving) {
        started = true;
      }
      if (before == null || before.terminal || job.state != JobState.complete) {
        continue;
      }
      if (_foreground && pending.isEmpty && _showing == null) {
        _receipt = job;
        _dismiss?.cancel();
        _dismiss = Timer(const Duration(milliseconds: 2100), () {
          if (mounted) setState(() => _receipt = null);
        });
      } else if (!_foreground && app.notificationsEnabled && job.incoming) {
        unawaited(_notifications.showFinished(job));
      }
    }
    // Trusted sends and resumed jobs can start without an approval tap.
    if (started) shellNavigation.add(shellOpenTransfers);
    final host = app.receiver.verificationHost;
    final changed =
        _hadOffers ||
        pending.isNotEmpty ||
        previous != _receipt ||
        host != _comparison;
    if (host != null && host != _comparison && !_foreground) {
      unawaited(_notifications.requestAttention());
    }
    _comparison = host;
    _hadOffers = pending.isNotEmpty;
    if (mounted && changed) setState(() {});
  }

  static Widget _transition(Widget child, Animation<double> animation) {
    final move = animation.drive(CurveTween(curve: Curves.easeOutCubic));
    return FadeTransition(
      opacity: move,
      child: SlideTransition(
        position: move.drive(
          Tween(begin: const Offset(0, -.22), end: Offset.zero),
        ),
        child: child,
      ),
    );
  }

  void _tapped(NotificationTap tap) {
    final app = _app;
    if (app == null) return;
    if (tap.kind == 'offer') {
      final offer = app.pendingOffers
          .where((offer) => offer.job.id == tap.id && !offer.decided)
          .firstOrNull;
      if (tap.action == 'decline') {
        if (offer != null) _answer(offer, false);
        return;
      }
      unawaited(_notifications.focusApp());
      if (offer == null) return;
      if (tap.action == 'accept') {
        _answer(offer, true);
      } else {
        unawaited(_details(offer));
      }
      return;
    }
    if (tap.kind == 'done') {
      // New incoming jobs are held by the receiver until a relaunch.
      final job =
          app.receiver.jobs[tap.id] ??
          app.jobs.where((job) => job.id == tap.id && job.incoming).firstOrNull;
      if (tap.action == 'open' &&
          job != null &&
          (Platform.isMacOS || Platform.isWindows || Platform.isLinux)) {
        unawaited(openReceivedFolder(app, job).catchError((_) {}));
        return;
      }
      unawaited(_notifications.focusApp());
      shellNavigation.add(shellOpenTransfers);
    }
  }

  void _answer(ReceiveOffer offer, bool accept) {
    if (offer.decided || !_answering.add(offer)) return;
    offer.decide(accept);
    unawaited(_notifications.clearOffer(offer.job.id));
    if (accept) shellNavigation.add(shellOpenTransfers);
    if (mounted) setState(() {});
    unawaited(offer.settled.whenComplete(() => _answering.remove(offer)));
  }

  Future<void> _details(ReceiveOffer offer) async {
    final navigator = widget.navigatorKey.currentState;
    final context = widget.navigatorKey.currentContext;
    if (navigator == null || context == null || _showing != null) return;
    if (offer.decided) return;
    final route = DialogRoute<bool>(
      context: context,
      builder: (context) => OfferDetailsDialog(offer: offer, tv: widget.tv),
    );
    setState(() => _showing = offer);
    // The sender can cancel or time out while the details are open.
    unawaited(
      offer.settled.whenComplete(() {
        if (route.isActive) navigator.removeRoute(route);
      }),
    );
    final bool? answer;
    try {
      answer = await navigator.push(route);
    } finally {
      if (mounted) setState(() => _showing = null);
    }
    if (answer != null) _answer(offer, answer);
  }

  @override
  Widget build(BuildContext context) {
    final app = _app;
    final offers = app == null
        ? const <ReceiveOffer>[]
        : app.pendingOffers.where((offer) => !offer.decided).toList();
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeFocus(
          excluding: widget.tv && offers.isNotEmpty && _showing == null,
          child: widget.child,
        ),
        if (offers.isEmpty &&
            _showing == null &&
            _comparison != null &&
            app != null)
          Positioned(
            top: 12,
            left: 12,
            right: 12,
            child: SafeArea(
              bottom: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: 410,
                    maxHeight: MediaQuery.sizeOf(context).height * .55,
                  ),
                  child: Material(
                    color: context.palette.panel,
                    borderRadius: BorderRadius.circular(18),
                    elevation: 8,
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 8, 10, 18),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Connection request',
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleMedium,
                                ),
                              ),
                              TextButton(
                                onPressed: app.receiver.dismissVerification,
                                child: const Text('Dismiss'),
                              ),
                            ],
                          ),
                          Text(
                            'A device at $_comparison wants to connect. Compare this code on both screens.',
                          ),
                          const SizedBox(height: 10),
                          Text(
                            app.verificationCode,
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                              color: context.palette.teal,
                            ),
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'Only confirm on the other device if you started this request and the codes match.',
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          )
        else if (offers.isEmpty && _showing == null)
          Positioned(
            top: 12,
            left: 14,
            right: 14,
            child: SafeArea(
              bottom: false,
              child: Center(
                child: IgnorePointer(
                  child: AnimatedSwitcher(
                    duration: responseTime(context, 160),
                    transitionBuilder: _transition,
                    child: _receipt == null
                        ? const SizedBox.shrink()
                        : ConstrainedBox(
                            key: ObjectKey(_receipt),
                            constraints: const BoxConstraints(maxWidth: 340),
                            child: TransferReceipt(job: _receipt!),
                          ),
                  ),
                ),
              ),
            ),
          ),
        // Hidden while a request's details are open so they don't cover it.
        if (offers.isNotEmpty && _showing == null)
          if (widget.tv)
            Positioned.fill(
              child: Material(
                color: Colors.black54,
                child: FocusScope(
                  key: ObjectKey(offers.first),
                  autofocus: true,
                  child: Center(
                    child: SingleChildScrollView(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 480),
                        child: IncomingRequestCard(
                          offer: offers.first,
                          onAnswer: (yes) => _answer(offers.first, yes),
                          onDetails: () => unawaited(_details(offers.first)),
                          autofocus: true,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            )
          else
            IncomingRequestsPanel(
              offers: offers,
              onAnswer: _answer,
              onDetails: (offer) => unawaited(_details(offer)),
            ),
      ],
    );
  }
}

/// The floating stack of request cards. At most two cards show; the rest
/// wait behind a "more waiting" line.
class IncomingRequestsPanel extends StatelessWidget {
  const IncomingRequestsPanel({
    super.key,
    required this.offers,
    required this.onAnswer,
    required this.onDetails,
  });

  final List<ReceiveOffer> offers;
  final void Function(ReceiveOffer, bool) onAnswer;
  final void Function(ReceiveOffer) onDetails;

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 700;
    final shown = offers.take(2).toList();
    final cards = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final offer in shown)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: IncomingRequestCard(
              key: ValueKey(offer.job.id),
              offer: offer,
              onAnswer: (accept) => onAnswer(offer, accept),
              onDetails: () => onDetails(offer),
            ),
          ),
        if (offers.length > shown.length)
          Align(
            alignment: Alignment.centerRight,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: context.palette.panel,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: context.palette.line),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                child: Text(
                  '${offers.length - shown.length} more waiting',
                  style: TextStyle(color: context.palette.text, fontSize: 12),
                ),
              ),
            ),
          ),
      ],
    );
    return Positioned(
      top: 0,
      right: 0,
      left: wide ? null : 0,
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(12, wide ? 16 : 8, wide ? 20 : 12, 0),
          child: SizedBox(
            width: wide ? 380 : null,
            child: Material(type: MaterialType.transparency, child: cards),
          ),
        ),
      ),
    );
  }
}

ButtonStyle _remoteButton(BuildContext context) => ButtonStyle(
  backgroundColor: WidgetStateProperty.resolveWith(
    (states) => states.contains(WidgetState.focused)
        ? context.palette.accent
        : context.palette.panel,
  ),
  foregroundColor: WidgetStateProperty.resolveWith(
    (states) => states.contains(WidgetState.focused)
        ? context.palette.ink
        : context.palette.text,
  ),
  side: WidgetStateProperty.resolveWith(
    (states) => BorderSide(
      width: 2,
      color: states.contains(WidgetState.focused)
          ? context.palette.text
          : context.palette.line,
    ),
  ),
);

class IncomingRequestCard extends StatelessWidget {
  const IncomingRequestCard({
    super.key,
    required this.offer,
    this.autofocus = false,
    required this.onAnswer,
    required this.onDetails,
  });

  final ReceiveOffer offer;
  final bool autofocus;
  final void Function(bool accept) onAnswer;
  final VoidCallback onDetails;

  @override
  Widget build(BuildContext context) {
    final job = offer.job;
    final what = job.fileCount == 1 ? job.title : '${job.fileCount} files';
    return Semantics(
      container: true,
      liveRegion: true,
      label: 'Incoming transfer from ${job.peer.name}',
      child: Material(
        color: context.palette.panel,
        elevation: 8,
        shadowColor: Colors.black,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: context.palette.accent, width: 1.2),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.download_outlined,
                    color: context.palette.accent,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${job.peer.name} wants to send',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: context.palette.text,
                      ),
                    ),
                  ),
                  if (!job.encrypted)
                    const Padding(
                      padding: EdgeInsets.only(left: 6),
                      child: Icon(
                        Icons.lock_open,
                        size: 16,
                        color: Colors.amber,
                        semanticLabel: 'Unencrypted',
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '$what · ${readableSize(job.total)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: context.palette.muted),
              ),
              const SizedBox(height: 4),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 4,
                children: [
                  TextButton(
                    style: autofocus ? _remoteButton(context) : null,
                    onPressed: onDetails,
                    child: const Text('Details'),
                  ),
                  TextButton(
                    style: autofocus ? _remoteButton(context) : null,
                    onPressed: () => onAnswer(false),
                    child: const Text('Decline'),
                  ),
                  FilledButton(
                    style: autofocus ? _remoteButton(context) : null,
                    autofocus: autofocus,
                    onPressed: () => onAnswer(true),
                    child: const Text('Accept'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Full request details with Accept and Decline. Returns the answer.
class OfferDetailsDialog extends StatelessWidget {
  const OfferDetailsDialog({super.key, required this.offer, this.tv = false});
  final bool tv;

  final ReceiveOffer offer;

  @override
  Widget build(BuildContext context) {
    final job = offer.job;
    final roots = job.entries
        .where((entry) => !entry.path.contains('/'))
        .toList();
    return AlertDialog(
      title: Text(
        'Receive from ${job.peer.name}?',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              StatusBadge(
                job.encrypted ? 'Encrypted' : 'Unencrypted',
                color: job.encrypted ? context.palette.teal : Colors.amber,
                icon: job.encrypted ? Icons.lock : Icons.lock_open,
              ),
              const SizedBox(height: 12),
              Text(
                '${job.fileCount} files · ${readableSize(job.total)} · ${job.peer.host}',
                style: TextStyle(color: context.palette.muted),
              ),
              if (job.encrypted)
                const Padding(
                  padding: EdgeInsets.only(top: 10),
                  child: Text(
                    'For future transfers, verify and save the sender, then use Settings → Receiving files → Auto-accept.',
                  ),
                ),
              ...[
                const SizedBox(height: 12),
                for (final item in roots.take(12))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Tooltip(
                      message: item.path,
                      child: Text(
                        item.path,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                if (roots.length > 12)
                  Text(
                    'and ${roots.length - 12} more',
                    style: TextStyle(color: context.palette.muted),
                  ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          style: tv ? _remoteButton(context) : null,
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Decline'),
        ),
        FilledButton(
          style: tv ? _remoteButton(context) : null,
          autofocus: tv,
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Accept'),
        ),
      ],
    );
  }
}

/// Opens the folder that holds a received transfer on desktop systems.
Future<void> openReceivedFolder(AppState app, Job job) async {
  final folder = app.journal.destination(job);
  if (!await folder.exists()) {
    throw const TransferException(
      'This received folder has been moved or removed.',
    );
  }
  await Process.start(
    Platform.isWindows
        ? 'explorer.exe'
        : Platform.isLinux
        ? 'xdg-open'
        : '/usr/bin/open',
    [folder.path],
    mode: ProcessStartMode.detached,
  );
}
