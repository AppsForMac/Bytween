import 'dart:async';
import 'dart:io';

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
    final progress = job.total == 0
        ? 0.0
        : (job.progress / job.total).clamp(0.0, 1.0);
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
        child: GestureDetector(
          onTap: () {
            setState(() => expanded = !expanded);
            _move(expanded);
            if (expanded) widget.onOpen();
          },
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
                color: context.palette.accent.withValues(alpha: .45),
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
                          style: const TextStyle(fontWeight: FontWeight.w700),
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
                          '${readableSize(job.progress)} of ${readableSize(job.total)} · ${job.eta == null ? 'Calculating time' : '${job.eta!.inMinutes}m ${job.eta!.inSeconds.remainder(60)}s left'}',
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
    );
  }
}
