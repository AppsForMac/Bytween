import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../app_state.dart';
import '../core/chat.dart';
import '../core/models.dart';
import 'glass.dart';
import 'theme.dart';

class ChatBadge extends StatelessWidget {
  const ChatBadge(this.app, this.child, {super.key, this.pin});
  final AppState app;
  final Widget child;
  final String? pin;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app.chat,
    builder: (_, _) {
      final count = pin == null ? app.chat.unreadCount : app.chat.unread(pin!);
      return Badge.count(count: count, isLabelVisible: count > 0, child: child);
    },
  );
}

class _PresenceLabel extends StatelessWidget {
  const _PresenceLabel(this.value);
  final Presence value;

  @override
  Widget build(BuildContext context) {
    final c = context.palette;
    final (label, color) = switch (value) {
      Presence.online => ('Online', c.teal),
      Presence.away => ('Away', c.amber),
      Presence.offline => ('Offline', c.muted),
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.circle, size: 9, color: color),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            color: color,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}

/// Poll only while viewing chats. Outside this screen a peer can still
/// reach the inbox and will see our current foreground state in its reply.
mixin _Poll<T extends StatefulWidget> on State<T>, WidgetsBindingObserver {
  Timer? _timer;
  bool _busy = false;
  AppState get app;
  List<Peer> get peers;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(const Duration(seconds: 12), (_) => refresh());
    WidgetsBinding.instance.addPostFrameCallback((_) => refresh());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(refresh());
  }

  Future<void> refresh() async {
    if (!mounted ||
        _busy ||
        !app.listening ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    _busy = true;
    try {
      final targets = peers;
      for (var start = 0; start < targets.length; start += 4) {
        if (!mounted || ModalRoute.isCurrentOf(context) != true) break;
        await Future.wait(targets.skip(start).take(4).map(app.chat.refresh));
      }
    } finally {
      _busy = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

class Chats extends StatefulWidget {
  const Chats({super.key, required this.app, required this.open});
  final AppState app;
  final ValueChanged<Peer> open;
  @override
  State<Chats> createState() => _ChatsState();
}

class _ChatsState extends State<Chats>
    with WidgetsBindingObserver, _Poll<Chats> {
  @override
  AppState get app => widget.app;
  @override
  List<Peer> get peers => app.savedDevices;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app.chat,
    builder: (context, _) {
      final saved = peers;
      final c = context.palette;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageTitle(
            'Chats',
            '',
            action: IconButton(
              tooltip: 'Refresh status',
              onPressed: refresh,
              icon: const Icon(Icons.refresh),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'Save each other on the same local network. Both devices need Receive on and a version of Bytween with chat.',
            style: TextStyle(color: c.muted),
          ),
          if (!app.listening)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: Text('Turn on Receive in My QR to chat.'),
            ),
          const SizedBox(height: 24),
          if (saved.isEmpty)
            Container(
              padding: const EdgeInsets.all(24),
              decoration: glassPane(context, radius: 18),
              child: Column(
                children: [
                  Icon(Icons.forum_outlined, size: 36, color: c.accent),
                  const SizedBox(height: 12),
                  const Text(
                    'No saved devices yet',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Go to Send and add a device to start a chat.',
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          for (final peer in saved)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              decoration: glassPane(context, radius: 16),
              child: Material(
                color: Colors.transparent,
                child: ListTile(
                  leading: CircleAvatar(
                    backgroundColor: c.accent.withValues(alpha: .14),
                    child: Icon(Icons.devices_rounded, color: c.accent),
                  ),
                  title: Text(
                    peer.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: _PresenceLabel(app.chat.presence(peer.pin)),
                  trailing: ChatBadge(
                    app,
                    const Icon(Icons.chevron_right),
                    pin: peer.pin,
                  ),
                  onTap: () => widget.open(peer),
                ),
              ),
            ),
        ],
      );
    },
  );
}

class DirectChat extends StatefulWidget {
  const DirectChat({
    super.key,
    required this.app,
    required this.peer,
    required this.transfers,
  });
  final AppState app;
  final Peer peer;
  final VoidCallback transfers;
  @override
  State<DirectChat> createState() => _DirectChatState();
}

class _DirectChatState extends State<DirectChat>
    with WidgetsBindingObserver, _Poll<DirectChat> {
  @override
  late final AppState app = widget.app;
  Peer get peer => widget.peer;
  @override
  List<Peer> get peers => [peer];
  final _draft = TextEditingController();
  final _scroll = ScrollController();
  bool _sending = false;
  bool _picking = false;
  List<String> _attachments = const [];
  final _focus = FocusNode();

  void _clearAttachments() {
    if (app.supportsNativeImport || Platform.isMacOS) {
      for (final path in _attachments) {
        app.removeUnusedImport(path).ignore();
      }
    }
    _attachments = const [];
  }

  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) app.chat.view(peer.pin);
    });
  }

  @override
  void dispose() {
    app.chat.view(null);
    _clearAttachments();
    _focus.dispose();
    _draft.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _latest() {
    if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _send() async {
    final original = _draft.text;
    final text = original.replaceAll('\r\n', '\n').trim();
    if (_sending || text.isEmpty) return;
    if (!validChatText(text)) {
      setState(
        () => _error = 'Use up to $chatLimit characters without control codes.',
      );
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await app.chat.send(peer, text);
      if (!mounted) return;
      if (_draft.text == original) _draft.clear();
      _focus.requestFocus();
      _latest();
    } on Exception {
      if (mounted) {
        setState(
          () => _error =
              'Delivery unconfirmed. Check both devices before sending again.',
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _attach() async {
    if (_picking) return;
    setState(() {
      _picking = true;
      _error = null;
    });
    try {
      final paths = app.supportsNativeImport
          ? await app.importMobile(folder: false)
          : await app.stageMac((await openFiles()).map((f) => f.path).toList());
      _attachments = paths;
      if (!mounted) _clearAttachments();
    } on Exception {
      if (mounted) {
        setState(() => _error = 'Could not read the selected files.');
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _sendFiles() async {
    final paths = _attachments;
    if (paths.isEmpty || _picking) return;
    setState(() {
      _error = null;
      _attachments = const [];
      _picking = true;
    });
    _latest();
    try {
      await app.chat.sendFiles(peer, paths);
    } on Exception {
      if (mounted) {
        setState(
          () => _error =
              'Could not send files. Check the connection and Transfers.',
        );
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Widget _composer(BuildContext context, bool available, Presence status) {
    final c = context.palette;
    return Material(
      color: c.panel,
      borderRadius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 8, 6, 6),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Text(
                _error ??
                    (!available
                        ? 'Save the device and turn on Receive to chat.'
                        : status == Presence.offline
                        ? 'Offline. Check Receive and make sure both devices have each other saved.'
                        : 'Last 200 texts kept until you quit. Files stay in Transfers.'),
                style: TextStyle(
                  fontSize: 12,
                  color: _error == null ? c.muted : c.bad,
                ),
                textAlign: TextAlign.center,
              ),
            ),
            if (_attachments.isNotEmpty)
              Row(
                children: [
                  IconButton(
                    tooltip: 'Remove attachment',
                    onPressed: () => setState(_clearAttachments),
                    icon: const Icon(Icons.close),
                  ),
                  Expanded(
                    child: Text(
                      _attachments.length == 1
                          ? p.basename(_attachments.first)
                          : '${_attachments.length} files',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton(
                    onPressed: available && status != Presence.offline
                        ? _sendFiles
                        : null,
                    child: const Text('Send files'),
                  ),
                ],
              ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                IconButton(
                  tooltip: 'Attach files',
                  onPressed:
                      available &&
                          !_picking &&
                          _attachments.isEmpty &&
                          status != Presence.offline
                      ? _attach
                      : null,
                  icon: const Icon(Icons.attach_file_rounded),
                ),
                Expanded(
                  child: TextField(
                    controller: _draft,
                    focusNode: _focus,
                    enabled: available,
                    minLines: 1,
                    maxLines: 3,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _send(),
                    decoration: const InputDecoration(
                      hintText: 'Message',
                      border: InputBorder.none,
                    ),
                  ),
                ),
                ValueListenableBuilder(
                  valueListenable: _draft,
                  builder: (_, value, _) => IconButton.filled(
                    tooltip: 'Send message',
                    onPressed:
                        available && !_sending && value.text.trim().isNotEmpty
                        ? _send
                        : null,
                    icon: _sending
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.arrow_upward_rounded),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([app, app.chat]),
    builder: (context, _) {
      final c = context.palette;
      final status = app.chat.presence(peer.pin);
      final items = app.chat.thread(peer.pin);
      final available = app.chat.allowed(peer.pin);
      return Scaffold(
        backgroundColor: c.ink,
        appBar: AppBar(
          backgroundColor: c.panel,
          titleSpacing: 0,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                peer.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
              _PresenceLabel(status),
            ],
          ),
          actions: [
            IconButton(
              tooltip: 'Refresh status',
              onPressed: refresh,
              icon: const Icon(Icons.refresh),
            ),
            IconButton(
              tooltip: 'View transfers',
              onPressed: widget.transfers,
              icon: const Icon(Icons.swap_vert_rounded),
            ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 800),
              child: Column(
                children: [
                  Expanded(
                    child: items.isEmpty
                        ? SingleChildScrollView(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              children: [
                                Icon(
                                  Icons.lock_outline_rounded,
                                  color: c.teal,
                                  size: 32,
                                ),
                                const SizedBox(height: 12),
                                const Text(
                                  'Direct, encrypted chat',
                                  style: TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  'Messages go straight to this device. Files appear here for review unless auto-accept is on.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: c.muted),
                                ),
                              ],
                            ),
                          )
                        : ListView.builder(
                            controller: _scroll,
                            reverse: true,
                            padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
                            itemCount: items.length,
                            itemBuilder: (context, index) =>
                                _Bubble(items[index], app, widget.transfers),
                          ),
                  ),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight:
                          (MediaQuery.sizeOf(context).height -
                                  MediaQuery.viewInsetsOf(context).bottom -
                                  MediaQuery.paddingOf(context).vertical -
                                  kToolbarHeight)
                              .clamp(0, 260),
                    ),
                    child: SingleChildScrollView(
                      reverse: true,
                      child: _composer(context, available, status),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _Bubble extends StatelessWidget {
  _Bubble(this.item, this.app, this.transfers)
    : super(key: ObjectKey(item.job ?? item));
  final ChatItem item;
  final AppState app;
  final VoidCallback transfers;

  @override
  Widget build(BuildContext context) {
    final c = context.palette;
    final time = TimeOfDay.fromDateTime(item.at.toLocal()).format(context);
    return Align(
      alignment: item.incoming ? Alignment.centerLeft : Alignment.centerRight,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: (MediaQuery.sizeOf(context).width * .84).clamp(0, 560),
        ),
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 14),
        decoration: BoxDecoration(
          color: item.incoming
              ? c.panel
              : Color.alphaBlend(c.accent.withValues(alpha: .17), c.panel),
          borderRadius: BorderRadius.circular(18).copyWith(
            bottomLeft: item.incoming ? const Radius.circular(4) : null,
            bottomRight: !item.incoming ? const Radius.circular(4) : null,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (item.text case final text?)
              SelectableText(text)
            else
              ListenableBuilder(
                listenable: app.transferProgress,
                builder: (context, _) => file(context, item.job!),
              ),
            const SizedBox(height: 4),
            Text(
              !item.incoming && item.text != null ? '$time · Delivered' : time,
              style: TextStyle(color: c.muted, fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }

  Widget file(BuildContext context, Job job) {
    final request = app.chat.request(job);
    final state = switch (job.state) {
      JobState.complete => job.incoming ? 'Received' : 'Sent',
      JobState.waiting => 'Waiting for approval',
      JobState.declined => 'Declined or expired',
      JobState.sending || JobState.receiving =>
        '${readableSize(job.progress)} of ${readableSize(job.total)}',
      JobState.interrupted => 'Interrupted',
      JobState.paused => 'Paused',
      JobState.queued => 'Queued',
      JobState.cancelledKept || JobState.cancelled => 'Cancelled',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(job.title, style: const TextStyle(fontWeight: FontWeight.w700)),
        Text(
          '${readableSize(job.total)} · $state',
          style: TextStyle(color: context.palette.muted, fontSize: 13),
        ),
        if (request != null && !request.decided) ...[
          if (job.entries.length > 1)
            Material(
              color: Colors.transparent,
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text('Review ${job.entries.length} items'),
                children: [
                  SizedBox(
                    height: 140,
                    child: ListView.builder(
                      primary: false,
                      itemCount: job.entries.length,
                      itemBuilder: (_, i) => Text(job.entries[i].path),
                    ),
                  ),
                ],
              ),
            ),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                onPressed: () => request.decide(true),
                child: const Text('Accept'),
              ),
              TextButton(
                onPressed: () => request.decide(false),
                child: const Text('Decline'),
              ),
            ],
          ),
        ] else
          TextButton.icon(
            onPressed: transfers,
            icon: const Icon(Icons.swap_vert_rounded, size: 18),
            label: const Text('Transfers'),
          ),
      ],
    );
  }
}
