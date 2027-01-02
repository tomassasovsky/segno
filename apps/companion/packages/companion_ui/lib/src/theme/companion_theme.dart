import 'package:companion_ui/src/theme/companion_colors.dart';
import 'package:companion_ui/src/theme/companion_scale.dart';
import 'package:companion_ui/src/theme/companion_slider_look.dart';
import 'package:companion_ui/src/theme/companion_spacing.dart';
import 'package:companion_ui/src/theme/companion_type.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// The app's one look, at the size the design is drawn in. It is dark on every
/// device: it is used on stage.
///
/// It stays the same one, as the app fades over to a new theme. There is one
/// for each platform, as a theme keeps the platform it was made on, and tests
/// that share a process run on several.
ThemeData get companionTheme => _themes[defaultTargetPlatform] ??=
    companionThemeAt(const CompanionScale(1));

final Map<TargetPlatform, ThemeData> _themes = {};

/// The look at [scale].
ThemeData companionThemeAt(CompanionScale scale) {
  final colors = CompanionColors();
  return ThemeData(
    colorScheme: ColorScheme.dark(
      primary: colors.ink,
      onPrimary: colors.onInk,
      surface: const Color(0xFF111116),
      surfaceContainerLowest: colors.well,
      surfaceContainerHighest: colors.raised,
      onSurface: colors.ink,
      onSurfaceVariant: colors.sub,
      error: colors.error,
    ),
    extensions: [
      colors,
      scale,
      CompanionType(scale),
      CompanionSpacing(scale),
      CompanionSliderLook(scale),
    ],
    // The page's ground is behind the navigator.
    scaffoldBackgroundColor: Colors.transparent,
    focusColor: colors.focus.withValues(alpha: .5),
    highlightColor: colors.pressed,
    splashFactory: NoSplash.splashFactory,
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: colors.focus,
      selectionColor: colors.focus.withValues(alpha: .4),
      selectionHandleColor: colors.focus,
    ),
    // The font is an asset of this package.
    fontFamily: 'Inter',
    package: 'companion_ui',
    textTheme: TextTheme(
      headlineSmall: TextStyle(
        fontSize: scale(26),
        fontWeight: FontWeight.w700,
        height: 1.15,
        letterSpacing: -.3,
      ),
      bodyMedium: TextStyle(
        fontSize: scale(15),
        fontWeight: FontWeight.w500,
        height: 1.35,
        letterSpacing: 0,
      ),
      // A tab beside the others, on a wide screen.
      labelLarge: TextStyle(
        fontSize: scale(16),
        fontWeight: FontWeight.w600,
        height: 1.35,
        letterSpacing: 0,
      ),
      // A tab under its icon, on a phone.
      labelSmall: TextStyle(
        fontSize: scale(13),
        fontWeight: FontWeight.w600,
        height: 1.35,
        letterSpacing: -.2,
      ),
    ),
  );
}
