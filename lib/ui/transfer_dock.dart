import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import 'theme.dart';

class TransferDock extends StatefulWidget {
  const TransferDock({super.key, required this.jobs, required this.onOpen});
  final List<Job> jobs;
  final VoidCallback onOpen;

  @override
  State<TransferDock> createState() => _TransferDockState();
}

class _TransferDockState extends State<TransferDock>
    with SingleTickerProviderStateMixin {
  bool expanded = false;
  bool focused = false;

  // Consume repeats here so holding the remote cannot trigger the next
  // action while this overlay is being dismissed.
  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    const keys = [
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.numpadEnter,
      LogicalKeyboardKey.select,
      LogicalKeyboardKey.gameButtonA,
      LogicalKeyboardKey.space,
    ];
    if (!keys.contains(event.logicalKey)) return KeyEventResult.ignored;
    if (event is KeyDownEvent) widget.onOpen();
    return KeyEventResult.handled;
  }

  Timer? collapse;
  late final animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 360),
  );

  void _move(bool open) {
    if (MediaQuery.disableAnimationsOf(context)) {
      animation.value = open ? 1 : 0;
    } else if (open) {
      animation.forward();
    } else {
      animation.reverse();
    }
  }

  @override
  void dispose() {
    collapse?.cancel();
    animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final live = widget.jobs.where((job) => !job.state.terminal).toList();
    if (live.isEmpty) return const SizedBox.shrink();
    final job = live.first;
    final transferred = job.progress;
    final eta = job.etaAtProgress(transferred);
    final progress = job.total == 0
        ? 0.0
        : (transferred / job.total).clamp(0.0, 1.0);
    return Align(
      alignment: Platform.isMacOS
          ? Alignment.topCenter
          : Alignment.bottomCenter,
      child: MouseRegion(
        onEnter: (_) {
          collapse?.cancel();
          setState(() => expanded = true);
          _move(true);
        },
        onExit: (_) {
          collapse = Timer(const Duration(milliseconds: 700), () {
            if (mounted) {
              setState(() => expanded = false);
              _move(false);
            }
          });
        },
        child: Semantics(
          button: true,
          label: 'Open transfers',
          child: Focus(
            onKeyEvent: _handleKey,
            onFocusChange: (value) => setState(() => focused = value),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onOpen,
              child: AnimatedContainer(
                duration: responseTime(context, 230),
                curve: Curves.easeOutCubic,
                width: expanded ? 370 : (Platform.isMacOS ? 172 : 210),
                margin: EdgeInsets.only(
                  top: Platform.isMacOS ? 8 : 0,
                  bottom: Platform.isMacOS ? 0 : 14,
                ),
                padding: EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: expanded ? 14 : 10,
                ),
                decoration: BoxDecoration(
                  color: context.palette.panel,
                  borderRadius: BorderRadius.circular(expanded ? 24 : 30),
                  border: Border.all(
                    color: focused
                        ? context.palette.accent
                        : context.palette.accent.withValues(alpha: .45),
                    strokeAlign: BorderSide.strokeAlignOutside,
                    width: focused ? 3 : 1,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: .24),
                      blurRadius: 26,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        SizedBox(
                          width: 25,
                          height: 25,
                          child: CircularProgressIndicator(
                            value: progress,
                            strokeWidth: 3,
                            backgroundColor: context.palette.line,
                            color: context.palette.accent,
                          ),
                        ),
                        const SizedBox(width: 11),
                        Expanded(
                          child: Tooltip(
                            message: '${job.title} · ${job.peer.name}',
                            waitDuration: const Duration(milliseconds: 400),
                            child: Text(
                              '${job.incoming ? 'Receiving' : 'Sending'} · ${job.title}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                        if (!expanded)
                          Text(
                            '${(progress * 100).round()}%',
                            style: TextStyle(
                              color: context.palette.accent,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                      ],
                    ),
                    SizeTransition(
                      sizeFactor: animation,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            LinearProgressIndicator(
                              value: progress,
                              borderRadius: BorderRadius.circular(6),
                              minHeight: 5,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '${readableSize(transferred)} of ${readableSize(job.total)} · ${eta == null ? 'Calculating time' : '${eta.inMinutes}m ${eta.inSeconds.remainder(60)}s left'}',
                              style: TextStyle(
                                color: context.palette.muted,
                                fontSize: 12,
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
        ),
      ),
    );
  }
}
