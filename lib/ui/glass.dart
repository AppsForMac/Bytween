import 'dart:ui' as ui show Image, PictureRecorder;

import 'theme.dart';
import 'collection.dart';

import 'package:material_ui/material_ui.dart';

/// A single stationary layer under the navigation and content. Keep it out
/// of progress repaints and avoid sampling the screen behind each control.
class GlassBackdrop extends StatelessWidget {
  const GlassBackdrop({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    if (context.palette.choice == Collection.ember ||
        MediaQuery.highContrastOf(context)) {
      return ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: child,
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: switch (Theme.of(context).platform) {
            TargetPlatform.macOS ||
            TargetPlatform.windows ||
            TargetPlatform.linux => const _DesktopSky(),
            _ => CustomPaint(
              isComplex: true,
              painter: _Sky(
                Theme.of(context).brightness == Brightness.dark,
                context.palette,
              ),
            ),
          },
        ),
        child,
      ],
    );
  }
}

/// A repaint boundary retains drawing commands, but software renderers
/// can still replay the six blurred paths and gradients for every frame.
/// Cache just the soft background, never controls, text or foreground art.
class _DesktopSky extends StatefulWidget {
  const _DesktopSky();
  @override
  State<_DesktopSky> createState() => _DesktopSkyState();
}

class _DesktopSkyState extends State<_DesktopSky> {
  ui.Image? _image;
  Size? _size;
  _Sky? _painter;

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sky = _Sky(
      Theme.of(context).brightness == Brightness.dark,
      context.palette,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final bounds = constraints.biggest;
        if (!bounds.isFinite || bounds.isEmpty) return const SizedBox.shrink();
        // Round up during live resize. Limit the longest side to 384 pixels
        // regardless of the device pixel ratio, including on 4K displays.
        final size = Size(
          (bounds.width / 32).ceil() * 32.0,
          (bounds.height / 32).ceil() * 32.0,
        );
        if (_size != size || _painter == null || sky.shouldRepaint(_painter!)) {
          final scale = (384 / size.longestSide).clamp(0.0, 0.5);
          final width = (size.width * scale).round().clamp(1, 384);
          final height = (size.height * scale).round().clamp(1, 384);
          final recorder = ui.PictureRecorder();
          final canvas = Canvas(recorder)
            ..scale(width / size.width, height / size.height);
          sky.paint(canvas, size);
          final picture = recorder.endRecording();
          try {
            final image = picture.toImageSync(width, height);
            _image?.dispose();
            _image = image;
            _size = size;
            _painter = sky;
          } finally {
            picture.dispose();
          }
        }
        return RawImage(
          image: _image,
          fit: BoxFit.fill,
          filterQuality: FilterQuality.low,
        );
      },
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
  if (context.palette.choice == Collection.ember && !contrast) {
    return BoxDecoration(
      color: context.palette.panel,
      borderRadius: BorderRadius.circular(radius * 1.25),
      border: Border.all(
        color: active
            ? Theme.of(context).colorScheme.tertiary
            : context.palette.line,
        width: active ? 1.5 : 1,
      ),
    );
  }
  // Windows can fall back to a CPU renderer. Avoid blurred shadows and
  // layered alpha gradients on every visible list card during a scroll.
  if (!contrast && Theme.of(context).platform == TargetPlatform.windows) {
    final panel = context.palette.panel;
    return BoxDecoration(
      color: Color.alphaBlend(
        tint.withValues(alpha: active ? .13 : .035),
        panel,
      ),
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: active ? tint : context.palette.line),
    );
  }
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
    // Linux can use Mesa software rendering. Avoid two blurred masks per
    // panel there, while keeping the outline, fill and focus indicator.
    boxShadow: contrast || Theme.of(context).platform == TargetPlatform.linux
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
