import "dart:io";
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// A single movable selection above two or three real, keyboard-accessible
/// controls. The thumb never intercepts input.
class ChoiceStrip<T> extends StatelessWidget {
  const ChoiceStrip({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
  });
  final List<(T, String)> options;
  final T value;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.palette;
    final i = options.indexWhere((o) => o.$1 == value);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.accent.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(
          color: dark ? const Color(0x42c1e2ff) : const Color(0xcaffffff),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Stack(
          children: [
            Positioned.fill(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: FractionallySizedBox(
                  widthFactor: 1 / options.length,
                  heightFactor: 1,
                  // Translate at paint time. AnimatedAlign performs layout on
                  // every frame, even though each segment keeps its width.
                  child: AnimatedSlide(
                    duration: responseTime(context, 165),
                    curve: Curves.easeOutCubic,
                    offset: Offset(
                      (Directionality.of(context) == TextDirection.rtl
                              ? -1.0
                              : 1.0) *
                          i,
                      0,
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: dark ? c.panel : Colors.white,
                        borderRadius: BorderRadius.circular(11),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x1c000000),
                            offset: Offset(0, 1),
                            blurRadius: 3,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Material(
              color: Colors.transparent,
              child: Row(
                children: [
                  for (final option in options)
                    Expanded(
                      child: Semantics(
                        selected: option.$1 == value,
                        button: true,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(11),
                          onTap: onChanged == null
                              ? null
                              : () => onChanged!(option.$1),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minHeight: MediaQuery.sizeOf(context).width < 600
                                  ? 38
                                  : 34,
                            ),
                            child: Center(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 3,
                                  vertical: 5,
                                ),
                                child: Text(
                                  option.$2,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 13,
                                    letterSpacing: -.15,
                                    fontWeight: FontWeight.w600,
                                    color: option.$1 == value
                                        ? c.text
                                        : c.muted,
                                  ),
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
          ],
        ),
      ),
    );
  }
}

/// Only this small layer needs to redraw during a drag. There are no external
/// assets, frame callbacks or perpetual animations.
class DropFolder extends StatefulWidget {
  const DropFolder({
    super.key,
    required this.dragging,
    required this.height,
    required this.onPick,
  });
  final bool dragging;
  final double height;
  final VoidCallback? onPick;
  @override
  State<DropFolder> createState() => _DropFolderState();
}

class _DropFolderState extends State<DropFolder> {
  bool hover = false;
  bool focus = false;
  @override
  Widget build(BuildContext context) {
    final motion = responseTime(context, widget.dragging ? 200 : 260);
    final target = widget.dragging
        ? 1.0
        : (hover || focus)
        ? .46
        : 0.0;
    return Semantics(
      button: true,
      label: 'Choose files',
      child: InkWell(
        onHover: (v) => setState(() => hover = v),
        onFocusChange: (v) => setState(() => focus = v),
        onTap: widget.onPick,
        hoverColor: Colors.transparent,
        borderRadius: BorderRadius.circular(24),
        child: RepaintBoundary(
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: target),
            curve: Curves.easeOutCubic,
            duration: motion,
            builder: (_, t, _) => CustomPaint(
              size: Size(widget.height * 1.56, widget.height),
              painter: _FolderArt(t, context.palette),
            ),
          ),
        ),
      ),
    );
  }
}

class _FolderArt extends CustomPainter {
  const _FolderArt(this.open, this.palette);
  final AppPalette palette;
  final double open;
  @override
  bool shouldRepaint(_FolderArt oldDelegate) =>
      open != oldDelegate.open || palette.choice != oldDelegate.palette.choice;

  @override
  void paint(Canvas canvas, Size size) {
    Color color(int code) {
      final original = Color(code);
      if (original.b <= original.r || original.b <= original.g) return original;
      final tone = HSLColor.fromColor(original);
      final target = HSLColor.fromColor(palette.choice.jewel);
      return tone
          .withHue(target.hue)
          .withSaturation(target.saturation)
          .withLightness(
            (tone.lightness * .88 + target.lightness * .10).clamp(0, 1),
          )
          .toColor();
    }

    final scale = size.height / 144;
    canvas.scale(scale);
    canvas.translate(size.width / scale / 2 - 112, 0);
    final t = open;
    Paint fill(int value) => Paint()..color = color(value);
    Paint wash(Rect bounds, int top, int bottom) =>
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [color(top), color(bottom)],
          ).createShader(bounds);
    void tile(double x, double y, double w, double h, double r, Paint paint) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w, h), Radius.circular(r)),
        paint,
      );
    }

    const shade = Rect.fromLTWH(23, 116, 178, 26);
    canvas.drawOval(
      shade,
      Paint()
        ..shader = RadialGradient(
          colors: [color(0x821e98ef), color(0x000e65c3)],
          transform: _Flatten(),
        ).createShader(shade),
    );
    final back = Path()
      ..moveTo(40, 119)
      ..lineTo(37, 50)
      ..quadraticBezierTo(36, 37, 50, 37)
      ..lineTo(81, 37)
      ..cubicTo(91, 37, 91, 46, 102, 46)
      ..lineTo(176, 46)
      ..quadraticBezierTo(188, 46, 187, 58)
      ..lineTo(184, 118)
      ..close();
    canvas.drawPath(back, wash(back.getBounds(), 0xff56c9ff, 0xff186cdb));
    void paper(double x, double y, double angle, int kind) {
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(angle * math.pi / 180);
      final edge = RRect.fromRectAndRadius(
        const Rect.fromLTWH(-30, -38, 60, 76),
        const Radius.circular(6),
      );
      canvas.drawShadow(Path()..addRRect(edge), color(0x770c3258), 3, false);
      canvas.drawRRect(edge, fill(0xffffffff));
      if (kind == 0) {
        canvas.save();
        canvas.clipRRect(edge.deflate(3));
        tile(
          -27,
          -35,
          54,
          67,
          4,
          wash(const Rect.fromLTWH(-27, -35, 54, 52), 0xff56b6ff, 0xffe5f8ff),
        );
        canvas.drawCircle(const Offset(-12, -23), 6, fill(0xffffe495));
        canvas.drawPath(
          Path()
            ..moveTo(-30, 0)
            ..lineTo(6, -20)
            ..lineTo(31, -3)
            ..lineTo(31, 25)
            ..lineTo(-30, 25)
            ..close(),
          fill(0xff5c9fe2),
        );
        canvas.drawPath(
          Path()
            ..moveTo(-30, -15)
            ..quadraticBezierTo(-18, -16, 2, -1)
            ..lineTo(28, -9)
            ..lineTo(28, 28)
            ..lineTo(-30, 28)
            ..close(),
          fill(0xff257cd1),
        );
        canvas.restore();
      } else if (kind == 1) {
        tile(-21, -28, 23, 4, 2, fill(0xff6485d4));
        for (int i = 0; i < 5; i++) {
          tile(-21, -18 + i * 7, i == 3 ? 27 : 41, 3, 1.5, fill(0xffc5d4e7));
        }
      } else {
        final frame = const Rect.fromLTWH(-27, -35, 54, 67);
        tile(-27, -35, 54, 67, 4, wash(frame, 0xffff9e79, 0xfff22e67));
        final white = fill(0xffffffff);
        tile(-8, -23, 2.7, 17, 1, white);
        tile(7, -26, 2.7, 17, 1, white);
        canvas.drawPath(
          Path()
            ..moveTo(-8, -25)
            ..lineTo(9.7, -29)
            ..lineTo(9.7, -23)
            ..lineTo(-8, -19)
            ..close(),
          white,
        );
        canvas.drawOval(const Rect.fromLTWH(-15, -10, 9.7, 7), white);
        canvas.drawOval(const Rect.fromLTWH(0, -13, 9.7, 7), white);
      }
      canvas.restore();
    }

    paper(112, 55 - 14 * t, 3 - 5 * t, 1);
    paper(73 - 11 * t, 67 - 15 * t, -14 - 7 * t, 0);
    paper(153 + 11 * t, 68 - 15 * t, 14 + 7 * t, 2);
    final y = 64 + 16 * t;
    final front = Path()
      ..moveTo(42 - 9 * t, y)
      ..lineTo(91, y)
      ..cubicTo(103, y, 102, y + 7, 114, y + 7)
      ..lineTo(182 + 9 * t, y + 7)
      ..quadraticBezierTo(196 + 9 * t, y + 7, 194 + 9 * t, y + 20)
      ..lineTo(185, 117)
      ..quadraticBezierTo(183, 129, 170, 129)
      ..lineTo(55, 129)
      ..quadraticBezierTo(42, 129, 40, 117)
      ..lineTo(30 - 9 * t, y + 14)
      ..quadraticBezierTo(28 - 9 * t, y, 42 - 9 * t, y)
      ..close();
    canvas.drawShadow(front, color(0x55033482), 4, false);
    final bounds = front.getBounds();
    canvas.drawPath(
      front,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            color(0xdba3ebff),
            color(0xe03daffe),
            color(0xf30978f4),
            color(0xff0053dd),
            color(0xff53cafa),
          ],
          stops: [0, .18, .65, .925, 1],
        ).createShader(bounds),
    );
    canvas.save();
    canvas.clipPath(front);
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = LinearGradient(
          colors: [
            color(0xff177fff),
            color(0xacc4f9ff),
            color(0x00bcecff),
            color(0x004689ff),
            color(0x80a4f6ff),
            color(0xca0055df),
          ],
          stops: [0, .05, .13, .87, .95, 1],
        ).createShader(bounds),
    );
    canvas.drawPath(
      front,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 8
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            color(0xaaffffff),
            color(0x26ffffff),
            color(0x1cffffff),
            color(0x7bffffff),
          ],
        ).createShader(bounds),
    );
    canvas.restore();
    canvas.drawPath(
      front,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color(0xffffffff), color(0xff0079ef)],
        ).createShader(front.getBounds()),
    );
    canvas.translate(112, 96 + 9 * t);
    canvas.scale(1 - .19 * t);
    final arrow = Path()
      ..moveTo(-10, 0)
      ..lineTo(0, -10)
      ..lineTo(10, 0)
      ..moveTo(0, -9)
      ..lineTo(0, 12);
    canvas.drawPath(
      arrow,
      fill(0xeeffffff)
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 4.6,
    );
  }
}

class _Flatten extends GradientTransform {
  const _Flatten();
  @override
  Matrix4 transform(Rect bounds, {TextDirection? textDirection}) =>
      Matrix4.identity()
        ..translateByDouble(bounds.center.dx, 0, 0, 1)
        ..scaleByDouble(bounds.width / bounds.height, 1, 1, 1)
        ..translateByDouble(-bounds.center.dx, 0, 0, 1);
}

/// Low-contrast rings recall a local wireless signal. Cached independently of
/// the hover animation and never painted into the rounded corners.
class DropWaves extends CustomPainter {
  const DropWaves(this.color, this.y);
  final Color color;
  final double y;
  @override
  bool shouldRepaint(DropWaves oldDelegate) =>
      oldDelegate.color != color || oldDelegate.y != y;
  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, y);
    final radius = math.min(size.width * .58, 300.0);
    canvas.clipRRect(
      RRect.fromRectAndRadius(
        (Offset.zero & size).deflate(2),
        const Radius.circular(20),
      ),
    );
    final halo = Rect.fromCenter(
      center: center,
      width: radius * 2,
      height: radius * 2,
    );
    canvas.drawRect(
      halo,
      Paint()
        ..shader = RadialGradient(
          colors: [color.withValues(alpha: .125), color.withValues(alpha: 0)],
        ).createShader(halo),
    );
    // Static, clipped ridgelines. The animated folder repaints independently.
    const profile = [
      0.49,
      0.45,
      0.46,
      0.38,
      0.39,
      0.27,
      0.32,
      0.30,
      0.36,
      0.41,
      0.43,
      0.42,
      0.45,
      0.49,
      0.42,
      0.44,
      0.34,
      0.35,
      0.23,
      0.24,
      0.12,
      0.21,
      0.23,
      0.30,
      0.29,
      0.34,
      0.38,
    ];
    final w = size.width, h = size.height;
    for (int i = 0; i < 3; i++) {
      final ridge = Path()..moveTo(0, h);
      for (int j = 0; j < profile.length; j++) {
        final x = j / (profile.length - 1);
        final index = i == 1 ? profile.length - 1 - j : j;
        final level = profile[index] * (1 - i * .17) + i * .135;
        ridge.lineTo(x * w, h * level);
      }
      ridge
        ..lineTo(w, h)
        ..close();
      canvas.drawPath(
        ridge,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              color.withValues(alpha: .135 - i * .018),
              color.withValues(alpha: 0),
            ],
          ).createShader(Rect.fromLTWH(0, h * (.12 + i * .135), w, h * .40)),
      );
    }
  }
}

/// Keep file-type lookups out of progress rebuilds, even on network drives.
class DraftIcon extends StatefulWidget {
  const DraftIcon({super.key, required this.path});
  final String path;
  @override
  State<DraftIcon> createState() => _DraftIconState();
}

class _DraftIconState extends State<DraftIcon> {
  late final isFolder = FileSystemEntity.isDirectory(widget.path);
  @override
  Widget build(BuildContext context) => FutureBuilder<bool>(
    future: isFolder,
    builder: (_, snapshot) => Icon(
      snapshot.data == true
          ? Icons.folder_rounded
          : Icons.insert_drive_file_outlined,
      color: context.palette.accent,
    ),
  );
}
