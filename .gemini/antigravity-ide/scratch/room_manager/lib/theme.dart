import 'package:flutter/material.dart';

/// Content never grows wider than this in single-column layouts.
const double kContentWidth = 480;

/// Horizontal page margin.
const double kPagePadding = 20;

/// Colors of the "stage": the solid panel that holds the music. It is the only
/// strongly colored surface in the app, so the player is always what you see
/// first.
@immutable
class StageColors extends ThemeExtension<StageColors> {
  const StageColors({
    required this.background,
    required this.foreground,
    required this.muted,
    required this.track,
    required this.control,
    required this.onControl,
  });

  final Color background;
  final Color foreground;

  /// Secondary text.
  final Color muted;

  /// Unplayed part of the seek bar.
  final Color track;

  /// Fill and icon of the main button.
  final Color control;
  final Color onControl;

  static const light = StageColors(
    background: Color(0xFF6D1B44),
    foreground: Color(0xFFFFFFFF),
    muted: Color(0xFFE8C3D4),
    track: Color(0xFF934C6E),
    control: Color(0xFFFFFFFF),
    onControl: Color(0xFF6D1B44),
  );

  static const dark = StageColors(
    background: Color(0xFF47142E),
    foreground: Color(0xFFFFEFF5),
    muted: Color(0xFFDDB2C6),
    track: Color(0xFF7A3F5B),
    control: Color(0xFFF5A9C9),
    onControl: Color(0xFF47142E),
  );

  /// The stage colors of the current theme (falls back to the brightness when
  /// the app theme is not installed, as in widget tests).
  static StageColors of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<StageColors>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  @override
  StageColors copyWith() => this;

  @override
  StageColors lerp(StageColors? other, double t) {
    if (other == null) return this;
    return StageColors(
      background: Color.lerp(background, other.background, t)!,
      foreground: Color.lerp(foreground, other.foreground, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
      track: Color.lerp(track, other.track, t)!,
      control: Color.lerp(control, other.control, t)!,
      onControl: Color.lerp(onControl, other.onControl, t)!,
    );
  }
}

/// The app theme for [brightness].
ThemeData buildAppTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF8A2456),
    brightness: brightness,
  ).copyWith(
    primary: dark ? const Color(0xFFF5A9C9) : const Color(0xFF8A2456),
    onPrimary: dark ? const Color(0xFF47142E) : Colors.white,
    surface: dark ? const Color(0xFF161115) : const Color(0xFFFAF8FA),
    onSurface: dark ? const Color(0xFFF3EBF0) : const Color(0xFF231A20),
    onSurfaceVariant: dark ? const Color(0xFFB5A7B0) : const Color(0xFF6B5F68),
    // Quiet fills: fields, tonal buttons, avatars.
    surfaceContainerHighest:
        dark ? const Color(0xFF2B2329) : const Color(0xFFEFEAEE),
    outlineVariant: dark ? const Color(0xFF3A3037) : const Color(0xFFE2DAE0),
  );

  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: 'Figtree',
    scaffoldBackgroundColor: scheme.surface,
  );
  final text = base.textTheme;
  final buttonShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(16),
  );
  const buttonText = TextStyle(
    fontFamily: 'Figtree',
    fontSize: 16,
    fontWeight: FontWeight.w600,
  );

  return base.copyWith(
    extensions: [dark ? StageColors.dark : StageColors.light],
    textTheme: text.copyWith(
      displayMedium: text.displayMedium
          ?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -1.5),
      headlineSmall: text.headlineSmall
          ?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.3),
      titleLarge: text.titleLarge
          ?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.2),
      titleMedium:
          text.titleMedium?.copyWith(fontWeight: FontWeight.w600, letterSpacing: 0),
      bodyLarge: text.bodyLarge?.copyWith(letterSpacing: 0),
      bodyMedium: text.bodyMedium?.copyWith(letterSpacing: 0),
      bodySmall: text.bodySmall?.copyWith(fontSize: 13, letterSpacing: 0),
    ),
    appBarTheme: AppBarTheme(
      centerTitle: false,
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      titleSpacing: 4,
      titleTextStyle: text.titleLarge?.copyWith(
        fontSize: 20,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.2,
        color: scheme.onSurface,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 54),
        shape: buttonShape,
        textStyle: buttonText,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 48),
        shape: buttonShape,
        textStyle: buttonText,
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 48),
        shape: buttonShape,
        textStyle: buttonText.copyWith(fontSize: 14),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerHighest,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: scheme.primary, width: 2),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      linearTrackColor: scheme.surfaceContainerHighest,
      linearMinHeight: 6,
      borderRadius: BorderRadius.circular(3),
    ),
  );
}
