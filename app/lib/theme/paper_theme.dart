import 'package:flutter/material.dart';

/// Teletine · 奶油、薄荷和栗色。
class PaperPalette {
  const PaperPalette({
    required this.isDark,
    required this.paper,
    required this.sky,
    required this.card,
    required this.line,
    required this.ink,
    required this.muted,
    required this.accent,
    required this.accentSoft,
    required this.grainAsset,
  });

  final bool isDark;
  final Color paper, sky;
  final Color card;
  final Color line;
  final Color ink;
  final Color muted;
  final Color accent;
  final Color accentSoft;
  final String grainAsset;

  // Each companion owns its accent, sky and tinted reading surface.
  static const _tones = {
    'wheat': (0xff236353, 0xffffedbd, 0xffeef2dd, 0xff393727),
    'taro': (0xff73529a, 0xffe8ddff, 0xfff0ebfa, 0xff39304c),
    'blueberry': (0xff335da8, 0xffc6dfff, 0xffe6eeff, 0xff293f64),
    'bun': (0xff923e52, 0xffffdac4, 0xffffeee5, 0xff503036),
    'bingbing': (0xff805028, 0xffffe19a, 0xffe4ebca, 0xff4b3627),
  };
  static final _schemes = <(Brightness, String), ColorScheme>{};
  static ColorScheme scheme(Brightness brightness, [String id = 'wheat']) =>
      _schemes.putIfAbsent((brightness, id), () {
        final t = _tones[id] ?? _tones['wheat']!;
        final dark = brightness == Brightness.dark;
        final seed = Color(t.$1);
        final base = ColorScheme.fromSeed(
          seedColor: seed,
          brightness: brightness,
        );
        final meadow = id == 'bingbing';
        final paper = dark && meadow
            ? const Color(0xff222f26)
            : dark
            ? Color.lerp(base.surface, Color(t.$4), .32)!
            : Color(t.$3);
        return base.copyWith(
          primary: dark ? base.primary : seed,
          tertiaryContainer: Color(dark ? t.$4 : t.$2),
          surfaceContainerLow: paper,
          surfaceContainerLowest: dark
              ? base.surfaceContainerLowest
              : meadow
              ? const Color(0xfffffaf0)
              : Color.lerp(paper, Colors.white, .69),
          surfaceContainerHigh: dark
              ? meadow
                    ? const Color(0xff383129)
                    : Color.lerp(paper, Color(t.$4), .42)
              : base.surfaceContainerHigh,
        );
      });
  static PaperPalette fromSeed(Brightness brightness, [String id = 'wheat']) =>
      fromScheme(scheme(brightness, id));
  static PaperPalette fromScheme(ColorScheme colors) {
    final dark = colors.brightness == Brightness.dark;
    return PaperPalette(
      isDark: dark,
      sky: colors.tertiaryContainer,
      paper: colors.surfaceContainerLow,
      card: dark ? colors.surfaceContainerHigh : colors.surfaceContainerLowest,
      ink: colors.onSurface,
      muted: colors.onSurfaceVariant,
      line: colors.outlineVariant,
      accent: colors.primary,
      accentSoft: colors.secondaryContainer,
      grainAsset: dark
          ? 'assets/images/grain-dark.png'
          : 'assets/images/grain.png',
    );
  }

  static ThemeData theme(Brightness brightness, [String id = 'wheat']) =>
      ThemeData(
        useMaterial3: true,
        shadowColor: Colors.transparent,
        applyElevationOverlayColor: false,
        bottomSheetTheme: const BottomSheetThemeData(
          elevation: 0,
          modalElevation: 0,
          shadowColor: Colors.transparent,
        ),
        dialogTheme: const DialogThemeData(elevation: 0),
        popupMenuTheme: const PopupMenuThemeData(elevation: 0),
        colorScheme: scheme(brightness, id),
        scaffoldBackgroundColor: scheme(brightness, id).surfaceContainerLow,
      );

  static PaperPalette of(BuildContext context) {
    return fromScheme(Theme.of(context).colorScheme);
  }

  TextStyle headStyle({double size = 23}) => TextStyle(
    fontFamily: 'sans-serif',
    fontSize: size,
    fontWeight: FontWeight.w800,
    letterSpacing: 0.4,
    color: ink,
    height: 1.2,
  );

  TextStyle serifStyle({
    double size = 14,
    Color? color,
    FontWeight weight = FontWeight.w400,
    double height = 1.5,
    TextDecoration? decoration,
  }) => TextStyle(
    fontFamily: 'sans-serif',
    fontSize: size,
    fontWeight: weight,
    color: color ?? ink,
    height: height,
    decoration: decoration,
    decorationColor: color ?? muted,
  );

  TextStyle typeStyle({
    double size = 11.5,
    Color? color,
    FontWeight weight = FontWeight.w400,
    double letterSpacing = 0.6,
    double height = 1.35,
  }) => TextStyle(
    fontFamily: 'sans-serif',
    fontSize: size,
    fontWeight: weight,
    letterSpacing: letterSpacing,
    color: color ?? muted,
    height: height,
  );
}

/// Paper-grain textured background surface matching `background: var(--card) var(--grain)`.
class PaperGrainSurface extends StatelessWidget {
  const PaperGrainSurface({
    super.key,
    required this.palette,
    required this.child,
    this.useCardColor = true,
  });

  final PaperPalette palette;
  final Widget child;
  final bool useCardColor;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: useCardColor ? palette.card : palette.paper,
        image: DecorationImage(
          image: AssetImage(palette.grainAsset),
          repeat: ImageRepeat.repeat,
          fit: BoxFit.none,
          opacity: 0.18,
        ),
      ),
      child: child,
    );
  }
}

/// Hairline editorial button matching `.voice button` & `.sbar button` in index.html.
class HairlineButton extends StatelessWidget {
  const HairlineButton({
    super.key,
    required this.label,
    required this.palette,
    this.onPressed,
    this.secondary = false,
    this.filled = false,
    this.compact = false,
  });

  final String label;
  final PaperPalette palette;
  final VoidCallback? onPressed;
  final bool secondary;
  final bool filled;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final borderColor = secondary ? palette.line : palette.accent;
    final textColor = filled
        ? palette.card
        : (secondary ? palette.muted : palette.accent);
    final bg = filled ? palette.accent : Colors.transparent;

    return GestureDetector(
      onTap: onPressed,
      behavior: HitTestBehavior.opaque,
      child: Opacity(
        opacity: enabled ? 1.0 : 0.45,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 11 : 17,
            vertical: compact ? 7 : 11,
          ),
          decoration: BoxDecoration(
            color: bg,
            border: Border.all(color: borderColor, width: 1),
            borderRadius: BorderRadius.circular(28),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: palette.typeStyle(
              size: compact ? 12 : 14,
              weight: FontWeight.w700,
              color: textColor,
              letterSpacing: 0.4,
            ),
          ),
        ),
      ),
    );
  }
}

/// Solid, circular backing for controls throughout the Android interface.
class RoundGlyph extends StatelessWidget {
  const RoundGlyph(
    this.icon, {
    super.key,
    required this.fill,
    required this.ink,
    this.size = 38,
  });
  final IconData icon;
  final Color fill, ink;
  final double size;
  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(color: fill, shape: BoxShape.circle),
    alignment: Alignment.center,
    child: Icon(icon, color: ink, size: size * .55),
  );
}
