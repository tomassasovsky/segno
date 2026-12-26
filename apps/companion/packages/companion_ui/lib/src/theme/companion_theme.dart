import 'package:material_ui/material_ui.dart';

/// The app's one look. It is dark on every device: it is used on stage.
final ThemeData companionTheme = ThemeData(
  colorScheme: const ColorScheme.dark(
    primary: Color(0xFFF3F4F7),
    onPrimary: Color(0xFF111111),
    surface: Color(0xFF111116),
    surfaceContainerLowest: Color(0xFF0E0E12),
    surfaceContainerHighest: Color(0xFF26262F),
    onSurface: Color(0xFFF3F4F7),
    onSurfaceVariant: Color(0xFFA0A0AA),
  ),
  // The page's ground is behind the navigator.
  scaffoldBackgroundColor: Colors.transparent,
  focusColor: const Color(0x8038BDF8),
  highlightColor: const Color(0x1CFFFFFF),
  splashFactory: NoSplash.splashFactory,
  // The font is an asset of this package.
  fontFamily: 'Inter',
  package: 'companion_ui',
  textTheme: const TextTheme(
    headlineSmall: TextStyle(
      fontSize: 26,
      fontWeight: FontWeight.w700,
      height: 1.15,
      letterSpacing: -.3,
    ),
    bodyMedium: TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.w500,
      height: 1.35,
    ),
    // A tab beside the others, on a wide screen.
    labelLarge: TextStyle(
      fontSize: 16,
      fontWeight: FontWeight.w600,
      height: 1.35,
      letterSpacing: 0,
    ),
    // A tab under its icon, on a phone.
    labelSmall: TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      height: 1.35,
      letterSpacing: -.2,
    ),
  ),
);
