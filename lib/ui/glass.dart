import 'theme.dart';

import 'package:material_ui/material_ui.dart';

/// A single stationary layer under the navigation and content. Keep it out
/// of progress repaints and avoid sampling the screen behind each control.
class GlassBackdrop extends StatelessWidget {
  const GlassBackdrop({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    if (MediaQuery.highContrastOf(context)) {
      return ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: child,
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: CustomPaint(
            isComplex: true,
            painter: _Sky(
              Theme.of(context).brightness == Brightness.dark,
              context.palette,
            ),
          ),
        ),
        child,
      ],
    );
  }
}

class _Sky extends CustomPainter {
  const _Sky(this.dark, this.c);
  final AppPalette c;
  final bool dark;
  @override
  bool shouldRepaint(_Sky oldDelegate) =>
      oldDelegate.dark != dark || c.choice != oldDelegate.c.choice;
  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final w = size.width, h = size.height;
    void layer(Gradient gradient) => canvas.drawRect(
      bounds,
      Paint()..shader = gradient.createShader(bounds),
    );
    layer(
      LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color.lerp(c.ink, c.choice.jewel, dark ? .09 : .12)!,
          c.ink,
          Color.lerp(c.ink, c.choice.jewel, dark ? .065 : .14)!,
        ],
        stops: const [0, .46, 1],
      ),
    );
    void glow(double x, double y, double radius, Color color) {
      layer(
        RadialGradient(
          center: Alignment(x, y),
          radius: radius,
          colors: [color, color.withValues(alpha: 0)],
        ),
      );
    }

    final tint = c.choice.jewel;
    glow(-1, -1, .85, tint.withValues(alpha: dark ? .30 : .19));
    glow(.9, -.9, .72, c.choice.dark.withValues(alpha: dark ? .15 : .22));
    glow(-.85, .95, .78, tint.withValues(alpha: .16));
    glow(.89, .9, .67, tint.withValues(alpha: .11));
    // Soft bands of colour at the edges suggest a horizon through the glass.
    // Only the silhouette masks soften, once per size or brightness change.
    for (final mirror in [false, true]) {
      canvas.save();
      if (mirror) {
        canvas.translate(w, h * .08);
        canvas.scale(-1, 1);
      }
      final span = w * (mirror ? .40 : .54);
      for (int i = 0; i < 3; i++) {
        final y = h * (.38 + i * .125);
        final depth = h * (.34 - i * .065);
        final path = Path()
          ..moveTo(-60, y)
          ..cubicTo(
            span * .14,
            y - depth * .17,
            span * .16,
            y + depth * .52,
            span * .33,
            y + depth * .46,
          )
          ..cubicTo(
            span * .52,
            y + depth * .39,
            span * .59,
            y + depth,
            span,
            y + depth,
          )
          ..lineTo(span, h + 48)
          ..lineTo(-60, h + 48)
          ..close();

        canvas.drawPath(
          path,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [
                tint.withValues(alpha: (mirror ? .08 : .16) * (dark ? .62 : 1)),
                tint.withValues(alpha: 0),
              ],
            ).createShader(Rect.fromLTWH(0, 0, span, h))
            ..maskFilter = MaskFilter.blur(
              BlurStyle.normal,
              (h * .017).clamp(5, 18),
            ),
        );
      }
      canvas.restore();
    }
  }
}

BoxDecoration glassPane(
  BuildContext context, {
  double radius = 18,
  bool raised = false,
  bool active = false,
}) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  final contrast = MediaQuery.highContrastOf(context);
  final tint = Theme.of(context).colorScheme.primary;
  final highlights = dark
      ? [
          Color.lerp(context.palette.panel, tint, .15)!.withValues(alpha: .77),
          context.palette.panel.withValues(alpha: .56),
          Color.lerp(context.palette.panel, tint, .07)!.withValues(alpha: .65),
        ]
      : const [Color(0xf5ffffff), Color(0x94ffffff), Color(0xcaffffff)];
  return BoxDecoration(
    color: contrast ? Theme.of(context).colorScheme.surface : null,
    gradient: contrast
        ? null
        : LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: active
                ? highlights
                      .map(
                        (c) => Color.alphaBlend(tint.withValues(alpha: .12), c),
                      )
                      .toList()
                : highlights,
          ),
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(
      color: active
          ? tint
          : contrast
          ? Theme.of(context).colorScheme.onSurface
          : dark
          ? tint.withValues(alpha: .32)
          : const Color(0xf4ffffff),
      width: 1,
    ),
    boxShadow: contrast
        ? null
        : [
            BoxShadow(
              color: dark ? const Color(0x26040b1b) : const Color(0x12232127),
              offset: Offset(0, raised ? 9 : 3),
              blurRadius: raised ? 25 : 10,
              spreadRadius: raised ? -7 : -3,
            ),
            const BoxShadow(
              color: Color(0x15171921),
              offset: Offset(0, 1),
              blurRadius: 2,
              spreadRadius: -1,
            ),
          ],
  );
}
