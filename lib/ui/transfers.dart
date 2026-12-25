import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../tv/tv_platform.dart';
import '../core/models.dart';
import '../core/receiver.dart';
import 'clipboard_text.dart';
import 'pairing.dart';
import 'theme.dart';
import 'transfer_index.dart';

typedef RunAction = Future<void> Function(Future<void> Function());
typedef Confirm = Future<bool> Function(String, String, String);

(String, Color) transferStatus(BuildContext context, JobState state) =>
    switch (state) {
      JobState.queued => ('Queued', context.palette.muted),
      JobState.waiting => ('Awaiting approval', context.palette.muted),
      JobState.sending => ('Sending', context.palette.accent),
      JobState.receiving => ('Receiving', context.palette.accent),
      JobState.paused => ('Paused', context.palette.amber),
      JobState.interrupted => ('Interrupted', context.palette.amber),
      JobState.complete => ('Complete', context.palette.teal),
      JobState.declined => ('Declined', context.palette.muted),
      JobState.cancelledKept => (
        'Cancelled · files kept',
        context.palette.muted,
      ),
      JobState.cancelled => ('Cancelled', context.palette.muted),
    };

/// A sender may stop a transfer, but only its recipient decides what to
/// keep. Null dismisses the question without changing the current state.
Future<bool?> confirmTransferCancellation(BuildContext context, Job job) {
  final pending = job.fileChoicePending;
  final choose = job.incoming && job.completedFiles > 0;
  final reason = pending
      ? '${job.peer.name} cancelled “${job.title}”.'
      : 'Are you sure you want to cancel “${job.title}”?';
  final detail = choose
      ? '${job.completedFiles} of ${job.fileCount} files finished. Keep the completed files? Unfinished files will be discarded. Copies already exported are safe.'
      : job.incoming
      ? 'Unfinished data will be discarded.'
      : job.state == JobState.queued
      ? 'This removes the queued send.'
      : 'The receiver decides whether to keep completed files.';
  return showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(pending ? 'Keep completed files?' : 'Cancel transfer?'),
      content: SingleChildScrollView(
        child: Text('$reason This transfer cannot be resumed.\n\n$detail'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(pending ? 'Decide later' : 'Go back'),
        ),
        if (choose)
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: const Text('Delete completed files'),
          ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(choose ? 'Keep completed' : 'Cancel transfer'),
        ),
      ],
    ),
  );
}

class TransfersPage extends StatefulWidget {
  const TransfersPage({
    super.key,
    required this.app,
    required this.action,
    required this.confirm,
    this.headerAction,
    required this.resumeByCode,
    this.initialDevice,
    this.tv = false,
  });
  final AppState app;
  final RunAction action;
  final Confirm confirm;
  final Widget? headerAction;
  final Future<void> Function(Job) resumeByCode;
  final String? initialDevice;
  final bool tv;

  @override
  State<TransfersPage> createState() => _TransfersPageState();
}

class _TransfersPageState extends State<TransfersPage> {
  final _index = TransferIndex();
  late String? filter = widget.initialDevice;
  String? exporting;
  final cancelling = <String>{};
  String query = '';
  AppState get app => widget.app;

  Future<void> showFiles(Job job, {bool completedOnly = false}) async {
    if (exporting != null) return;
    setState(() => exporting = job.id);
    try {
      final folder = completedOnly
          ? await app.receiver.exportCompleted(job)
          : app.journal.destination(job);
      if (!await folder.exists()) {
        throw const TransferException(
          'This received folder has been moved or removed.',
        );
      }
      if (Platform.isAndroid) {
        if (await TvPlatform.isTv()) {
          final path = await platformFiles.invokeMethod<String>(
            'exportTv',
            folder.path,
          );
          if (!mounted) return;
          await showDialog<void>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('Files exported'),
              content: SelectableText(path ?? 'Downloads'),
              actions: [
                FilledButton(
                  autofocus: true,
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Done'),
                ),
              ],
            ),
          );
          return;
        }
        final result = await platformFiles.invokeMethod<bool>(
          'exportFolder',
          folder.path,
        );
        if (result == true && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Files exported to the chosen folder.'),
            ),
          );
        }
      } else if (Platform.isIOS) {
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Find these files'),
            content: Text(
              'Open Files → On My iPhone or iPad → Bytween → Received. Look for “${folder.uri.pathSegments.where((part) => part.isNotEmpty).last}”.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Done'),
              ),
            ],
          ),
        );
      } else {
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
    } finally {
      if (mounted) setState(() => exporting = null);
    }
  }

  Future<void> reconnect(Job job) async {
    if (widget.tv) {
      final peer = await manualPeer(context);
      if (mounted && peer != null) await app.run(job, endpoint: peer);
      return;
    }
    final scan = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reconnect to the receiver'),
        content: const Text(
          'On the original device, check that Receive is on in My QR, then scan its QR or enter its new address.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Add by address'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(qrUsesImage ? 'Open QR image' : 'Scan QR'),
          ),
        ],
      ),
    );
    if (scan == null || !mounted) return;
    final peer = scan ? await scanPeer(context) : await manualPeer(context);
    if (peer != null) await app.run(job, endpoint: peer);
  }

  // Android TV treats a focused inline editor as a text-entry destination
  // and swallows directional keys. Only enter text mode after an explicit OK.
  Future<void> _tvSearch() async {
    var value = query;
    final term = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Search files or devices'),
        content: TextFormField(
          initialValue: query,
          autofocus: true,
          onChanged: (v) => value = v,
          textInputAction: TextInputAction.search,
          onFieldSubmitted: (v) => Navigator.pop(dialog, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, ''),
            child: const Text('Clear'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, value),
            child: const Text('Search'),
          ),
        ],
      ),
    );
    if (mounted && term != null) {
      setState(() => query = term.trim().toLowerCase());
    }
  }

  Future<void> remove(Job job) async {
    if (cancelling.contains(job.id)) return;
    final keepCompleted = await confirmTransferCancellation(context, job);
    if (keepCompleted == null || !mounted) return;
    setState(() => cancelling.add(job.id));
    try {
      await app.cancel(job, keepCompleted: keepCompleted);
    } finally {
      if (mounted) setState(() => cancelling.remove(job.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final (:devices, :activeFilter, :active, :history) = _index.select(
      app.transferRecords,
      query,
      filter,
    );

    // Only mount cards near the viewport, even during progress updates.
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PageTitle('Transfers', '', action: widget.headerAction),
        const SizedBox(height: 22),
        if (devices.isNotEmpty) ...[
          LayoutBuilder(
            builder: (context, box) {
              final search = widget.tv
                  ? OutlinedButton.icon(
                      icon: const Icon(Icons.search),
                      label: Text(
                        query.isEmpty ? 'Search files or devices' : query,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onPressed: _tvSearch,
                    )
                  : TextField(
                      onChanged: (value) =>
                          setState(() => query = value.trim().toLowerCase()),
                      decoration: const InputDecoration(
                        hintText: 'Search files or devices',
                        isDense: true,
                        prefixIcon: Icon(Icons.search),
                      ),
                    );
              final filterMenu = Container(
                decoration: BoxDecoration(
                  color: context.palette.panel,
                  border: Border.all(width: .7, color: context.palette.line),
                  borderRadius: BorderRadius.circular(12),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: activeFilter ?? '',
                    isExpanded: true,
                    items: [
                      const DropdownMenuItem(
                        value: '',
                        child: Text('All devices'),
                      ),
                      for (final device in devices.entries)
                        DropdownMenuItem(
                          value: device.key,
                          child: Tooltip(
                            message: device.value,
                            waitDuration: const Duration(milliseconds: 400),
                            child: Text(
                              device.value,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                    ],
                    onChanged: (value) => setState(() => filter = value),
                  ),
                ),
              );
              return box.maxWidth < 540
                  ? Column(
                      children: [search, const SizedBox(height: 8), filterMenu],
                    )
                  : Row(
                      children: [
                        Expanded(child: search),
                        const SizedBox(width: 12),
                        SizedBox(width: 214, child: filterMenu),
                      ],
                    );
            },
          ),
          const SizedBox(height: 18),
        ],
        if (active.isEmpty && history.isEmpty)
          Surface(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Column(
                children: [
                  Icon(
                    Icons.swap_horiz_rounded,
                    size: 38,
                    color: context.palette.accent,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    devices.isEmpty
                        ? 'No transfers yet'
                        : 'No matching transfers',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    devices.isEmpty
                        ? 'Your sent and received batches will appear here.'
                        : 'Try another search or device.',
                    style: TextStyle(color: context.palette.muted),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
      ],
    );
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(child: header),
        if (active.isNotEmpty) ..._section('In progress', active),
        if (history.isNotEmpty) ..._section('History', history),
      ],
    );
  }

  List<Widget> _section(String name, List<Job> rows) => [
    SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.only(top: name == 'History' ? 10 : 0, bottom: 10),
        child: SectionTitle(name),
      ),
    ),
    SliverList.builder(
      itemCount: rows.length,
      itemBuilder: (_, index) {
        final job = rows[index];
        return KeyedSubtree(
          key: ValueKey(job.id),
          child: job.state.terminal
              ? _tile(job)
              : ListenableBuilder(
                  listenable: app.transferProgress,
                  builder: (_, _) => _tile(job),
                ),
        );
      },
    ),
  ];

  Widget _tile(Job job) {
    late final transferred = job.progress;
    late final finished = job.completedFiles;
    final sending = app.sender.isRunning(job);
    final reconnecting = !sending && app.isReconnecting(job);
    final (label, color) = reconnecting
        ? ('Waiting to reconnect', context.palette.amber)
        : transferStatus(context, job.state);
    final resumable =
        job.state == JobState.paused || job.state == JobState.interrupted;
    final stacked =
        MediaQuery.sizeOf(context).width < 480 ||
        MediaQuery.textScalerOf(context).scale(14) > 17;
    final compactDetails =
        job.state.terminal && !job.incoming && !job.fileChoicePending;
    final badge = StatusBadge(
      label,
      color: color,
      icon: job.state == JobState.complete ? Icons.check_circle_rounded : null,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Surface(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  job.incoming ? Icons.download : Icons.north_east,
                  size: 22,
                  color: color,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Tooltip(
                        message: job.title,
                        waitDuration: const Duration(milliseconds: 400),
                        child: Text(
                          job.title,
                          style: Theme.of(context).textTheme.titleLarge,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Tooltip(
                        message: _peerLine(job),
                        waitDuration: const Duration(milliseconds: 400),
                        child: Text(
                          _peerLine(job),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: context.palette.muted),
                        ),
                      ),
                    ],
                  ),
                ),
                if (!stacked) ...[const SizedBox(width: 6), badge],
              ],
            ),
            const SizedBox(height: 10),
            if (!job.state.terminal) ...[
              LinearProgressIndicator(
                value: job.total == 0 ? null : transferred / job.total,
                borderRadius: BorderRadius.circular(8),
                minHeight: 6,
              ),
              const SizedBox(height: 8),
            ],
            Wrap(
              spacing: 14,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (stacked) badge,
                Text(
                  job.state.terminal && !job.state.isCancelled
                      ? readableSize(job.total)
                      : '${readableSize(transferred)} of ${readableSize(job.total)}',
                  style: TextStyle(color: context.palette.muted),
                ),
                if (job.speed > 0)
                  Text(
                    '${(job.speed / (1024 * 1024)).toStringAsFixed(1)} MiB/s',
                    style: TextStyle(
                      color: context.palette.accent,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                if ((job.transferring ? job.etaAtProgress(transferred) : null)
                    case final eta?)
                  Text(
                    'About ${_formatEta(eta)} left',
                    style: TextStyle(color: context.palette.muted),
                  )
                else if (job.transferring && transferred < job.total)
                  Text(
                    'Estimating time…',
                    style: TextStyle(color: context.palette.muted),
                  ),
                if (!job.state.terminal && job.fileCount > 1)
                  Text(
                    '$finished of ${job.fileCount} files complete',
                    style: TextStyle(color: context.palette.muted),
                  ),
                if (job.encrypted)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.lock_outline_rounded,
                        size: 14,
                        color: context.palette.muted,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        'Encrypted',
                        style: TextStyle(
                          fontSize: 13,
                          color: context.palette.muted,
                        ),
                      ),
                    ],
                  )
                else
                  StatusBadge(
                    'Unencrypted',
                    icon: Icons.lock_open,
                    color: context.palette.amber,
                  ),
                if (compactDetails)
                  TextButton(
                    onPressed: () => details(job),
                    child: const Text('Details'),
                  ),
              ],
            ),
            if (job.copyStatus case final status?) ...[
              const SizedBox(height: 8),
              Text(status),
            ],
            if (job.error != null) ...[
              const SizedBox(height: 8),
              Text(
                job.error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            if (job.incoming && job.state == JobState.interrupted)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  job.receiverConnects
                      ? 'On this computer, open My QR. On the phone, tap Resume and reconnect by QR or phone code.'
                      : 'Check that Receive is on in My QR and keep both apps open. If the transfer stays interrupted, tap Resume on the sending device.',
                  style: TextStyle(color: context.palette.muted),
                ),
              ),
            if (!compactDetails) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (!job.state.terminal && (sending || reconnecting))
                    OutlinedButton.icon(
                      icon: const Icon(Icons.pause),
                      label: const Text('Pause'),
                      onPressed: () => widget.action(() => app.pauseSend(job)),
                    ),
                  if (!sending && job.state == JobState.queued)
                    FilledButton.icon(
                      onPressed: () => widget.action(() => app.run(job)),
                      icon: const Icon(Icons.send_outlined),
                      label: const Text('Send now'),
                    ),
                  if (!sending && !job.incoming && resumable) ...[
                    FilledButton.icon(
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('Resume'),
                      onPressed: job.receiverConnects
                          ? () => widget.resumeByCode(job)
                          : () => widget.action(() => app.run(job)),
                    ),
                    if (!job.receiverConnects)
                      TextButton(
                        onPressed: () => widget.action(() => reconnect(job)),
                        child: const Text('New address'),
                      ),
                  ],
                  if (job.incoming && job.state == JobState.receiving)
                    OutlinedButton.icon(
                      icon: const Icon(Icons.pause),
                      label: const Text('Pause'),
                      onPressed: () => widget.action(
                        () => app.receiver.setPaused(job, true),
                      ),
                    ),
                  if (job.incoming && job.state == JobState.paused)
                    FilledButton.icon(
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('Allow resume'),
                      onPressed: () => widget.action(() async {
                        await app.receiver.setPaused(job, false);
                        if (!job.receiverConnects) await app.receive(true);
                      }),
                    ),
                  if (!widget.tv && hasClipboardText(job))
                    OutlinedButton.icon(
                      icon: const Icon(Icons.content_copy_outlined),
                      label: const Text('Copy text'),
                      onPressed: () => widget.action(
                        () => previewClipboardText(context, app.journal, job),
                      ),
                    ),
                  if (job.incoming &&
                      (job.state == JobState.complete ||
                          job.state == JobState.cancelledKept ||
                          (resumable && finished > 0)))
                    Tooltip(
                      message: app.journal.destination(job).path,
                      waitDuration: const Duration(milliseconds: 400),
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.folder_open_outlined),
                        label: Text(
                          exporting == job.id
                              ? 'Exporting…'
                              : resumable
                              ? 'Export $finished completed'
                              : Platform.isAndroid
                              ? 'Export files'
                              : 'Show files',
                        ),
                        onPressed:
                            exporting != null || cancelling.contains(job.id)
                            ? null
                            : () => widget.action(
                                () => showFiles(
                                  job,
                                  completedOnly: job.state != JobState.complete,
                                ),
                              ),
                      ),
                    ),
                  if (job.fileChoicePending)
                    FilledButton(
                      onPressed: cancelling.contains(job.id)
                          ? null
                          : () => widget.action(() => remove(job)),
                      child: const Text('Choose what to keep'),
                    ),
                  if (!job.state.terminal)
                    TextButton(
                      onPressed:
                          cancelling.contains(job.id) || exporting == job.id
                          ? null
                          : () => widget.action(() => remove(job)),
                      child: Text(
                        cancelling.contains(job.id) ? 'Cancelling…' : 'Cancel',
                      ),
                    ),
                  TextButton(
                    onPressed: () => details(job),
                    child: const Text('Details'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> details(Job job) => showDialog<void>(
    context: context,
    builder: (context) => ListenableBuilder(
      listenable: Listenable.merge([app, app.transferProgress]),
      builder: (context, _) => AlertDialog(
        title: Tooltip(
          message: job.title,
          child: Text(job.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        ),
        content: SizedBox(
          width: 420,
          height: 320,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${job.peer.name} · ${MaterialLocalizations.of(context).formatMediumDate(job.created)}',
                style: TextStyle(color: context.palette.muted),
              ),
              if (job.incoming)
                Tooltip(
                  message: app.journal.destination(job).path,
                  child: Text(
                    'Saved in ${app.journal.destination(job).path}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: context.palette.muted),
                  ),
                ),
              const SizedBox(height: 10),
              Expanded(
                child: ListView.builder(
                  itemCount: job.entries.length,
                  itemBuilder: (context, index) {
                    final entry = job.entries[index];
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        entry.directory
                            ? Icons.folder_outlined
                            : Icons.description_outlined,
                      ),
                      title: Tooltip(
                        message: entry.path,
                        waitDuration: const Duration(milliseconds: 400),
                        child: Text(
                          entry.path,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      subtitle: entry.directory
                          ? null
                          : Text(_fileStatus(job, index)),
                      trailing: entry.directory
                          ? null
                          : Text(readableSize(entry.size)),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      ),
    ),
  );

  String _fileStatus(Job job, int index) {
    if (job.fileComplete(index)) return 'Complete';
    if (job.etaForEntry(index) case final eta?) {
      return '${readableSize(job.fileProgress(index))} transferred · about ${_formatEta(eta)} left';
    }
    if (job.state.terminal) return 'Unfinished';
    final progress = job.fileProgress(index);
    if (progress == 0) return 'Waiting';
    return '${readableSize(progress)} transferred';
  }
}

String _formatEta(Duration value) {
  if (value.inHours > 0) {
    return '${value.inHours}h ${value.inMinutes.remainder(60)}m';
  }
  if (value.inMinutes > 0) {
    return '${value.inMinutes}m ${value.inSeconds.remainder(60)}s';
  }
  return '${value.inSeconds}s';
}

String _peerLine(Job job) {
  final direction = job.incoming ? 'From' : 'To';
  final files = ' · ${job.fileCount} ${job.fileCount == 1 ? 'file' : 'files'}';
  return '$direction ${job.peer.name}$files';
}
