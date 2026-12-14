import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import 'theme.dart';

/// Foreground acknowledgment. A short entrance, a static hold and a fade,
/// with no animated frames during the hold or when motion is disabled.
class TransferReceipt extends StatelessWidget {
  const TransferReceipt({super.key, required this.job});
  final Job job;

  String get message {
    final count = job.fileCount;
    final files = count == 0
        ? 'Folder'
        : count == 1
        ? 'File'
        : '$count files';
    return job.incoming ? '$files received' : '$files sent';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.palette;
    final still = MediaQuery.disableAnimationsOf(context);
    return IgnorePointer(
      child: Semantics(
        liveRegion: true,
        container: true,
        child: RepaintBoundary(
          child: Material(
            color: c.panel,
            shadowColor: Colors.black38,
            elevation: 7,
            shape: StadiumBorder(side: BorderSide(color: c.line, width: .7)),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, 4, 18, 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  RepaintBoundary(
                    child: TweenAnimationBuilder<double>(
                      duration: responseTime(context, 510),
                      tween: Tween(begin: still ? 1.0 : 0.0, end: 1.0),
                      builder: (_, value, _) => CustomPaint(
                        size: const Size.square(44),
                        painter: _Check(value, c.teal, c.panel),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          message,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: c.text,
                            fontSize: 14,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          job.peer.name,
                          style: TextStyle(color: c.muted, fontSize: 12),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Check extends CustomPainter {
  const _Check(this.t, this.color, this.ink);
  final double t;
  final Color color, ink;
  @override
  bool shouldRepaint(_Check oldDelegate) =>
      oldDelegate.t != t ||
      oldDelegate.color != color ||
      oldDelegate.ink != ink;
  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    canvas.translate(center.dx, center.dy);
    final reveal = Curves.easeOutBack.transform(math.min(1, t / .65));
    canvas.drawCircle(Offset.zero, 13 * reveal, Paint()..color = color);
    final p = ((t - .16) / .54).clamp(0.0, 1.0);
    if (p <= 0) return;
    final tick = Path()..moveTo(-5.4, .15);
    if (p < .35) {
      tick.lineTo(-5.4 + 3.8 * p / .35, .15 + 3.85 * p / .35);
    } else {
      tick.lineTo(-1.6, 4);
      tick.lineTo(-1.6 + 7.5 * (p - .35) / .65, 4 - 8 * (p - .35) / .65);
    }
    canvas.drawPath(
      tick,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = ink,
    );
    if (t >= 1) return;
    final ray = Paint()
      ..color = color.withValues(alpha: 1 - t)
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.7;
    for (var i = 0; i < 8; i++) {
      canvas.rotate(math.pi / 4);
      canvas.drawLine(Offset(0, 13 + 8 * t), Offset(0, 18 + 3 * t), ray);
    }
  }
}
