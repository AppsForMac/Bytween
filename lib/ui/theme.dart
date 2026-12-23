import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import 'glass.dart';
import 'collection.dart';

// Fallback colors for low-glare surfaces without a theme context.
const ink = Color(0xff0c1425);
const panel = Color(0xff172338);
const line = Color(0xff35465f);
const text = Color(0xfff2f6ff);
const muted = Color(0xffb3c3db);
const accent = Color(0xffa7b5ff);
const teal = Color(0xff54e7ca);

class AppPalette extends ThemeExtension<AppPalette> {
  AppPalette(this.choice, bool dark)
    : ink = choice == Collection.ember
          ? (dark ? Colors.black : const Color(0xfff5f5f5))
          : dark
          ? Color.lerp(Colors.black, choice.base, .47)!
          : Color.lerp(Colors.white, choice.jewel, .065)!,
      panel = choice == Collection.ember && dark
          ? const Color(0xff191919)
          : dark
          ? Color.lerp(choice.base, Colors.black, .14)!
          : Colors.white,
      line = choice == Collection.ember
          ? (dark ? const Color(0xff404040) : const Color(0xffdedede))
          : dark
          ? Color.lerp(choice.base, choice.dark, .25)!
          : Color.lerp(Colors.white, choice.light, .24)!,
      text = dark ? Color.lerp(Colors.white, choice.dark, .07)! : choice.base,
      muted = choice == Collection.ember
          ? (dark ? const Color(0xffb3b3b3) : const Color(0xff606060))
          : dark
          ? Color.lerp(Colors.white, choice.base, .25)!
          : Color.lerp(choice.base, Colors.white, .18)!,
      accent = dark ? choice.dark : choice.light,
      teal = dark ? const Color(0xff65e5bd) : const Color(0xff006449),
      amber = dark ? const Color(0xffffc86a) : const Color(0xff894400),
      bad = dark ? const Color(0xffffa19c) : const Color(0xffac211e);
  final Collection choice;
  final Color ink, panel, line, text, muted, accent, teal, amber, bad;
  @override
  AppPalette copyWith() => this;
  @override
  AppPalette lerp(covariant AppPalette? other, double t) =>
      other == null || t < .5 ? this : other;
}

final night = AppPalette(Collection.initial, true);
final day = AppPalette(Collection.initial, false);

Duration responseTime(BuildContext context, [int ms = 180]) =>
    MediaQuery.disableAnimationsOf(context)
    ? Duration.zero
    : Duration(milliseconds: ms);

extension PaletteContext on BuildContext {
  AppPalette get palette =>
      Theme.of(this).extension<AppPalette>() ??
      (Theme.of(this).brightness == Brightness.light ? day : night);
}

// Cache each palette in both brightness modes. ThemeData depends on the
// platform as well, including the typography and page transitions.
final _themes = <(Collection, Brightness, TargetPlatform), ThemeData>{};

ThemeData bytweenTheme({
  Brightness brightness = Brightness.dark,
  Collection? collection,
}) => _themes.putIfAbsent((
  collection ?? Collection.initial,
  brightness,
  defaultTargetPlatform,
), () => _buildTheme(brightness: brightness, collection: collection));

// Animate only the foreground. The hit area and surrounding layout never
// change as the pointer crosses a control or the press is released.
Widget _pressFeedback(
  BuildContext context,
  Set<WidgetState> states,
  Widget? child,
) {
  final down =
      states.contains(WidgetState.pressed) &&
      !states.contains(WidgetState.disabled);
  if (MediaQuery.disableAnimationsOf(context)) return child!;
  return AnimatedScale(
    duration: Duration(milliseconds: down ? 65 : 115),
    curve: Curves.easeOutCubic,
    scale: down ? .975 : 1,
    child: child,
  );
}

ThemeData _buildTheme({
  required Brightness brightness,
  Collection? collection,
}) {
  final c = AppPalette(
    collection ?? Collection.initial,
    brightness == Brightness.dark,
  );
  final dark = brightness == Brightness.dark;
  const radii = BorderRadius.all(Radius.circular(12));
  final base = ThemeData(
    fontFamily: 'Geist',
    extensions: [c],
    splashFactory: NoSplash.splashFactory,
    hoverColor: c.accent.withValues(alpha: .065),
    disabledColor: c.muted.withValues(alpha: .52),
    dividerColor: c.line,
    focusColor: c.accent.withValues(alpha: .20),
    brightness: brightness,
    colorScheme:
        ColorScheme.fromSeed(
          seedColor: c.accent,
          brightness: brightness,
        ).copyWith(
          primary: c.accent,
          tertiary: c.choice == Collection.ember
              ? (dark ? const Color(0xffff9184) : const Color(0xffae2216))
              : null,
          onPrimary: dark ? c.ink : Colors.white,
          surface: c.panel,
          onSurface: c.text,
          surfaceContainer: c.panel,
          surfaceTint: Colors.transparent,
          primaryContainer: c.accent.withValues(alpha: .13),
          onPrimaryContainer: c.accent,
          secondaryContainer: Color.alphaBlend(
            c.accent.withValues(alpha: .10),
            c.panel,
          ),
          onSecondaryContainer: c.accent,
          surfaceContainerHighest: Color.lerp(c.panel, c.accent, .09)!,
          secondary: c.teal,
          onSecondary: dark ? c.ink : Colors.white,
          outline: c.line,
          onSurfaceVariant: c.muted,
          error: c.bad,
        ),
    scaffoldBackgroundColor: c.ink,
  );
  final mono = c.choice == Collection.ember;
  final shape = mono
      ? const StadiumBorder()
      : const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(14)),
        );
  final label = base.textTheme.labelLarge!.copyWith(
    fontSize: 14,
    fontWeight: FontWeight.w600,
    letterSpacing: -.15,
  );
  return base.copyWith(
    textTheme: base.textTheme.copyWith(
      headlineLarge: base.textTheme.headlineLarge!.copyWith(
        fontSize: 29,
        height: 1.14,
        letterSpacing: -1.05,
        fontWeight: FontWeight.w700,
        color: c.text,
      ),
      titleLarge: base.textTheme.titleLarge!.copyWith(
        fontSize: 17,
        letterSpacing: -.45,
        fontWeight: FontWeight.w600,
        color: c.text,
      ),
      titleMedium: base.textTheme.titleMedium!.copyWith(
        fontSize: 15,
        letterSpacing: -.2,
        fontWeight: FontWeight.w500,
        color: c.text,
      ),
      bodyLarge: base.textTheme.bodyLarge!.copyWith(
        fontSize: 15,
        letterSpacing: -.22,
        fontWeight: FontWeight.w500,
        color: c.text,
      ),
      bodyMedium: base.textTheme.bodyMedium!.copyWith(
        fontSize: 14,
        height: 1.38,
        letterSpacing: -.12,
        color: c.text,
      ),
      labelLarge: label.copyWith(color: c.text),
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 66,
      elevation: 0,
      indicatorColor: Colors.transparent,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => TextStyle(
          fontSize: 11,
          fontFamily: 'Geist',
          fontWeight: FontWeight.w600,
          color: states.contains(WidgetState.selected) ? c.accent : c.muted,
        ),
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          size: 23,
          color: states.contains(WidgetState.selected) ? c.accent : c.muted,
        ),
      ),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: c.muted,
      selectedColor: mono
          ? (dark ? const Color(0xffff9184) : const Color(0xffae2216))
          : null,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.panel,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.panel,
      modalBackgroundColor: c.panel,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        animationDuration: const Duration(milliseconds: 105),
        foregroundBuilder: _pressFeedback,
        minimumSize: const Size(0, 42),
        backgroundBuilder: (context, states, child) {
          if (mono ||
              states.contains(WidgetState.disabled) ||
              MediaQuery.highContrastOf(context)) {
            return child!;
          }
          return DecoratedBox(
            decoration: const BoxDecoration(
              borderRadius: BorderRadius.all(Radius.circular(14)),
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: [0, .08, .74, 1],
                colors: [
                  Color(0x4affffff),
                  Color(0x21ffffff),
                  Color(0x00000000),
                  Color(0x14000000),
                ],
              ),
            ),
            child: child,
          );
        },
        shape: shape,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        iconSize: 18,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        animationDuration: const Duration(milliseconds: 105),
        foregroundBuilder: _pressFeedback,
        foregroundColor: c.accent,
        backgroundColor: c.panel.withValues(alpha: dark ? .82 : .76),
        minimumSize: const Size(0, 42),
        shape: shape,
        side: BorderSide(color: c.line),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        iconSize: 18,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        animationDuration: const Duration(milliseconds: 105),
        foregroundBuilder: _pressFeedback,
        iconSize: 17,
        shape: shape,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Color.lerp(c.panel, c.accent, .09)!,
      border: const OutlineInputBorder(
        borderRadius: radii,
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: radii,
        borderSide: BorderSide(color: c.accent, width: 1.5),
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: c.accent,
      linearTrackColor: c.line,
    ),
    dividerTheme: DividerThemeData(color: c.line, space: 1, thickness: .7),
  );
}

class BrandMark extends StatelessWidget {
  const BrandMark({super.key, required this.size});

  final double size;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(size * .24),
    child: Image.asset(
      'assets/brand/mark.png',
      width: size,
      height: size,
      cacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).ceil().clamp(
        1,
        1024,
      ),
      filterQuality: FilterQuality.medium,
      excludeFromSemantics: true,
    ),
  );
}

class Surface extends StatelessWidget {
  const Surface({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
  });
  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: glassPane(context),
    child: Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(18),
      child: Padding(padding: padding, child: child),
    ),
  );
}

class PageTitle extends StatelessWidget {
  const PageTitle(this.title, this.subtitle, {super.key, this.action});
  final String title;
  final String subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: Theme.of(context).textTheme.headlineLarge,
            ),
          ),
          if (action != null) ...[const SizedBox(width: 10), action!],
        ],
      ),
      if (subtitle.isNotEmpty) ...[
        const SizedBox(height: 3),
        Text(subtitle, style: TextStyle(color: context.palette.muted)),
      ],
    ],
  );
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.title, {super.key, this.trailing});
  final String title;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Text(title, style: Theme.of(context).textTheme.titleLarge),
      ),
      ?trailing,
    ],
  );
}

class StatusBadge extends StatelessWidget {
  const StatusBadge(this.label, {super.key, this.color, this.icon});
  final String label;
  final Color? color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final color = this.color ?? context.palette.teal;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .1),
        borderRadius: BorderRadius.circular(30),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
