import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart';
import 'package:segno/theme/library_palette.dart';
import 'package:segno/theme/looper_theme.dart';
import 'package:segno/theme/notice_theme.dart';
import 'package:segno/theme/page_transitions.dart';
import 'package:segno/theme/pedal_board_palette.dart';
import 'package:segno/theme/readout_palette.dart';
import 'package:segno/theme/setup_palette.dart';
import 'package:segno/theme/sound_board_palette.dart';
import 'package:segno/theme/spacing_theme.dart';
import 'package:segno/theme/stage_palette.dart';
import 'package:segno/theme/stage_panel_palette.dart';
import 'package:segno/theme/surface_theme.dart';
import 'package:segno/theme/system_palette.dart';
import 'package:segno/theme/text_metrics.dart';

/// Maps the app's neutral [SurfaceTheme] tokens onto the structural tokens the
/// `routing_graph` package reads via `context.routingGraph`, so the graphs
/// share the setup surface's palette without the package depending on the app.
///
/// The single source of truth for the mapping — both [AppTheme] variants and
/// the golden tests register the result of this, so the two themes can never
/// drift apart.
RoutingGraphTheme routingGraphThemeFromSurface(SurfaceTheme s) =>
    RoutingGraphTheme(
      background: s.background,
      surface: s.surface,
      card: s.card,
      cardHigh: s.cardHigh,
      line: s.line,
      textPrimary: s.textPrimary,
      textSecondary: s.textSecondary,
      textTertiary: s.textTertiary,
      focus: s.encoderFocus,
    );

/// Track meter (peak bar) color per meter state while in **record** mode.
const _recordMeterColors = <LooperMeterState, Color>{
  // An empty track's bar is its input, while it is the track Record/Play
  // records next (#1936): a grey that clears 3:1 on the tile.
  LooperMeterState.empty: Color(0xFF6E6E73),
  LooperMeterState.recording: Color(0xFFFF3B4E),
  LooperMeterState.overdubbing: Color(0xFFFFB020),
  LooperMeterState.playing: Color(0xFF4CDA4A),
  // A stopped loop holds its frozen level; show it (white) rather than hiding
  // the bar, so a loaded-but-paused track stays visible after a stop.
  LooperMeterState.stopped: Color(0xFFFFFFFF),
  LooperMeterState.muted: Color(0xFFFFFFFF),
};

/// Track meter (peak bar) color per meter state while in **mute** mode.
const _muteMeterColors = <LooperMeterState, Color>{
  LooperMeterState.empty: Color(0xFF6E6E73),
  LooperMeterState.recording: Color(0xFFFF3B4E),
  LooperMeterState.overdubbing: Color(0xFFFFB020),
  LooperMeterState.playing: Color(0xFF4CDA4A),
  LooperMeterState.stopped: Color(0xFFFFFFFF),
  LooperMeterState.muted: Color(0xFFFFFFFF),
};

/// The stage meter's gradients, as the redesign's TrackMeter board draws
/// them (SEG-229): each state's colour at the top of the fill, darkening
/// toward its foot. Stopped is solid. An empty track's bar is its input, while
/// it is the track Record/Play records next (#1936), in the muted grey.
const _stageMeterGradients = <LooperMeterState, MeterGradient>{
  LooperMeterState.empty: (top: Color(0xFF6B6B75), bottom: Color(0xFF2E2E36)),
  LooperMeterState.recording: (
    top: Color(0xFFFF4D5E),
    bottom: Color(0xFF8A0E1D),
  ),
  LooperMeterState.overdubbing: (
    top: Color(0xFFFFC24D),
    bottom: Color(0xFF8A5A05),
  ),
  LooperMeterState.playing: (top: Color(0xFF5BE85A), bottom: Color(0xFF1F7A1E)),
  LooperMeterState.stopped: (top: Color(0xFFF3F4F7), bottom: Color(0xFFF3F4F7)),
  LooperMeterState.muted: (top: Color(0xFF6B6B75), bottom: Color(0xFF2E2E36)),
};

/// The high-contrast theme's stage meter: solid, the HC meter colours at both
/// ends, so the foot of a bar clears the same contrast as its top.
const _hcStageMeterGradients = <LooperMeterState, MeterGradient>{
  LooperMeterState.empty: (top: Color(0xFF6E6E6E), bottom: Color(0xFF6E6E6E)),
  LooperMeterState.recording: (
    top: Color(0xFFFF5470),
    bottom: Color(0xFFFF5470),
  ),
  LooperMeterState.overdubbing: (
    top: Color(0xFFFFC24D),
    bottom: Color(0xFFFFC24D),
  ),
  LooperMeterState.playing: (top: Color(0xFF6EE77F), bottom: Color(0xFF6EE77F)),
  LooperMeterState.stopped: (top: Color(0xFFFFFFFF), bottom: Color(0xFFFFFFFF)),
  LooperMeterState.muted: (top: Color(0xFF8E8E94), bottom: Color(0xFF8E8E94)),
};

/// Track meter (peak bar) colors per meter state in the **high-contrast**
/// theme: the empty/idle tone clears the 3:1 non-text threshold (1.4.11)
/// against the brighter tile, and play/record stay vivid.
const _hcRecordMeterColors = <LooperMeterState, Color>{
  LooperMeterState.empty: Color(0xFF6E6E6E),
  LooperMeterState.recording: Color(0xFFFF5470),
  LooperMeterState.overdubbing: Color(0xFFFFC24D),
  LooperMeterState.playing: Color(0xFF6EE77F),
  // Visible frozen-level bar for a stopped loop (matches the mute table).
  LooperMeterState.stopped: Color(0xFFFFFFFF),
  LooperMeterState.muted: Color(0xFF8E8E94),
};

const _hcMuteMeterColors = <LooperMeterState, Color>{
  LooperMeterState.empty: Color(0xFF6E6E6E),
  LooperMeterState.recording: Color(0xFFFF5470),
  LooperMeterState.overdubbing: Color(0xFFFFC24D),
  LooperMeterState.playing: Color(0xFF6EE77F),
  LooperMeterState.stopped: Color(0xFFFFFFFF),
  LooperMeterState.muted: Color(0xFF8E8E94),
};

/// Waveform stroke color per meter state.
///
/// The design system's decided reading of this surface (#499): the waveform is
/// part of the transport legend, not a fixed brand accent, so it reuses the
/// same stage colours the meters and pedal LEDs already speak — recording red,
/// playing green, stopped white. The retired single cyan (`0xFF00E5FF`) said
/// only "this is a waveform".
///
/// The three not-sounding states share one white, dimmed by alpha rather than
/// split into hues: `empty` and `stopped` are both "this track is not playing"
/// and read identically, while `muted` dims further to say it was silenced on
/// purpose. Spending a hue on them would imply a distinction the transport does
/// not make. Every state clears 3:1 against [LooperTheme.waveformBackground]
/// (asserted in `test/theme/`) — a waveform is a non-text component (WCAG
/// 1.4.11).
///
/// `empty` deliberately does *not* borrow the meter's dim empty groove, even
/// though every other state matches the meter table. The meter can afford a
/// near-invisible empty because it draws no bar there; this surface paints the
/// **mixed output**, so it still has a full waveform to show while the cursor
/// track itself is empty — parking the cursor on a fresh track mid-performance
/// would black out the mix.
const _waveformColors = <LooperMeterState, Color>{
  LooperMeterState.empty: Color(0xB3FFFFFF),
  LooperMeterState.recording: Color(0xFFFF3B4E),
  LooperMeterState.overdubbing: Color(0xFFFFB020),
  LooperMeterState.playing: Color(0xFF4CDA4A),
  LooperMeterState.stopped: Color(0xB3FFFFFF),
  LooperMeterState.muted: Color(0x66FFFFFF),
};

/// High-contrast waveform colors: the same legend with the HC state pair
/// (`0xFFFF5470` / `0xFF6EE77F`) and the dim tones lifted — stopped goes fully
/// opaque and muted takes the alpha stopped used to, so the "not sounding"
/// pair stays distinguishable without either dropping under the 3:1 floor.
const _hcWaveformColors = <LooperMeterState, Color>{
  LooperMeterState.empty: Color(0xFFFFFFFF),
  LooperMeterState.recording: Color(0xFFFF5470),
  LooperMeterState.overdubbing: Color(0xFFFFC24D),
  LooperMeterState.playing: Color(0xFF6EE77F),
  LooperMeterState.stopped: Color(0xFFFFFFFF),
  LooperMeterState.muted: Color(0x99FFFFFF),
};

/// The redesign's palettes, as the boards draw them.
const _palettes = <ThemeExtension<dynamic>>[
  StagePalette.standard,
  StagePanelPalette.standard,
  SetupPalette.standard,
  SoundBoardPalette.standard,
  LibraryPalette.standard,
  ReadoutPalette.standard,
  SystemPalette.standard,
  PedalBoardPalette.standard,
];

/// [_palettes] at high contrast.
const _hcPalettes = <ThemeExtension<dynamic>>[
  StagePalette.highContrast,
  StagePanelPalette.highContrast,
  SetupPalette.highContrast,
  SoundBoardPalette.highContrast,
  LibraryPalette.highContrast,
  ReadoutPalette.highContrast,
  SystemPalette.highContrast,
  PedalBoardPalette.highContrast,
];

/// Segno's visual themes — named for their palettes, not for any screen or
/// mode they happen to dress.
abstract final class AppTheme {
  /// The default **Neon** theme: neon-on-near-black (Chewie-Monsta vibe).
  static ThemeData get neon {
    const scheme = ColorScheme.dark(
      primary: Color(0xFFF3F4F7), // SurfaceTheme.dark.textPrimary
      secondary: Color(0xFF3B82F6), // SurfaceTheme.dark.accent
      surface: Color(0xFF141417), // SurfaceTheme.dark.surface
    );
    return _themed(
      scheme: scheme,
      scaffoldBackground: const Color(0xFF060607),
      surface: SurfaceTheme.dark,
      looper: const LooperTheme(
        tileBackground: Colors.black,
        tileBorder: Color(0xFF17171B),
        waveformColors: _waveformColors,
        waveformBackground: Color(0xFF060607),
        recordColor: Color(0xFFFF3B4E),
        recordMeterColors: _recordMeterColors,
        muteMeterColors: _muteMeterColors,
        stageMeterGradients: _stageMeterGradients,
        toolbarIconColor: Colors.white70,
      ),
    );
  }

  /// The 7" readout's theme: [neon] with [SurfaceTheme.readout] in place of
  /// [SurfaceTheme.dark] (#1674), and the routing-graph tokens mapped from it.
  /// Everything else is [neon]'s, including the
  /// ink tiers, which stay [SurfaceTheme.dark]'s translucent borders: the
  /// readout's opaque border would make a pressed button an opaque grey.
  static ThemeData get readout {
    final theme = neon;
    return theme.copyWith(
      extensions: [
        for (final extension in theme.extensions.values)
          switch (extension) {
            SurfaceTheme() => SurfaceTheme.readout,
            RoutingGraphTheme() => routingGraphThemeFromSurface(
              SurfaceTheme.readout,
            ),
            _ => extension,
          },
      ],
    );
  }

  /// The readout's theme: [readout], or [highContrast] while Setup ›
  /// Appearance › Contrast is High.
  static ThemeData readoutFor({required bool highContrast}) =>
      highContrast ? AppTheme.highContrast : readout;

  /// High-contrast counterpart of [neon], wired into
  /// `MaterialApp.highContrastTheme` so the OS high-contrast preference
  /// (macOS Increase Contrast / Windows High Contrast) swaps the palette for
  /// brighter text, tile borders, and meters (WCAG 1.4.3 / 1.4.11).
  static ThemeData get highContrast {
    const scheme = ColorScheme.highContrastDark(
      primary: Color(0xFFFFFFFF), // SurfaceTheme.highContrast.textPrimary
      secondary: Color(0xFF6BA8FF), // SurfaceTheme.highContrast.accent
      surface: Color(0xFF000000),
    );
    return _themed(
      scheme: scheme,
      scaffoldBackground: const Color(0xFF000000),
      surface: SurfaceTheme.highContrast,
      palettes: _hcPalettes,
      looper: const LooperTheme(
        tileBackground: Color(0xFF0A0A0B),
        tileBorder: Color(0xFF7A7A80),
        waveformColors: _hcWaveformColors,
        waveformBackground: Color(0xFF000000),
        recordColor: Color(0xFFFF5470),
        recordMeterColors: _hcRecordMeterColors,
        muteMeterColors: _hcMuteMeterColors,
        stageMeterGradients: _hcStageMeterGradients,
        // SurfaceTheme.highContrast.textSecondary — brighter than the neon
        // theme's white70 to clear the HC contrast threshold.
        toolbarIconColor: Color(0xFFD8D8D8),
      ),
    );
  }

  /// [theme] with overdub drawn in the recording colour wherever a state
  /// colour is drawn: Setup › Appearance › Overdub colour › Red (SEG-229).
  static ThemeData overdubAsRecording(ThemeData theme) {
    final looper = theme.extension<LooperTheme>()!;
    Map<LooperMeterState, T> swap<T>(Map<LooperMeterState, T> table) => {
      ...table,
      LooperMeterState.overdubbing: ?table[LooperMeterState.recording],
    };
    return theme.copyWith(
      extensions: [
        for (final extension in theme.extensions.values)
          if (extension is LooperTheme)
            looper.copyWith(
              waveformColors: swap(looper.waveformColors),
              recordMeterColors: swap(looper.recordMeterColors),
              muteMeterColors: swap(looper.muteMeterColors),
              stageMeterGradients: swap(looper.stageMeterGradients),
            )
          else
            extension,
      ],
    );
  }

  static ThemeData _themed({
    required ColorScheme scheme,
    required Color scaffoldBackground,
    required SurfaceTheme surface,
    required LooperTheme looper,
    List<ThemeExtension<dynamic>> palettes = _palettes,
  }) {
    final base = _base(scheme);
    return base.copyWith(
      scaffoldBackgroundColor: scaffoldBackground,
      // Inter metrics sit high of ink; even leading on every text role so
      // Material widgets that read the theme inherit the same fix (#627).
      textTheme: withAppTextMetrics(base.textTheme),
      primaryTextTheme: withAppTextMetrics(base.primaryTextTheme),
      // The design system's hover/pressed tiers as the app-wide ink defaults, so
      // stock InkWells answer the pointer without each call site restating it
      // (#499). Widgets that paint their own state layer — the setup option
      // cards — resolve the same tokens directly.
      hoverColor: surface.borderHairline,
      highlightColor: surface.borderSubtle,
      focusColor: surface.accent.withValues(alpha: 0.24),
      chipTheme: ChipThemeData(
        backgroundColor: scheme.surfaceContainerHighest,
        selectedColor: scheme.primary,
        secondarySelectedColor: scheme.secondary,
        labelStyle: TextStyle(
          color: scheme.onSurface,
          leadingDistribution: TextLeadingDistribution.even,
        ),
        secondaryLabelStyle: TextStyle(
          color: scheme.onSecondary,
          leadingDistribution: TextLeadingDistribution.even,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      ),
      extensions: [
        looper,
        surface,
        routingGraphThemeFromSurface(surface),
        SpacingTheme.standard,
        NoticeTheme.standard,
        ...palettes,
      ],
    );
  }

  static ThemeData _base(ColorScheme scheme) => ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    // One density on every platform. Material picks compact on desktop
    // targets, so on the appliance (Linux) every Material button lost 8 px
    // of height against the pen and against the tests, which run as a phone
    // (#1590 FT-1).
    visualDensity: VisualDensity.standard,
    // The same for tap targets: Material pads them to 48 on phones and
    // shrink-wraps them on desktop, so the console laid out tighter than the
    // tests and the screenshots it is checked against (#1631). Padded, the
    // touch size, on every platform.
    materialTapTargetSize: MaterialTapTargetSize.padded,
    // Touch feedback is iOS-like across the app (owner, SEG-227): no ink
    // ripple spreads from the finger. A pressed control shows its pressed
    // highlight at once and lets it fade when the finger lifts.
    splashFactory: NoSplash.splashFactory,
    fontFamily: SurfaceTheme.displayFont,
    fontFamilyFallback: SurfaceTheme.fontFallback,
    appBarTheme: AppBarTheme(backgroundColor: scheme.surfaceContainerHighest),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: FadeScalePageTransitionsBuilder(),
        TargetPlatform.iOS: FadeScalePageTransitionsBuilder(),
        TargetPlatform.macOS: FadeScalePageTransitionsBuilder(),
        TargetPlatform.windows: FadeScalePageTransitionsBuilder(),
        TargetPlatform.linux: FadeScalePageTransitionsBuilder(),
        TargetPlatform.fuchsia: FadeScalePageTransitionsBuilder(),
      },
    ),
  );
}
