import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/theme/app_theme.dart';
import 'package:segno/theme/looper_theme.dart';
import 'package:segno/theme/surface_theme.dart';

void main() {
  group('AppTheme', () {
    // Material's default density is compact on desktop targets, which took
    // 8 px off every Material button on the appliance (Linux) but not in the
    // tests (#1590 FT-1).
    testWidgets('a 64 px button is 64 px on every platform', (tester) async {
      expect(AppTheme.neon.visualDensity, VisualDensity.standard);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.neon,
          home: Center(
            child: OutlinedButton(
              key: const Key('button'),
              style: OutlinedButton.styleFrom(minimumSize: const Size(136, 64)),
              onPressed: () {},
              child: const Text('Settings'),
            ),
          ),
        ),
      );
      expect(tester.getSize(find.byKey(const Key('button'))).height, 64);
    }, variant: TargetPlatformVariant.all());

    /// WCAG relative contrast of [fg] against the [bg] it sits on.
    double ratio(Color fg, Color bg) {
      final a = fg.computeLuminance();
      final b = bg.computeLuminance();
      final hi = math.max(a, b);
      final lo = math.min(a, b);
      return (hi + 0.05) / (lo + 0.05);
    }

    void expectRoutingGraphMatchesSurface(
      RoutingGraphTheme? rg,
      SurfaceTheme surface,
    ) {
      expect(rg, isNotNull, reason: 'RoutingGraphTheme must be registered');
      // Anti-drift: every neutral routing-graph token is mapped straight from
      // the app's SurfaceTheme, so the two can never diverge silently.
      expect(rg!.background, surface.background);
      expect(rg.surface, surface.surface);
      expect(rg.card, surface.card);
      expect(rg.cardHigh, surface.cardHigh);
      expect(rg.line, surface.line);
      expect(rg.textPrimary, surface.textPrimary);
      expect(rg.textSecondary, surface.textSecondary);
      expect(rg.textTertiary, surface.textTertiary);
    }

    test(
      'tracks registers RoutingGraphTheme mapped from SurfaceTheme.dark',
      () {
        expectRoutingGraphMatchesSurface(
          AppTheme.neon.extension<RoutingGraphTheme>(),
          SurfaceTheme.dark,
        );
      },
    );

    test('highContrast maps tokens from SurfaceTheme.highContrast', () {
      final theme = AppTheme.highContrast;
      expect(theme.extension<SurfaceTheme>(), same(SurfaceTheme.highContrast));
      expectRoutingGraphMatchesSurface(
        theme.extension<RoutingGraphTheme>(),
        SurfaceTheme.highContrast,
      );
    });

    test('the settings frame keeps the pen in the default flavour and '
        'strengthens it at high contrast', () {
      const dark = SurfaceTheme.dark;
      const hc = SurfaceTheme.highContrast;
      // The pen's values, untouched.
      expect(dark.frameBackground, const Color(0xFF111215));
      expect(dark.frameRule, const Color(0xFF3D3D3D));
      expect(dark.frameControlLine, const Color(0xFF515D6E));
      // Back has no fill: at high contrast its line is its only edge, and
      // a control's edge needs 3:1 (WCAG 1.4.11).
      expect(
        ratio(hc.frameControlLine, hc.frameBackground),
        greaterThanOrEqualTo(3),
      );
      expect(
        ratio(hc.frameControlLine, hc.frameControlFill),
        greaterThanOrEqualTo(3),
      );
      // Every frame line and text is stronger than the default's.
      for (final (name, d, h) in [
        ('rule', dark.frameRule, hc.frameRule),
        ('control line', dark.frameControlLine, hc.frameControlLine),
        ('text', dark.frameText, hc.frameText),
        ('crumb', dark.frameCrumb, hc.frameCrumb),
        ('icon', dark.frameIcon, hc.frameIcon),
      ]) {
        expect(
          ratio(h, hc.frameBackground),
          greaterThan(ratio(d, dark.frameBackground)),
          reason: name,
        );
      }
    });

    // WCAG 1.4.3 / 1.4.11: the high-contrast palette must be strictly brighter
    // than the default so the OS "increase contrast" preference helps.
    test('high-contrast text/line tokens out-contrast the default theme', () {
      const dark = SurfaceTheme.dark;
      const hc = SurfaceTheme.highContrast;
      // Dimmed-label text clears AA (>= 4.5:1) on the default card already...
      expect(ratio(dark.textTertiary, dark.card), greaterThanOrEqualTo(4.5));
      // ...and high contrast lifts it further.
      expect(
        ratio(hc.textTertiary, hc.card),
        greaterThan(ratio(dark.textTertiary, dark.card)),
      );
      // Non-text line/border clears the 3:1 component threshold in HC.
      expect(ratio(hc.line, hc.card), greaterThanOrEqualTo(3));
      // Secondary text clears AA in both variants.
      expect(ratio(dark.textSecondary, dark.card), greaterThanOrEqualTo(4.5));
      expect(ratio(hc.textSecondary, hc.card), greaterThanOrEqualTo(4.5));
      // The caution colour stays legible as text in both variants (1.4.3).
      expect(ratio(dark.warning, dark.card), greaterThanOrEqualTo(4.5));
      expect(ratio(hc.warning, hc.card), greaterThanOrEqualTo(4.5));
    });

    /// The three mode chips' `(label colour, fill)` token pairs, keyed by the
    /// mode they dress — the pairs `ModeIndicator` and `_ModePill` switch over.
    Map<String, (Color, Color)> modePairs(SurfaceTheme s) => {
      'REC': (s.rec, s.recSurface),
      'MUTE': (s.success, s.successSurface),
      // #692: FX is its own purple pair now, not the blue `accent`/
      // `accentSurface` it used to borrow.
      'FX': (s.fx, s.fxSurface),
    };

    /// Every mode chip's label contrast in [data], *as rendered*, by mode.
    ///
    /// Two of the three fills carry alpha, so the number is a property of what
    /// sits behind the chip. Both chips are undecorated rows inside
    /// `TracksView`'s `Scaffold`, with no painted surface in between — so the
    /// backdrop is [ThemeData.scaffoldBackgroundColor], not any `SurfaceTheme`
    /// neutral (it is darker than all of them). Measuring against `card` would
    /// report a different, fictional number.
    Map<String, double> modeRatios(ThemeData data) {
      final behind = data.scaffoldBackgroundColor;
      return modePairs(data.extension<SurfaceTheme>()!).map(
        (mode, pair) =>
            MapEntry(mode, ratio(pair.$1, Color.alphaBlend(pair.$2, behind))),
      );
    }

    // #768. Every mode chip paints its mode colour as the label text on the
    // matching fill: 14px w700 on the console pill, w800 on the desktop chip —
    // neither is WCAG "large text", so the 4.5:1 floor of 1.4.3 applies, not
    // the 3:1 one. Nothing measured this before #766 made the FX fill opaque,
    // which is how FX shipped at 4.25:1 (neon) / 4.32:1 (high contrast).
    test('every mode chip label clears AA on its own fill', () {
      for (final data in [AppTheme.neon, AppTheme.highContrast]) {
        for (final MapEntry(key: mode, value: measured) in modeRatios(
          data,
        ).entries) {
          expect(
            measured,
            greaterThanOrEqualTo(4.5),
            reason: 'the $mode chip label is below AA on its own fill',
          );
        }
      }
    });

    // The regression #766 shipped was not "FX is dim" but "FX is dimmer in the
    // flavor whose whole job is contrast" — 7.15:1 down to 4.32:1, *below* the
    // default theme. A floor alone would not have caught that; this does.
    test('high contrast out-contrasts the default for every mode chip', () {
      final neon = modeRatios(AppTheme.neon);
      final hc = modeRatios(AppTheme.highContrast);
      for (final MapEntry(key: mode, value: measured) in neon.entries) {
        expect(
          hc[mode],
          greaterThan(measured),
          reason: 'high contrast must not read flatter than neon for $mode',
        );
      }
    });

    // #692: FX mode is purple, and it dresses more than the mode chip — the
    // stage transform paints `fx` as text/outline on the flat `fxSurface` fill
    // (the FX mode chip and the tile power pill). That label rides at 14px
    // w700, so it has to clear the 4.5:1 AA floor (WCAG 1.4.3) in BOTH flavors
    // — the high-contrast one especially, since that is where FX slipped under
    // AA before (#768/#770). The exact measured figures are the pen's
    // `c/stage-fx` note (dark 4.74 / 5.32, HC 6.83 / 10.53).
    test('the FX purple clears AA on every surface it labels', () {
      for (final s in [SurfaceTheme.dark, SurfaceTheme.highContrast]) {
        // Flat fill behind the FX mode chip and the power pill.
        expect(
          ratio(s.fx, s.fxSurface),
          greaterThanOrEqualTo(4.5),
          reason: 'FX label is below AA on its own flat fill',
        );
        // A conservative lower bound: `fx` also clears AA straight on the
        // plain bg-base neutral. No FX text sits on the bare stage (the stage
        // in FX mode is `fxSurface`, not `background` — tracks_view.dart), but
        // pinning the darkest neutral guards the hue against a future retune
        // regardless of which surface ends up behind it.
        expect(
          ratio(s.fx, s.background),
          greaterThanOrEqualTo(4.5),
          reason: 'FX purple is below AA even on the plain bg-base neutral',
        );
      }
      // Pin the flat-fill figures to the pen's note so a retune that still
      // clears the floor but drifts from the approved values is caught.
      const dark = SurfaceTheme.dark;
      const hc = SurfaceTheme.highContrast;
      expect(ratio(dark.fx, dark.fxSurface), closeTo(4.74, 0.05));
      expect(ratio(hc.fx, hc.fxSurface), closeTo(6.83, 0.05));
    });

    test("an empty track's input bar clears 3:1 on the track tile in every "
        'theme (#1936)', () {
      // The empty tone is the bar an empty track draws from its input while
      // it is the next to record: a level, so a non-text component.
      for (final theme in [AppTheme.neon, AppTheme.highContrast]) {
        final looper = theme.extension<LooperTheme>()!;
        for (final mode in [InteractionMode.record, InteractionMode.mute]) {
          expect(
            ratio(
              looper.meterColor(LooperMeterState.empty, mode: mode),
              looper.tileBackground,
            ),
            greaterThanOrEqualTo(3),
          );
        }
        // The Tracks view draws it as a gradient (SEG-114). Its top, where
        // the level is read, clears 3:1; in the neon theme the foot fades
        // below it by design, half the top's brightness as on the Looper X.
        expect(
          ratio(
            looper.stageMeterGradient(LooperMeterState.empty).top,
            looper.tileBackground,
          ),
          greaterThanOrEqualTo(3),
        );
      }
    });

    test('the top of every stage meter gradient clears 3:1 on the track tile '
        '(SEG-114)', () {
      // The level is read where the bar ends, and that is the gradient's top.
      for (final theme in [AppTheme.neon, AppTheme.highContrast]) {
        final looper = theme.extension<LooperTheme>()!;
        for (final state in LooperMeterState.values) {
          expect(
            ratio(looper.stageMeterGradient(state).top, looper.tileBackground),
            greaterThanOrEqualTo(3),
            reason: '$state',
          );
        }
      }
    });

    test('the high-contrast stage meter is solid in the HC meter colour', () {
      final looper = AppTheme.highContrast.extension<LooperTheme>()!;
      for (final state in LooperMeterState.values) {
        final g = looper.stageMeterGradient(state);
        final solid = looper.meterColor(state, mode: InteractionMode.record);
        expect((g.top, g.bottom), (solid, solid), reason: '$state');
      }
    });

    test('the stage meter draws the TrackMeter board gradients', () {
      // The redesign's TrackMeter board (SEG-229): each state's colour at the
      // top of the fill, darker at its foot; stopped is solid.
      final looper = AppTheme.neon.extension<LooperTheme>()!;
      expect(looper.stageMeterGradient(LooperMeterState.playing), (
        top: const Color(0xFF5BE85A),
        bottom: const Color(0xFF1F7A1E),
      ));
      expect(looper.stageMeterGradient(LooperMeterState.recording), (
        top: const Color(0xFFFF4D5E),
        bottom: const Color(0xFF8A0E1D),
      ));
      expect(looper.stageMeterGradient(LooperMeterState.overdubbing), (
        top: const Color(0xFFFFC24D),
        bottom: const Color(0xFF8A5A05),
      ));
      expect(looper.stageMeterGradient(LooperMeterState.stopped), (
        top: const Color(0xFFF3F4F7),
        bottom: const Color(0xFFF3F4F7),
      ));
    });

    test('the record and mute meter tables agree, so the stage meter needs '
        'no mode (SEG-114)', () {
      for (final theme in [AppTheme.neon, AppTheme.highContrast]) {
        final looper = theme.extension<LooperTheme>()!;
        expect(looper.muteMeterColors, looper.recordMeterColors);
      }
    });

    test('the HC empty-meter tone clears 3:1 on the track tile', () {
      final looper = AppTheme.highContrast.extension<LooperTheme>()!;
      // WCAG 1.4.11: the empty-meter groove is the dimmest non-text
      // component on the tile; it must clear 3:1 in HC.
      expect(
        ratio(
          looper.meterColor(
            LooperMeterState.empty,
            mode: InteractionMode.record,
          ),
          looper.tileBackground,
        ),
        greaterThanOrEqualTo(3),
      );
    });

    // #499 stage 3b. The waveform stopped/muted tones carry alpha, so their
    // legibility is a property of what they sit on: composite before measuring
    // or the numbers are fiction.
    Color onWaveformBackground(LooperTheme looper, LooperMeterState state) =>
        Color.alphaBlend(
          looper.waveformColor(state),
          looper.waveformBackground,
        );

    test("the stage CPU bar's groove edge clears 3:1 on the page, so the "
        'empty part of the bar shows (#1774)', () {
      for (final surface in const [
        SurfaceTheme.dark,
        SurfaceTheme.highContrast,
      ]) {
        expect(
          ratio(surface.textMuted, surface.background),
          greaterThanOrEqualTo(3),
        );
      }
    });

    test('every waveform state clears 3:1 on its background', () {
      // WCAG 1.4.11: the waveform is a non-text component, so every state it
      // can be drawn in has to clear the 3:1 non-text threshold against its
      // own background — including the alpha-dimmed "not sounding" set.
      //
      // No state is exempt, and `empty` least of all: this surface paints the
      // mixed output, so it has a full waveform to show even when the cursor
      // track is empty. A dim empty here blacks out the mix.
      for (final data in [AppTheme.neon, AppTheme.highContrast]) {
        final looper = data.extension<LooperTheme>()!;
        for (final state in LooperMeterState.values) {
          expect(
            ratio(
              onWaveformBackground(looper, state),
              looper.waveformBackground,
            ),
            greaterThanOrEqualTo(3),
            reason: 'waveform state $state is illegible on its background',
          );
        }
      }
    });

    test('a silenced track reads visibly quieter than a merely idle one', () {
      // muted and stopped/empty are separated by brightness alone — no hue does
      // the work — so the step has to be a visible one. Exact inequality would
      // not do: two dimmed whites can differ numerically and still render as
      // the same grey. 1.5:1 is comfortably inside what reads as a step.
      for (final data in [AppTheme.neon, AppTheme.highContrast]) {
        final looper = data.extension<LooperTheme>()!;
        final muted = onWaveformBackground(looper, LooperMeterState.muted);
        final stopped = onWaveformBackground(looper, LooperMeterState.stopped);
        expect(
          muted.computeLuminance(),
          lessThan(stopped.computeLuminance()),
          reason: 'a muted track must not read louder than a stopped one',
        );
        expect(
          ratio(stopped, muted),
          greaterThanOrEqualTo(1.5),
          reason: 'muted and stopped render as the same grey',
        );
      }
    });

    test('high contrast lifts every waveform state above the default', () {
      // The HC set encodes a legibility decision, not a hue preference: a
      // state that only passes in the default variant is not done.
      final dark = AppTheme.neon.extension<LooperTheme>()!;
      final hc = AppTheme.highContrast.extension<LooperTheme>()!;
      for (final state in LooperMeterState.values) {
        expect(
          ratio(onWaveformBackground(hc, state), hc.waveformBackground),
          greaterThan(
            ratio(onWaveformBackground(dark, state), dark.waveformBackground),
          ),
          reason: 'high contrast must out-contrast the default for $state',
        );
      }
    });

    test('the disabled dim is a token, and high contrast dims less', () {
      // R26: disabled rendering resolves from the theme, never from an ad-hoc
      // opacity constant in a widget — and it must stay legible under the
      // high-contrast preference, so that variant dims less.
      expect(SurfaceTheme.dark.disabledOpacity, greaterThan(0));
      expect(SurfaceTheme.dark.disabledOpacity, lessThan(1));
      expect(
        SurfaceTheme.highContrast.disabledOpacity,
        greaterThan(SurfaceTheme.dark.disabledOpacity),
      );
    });

    test('the disabled dim survives copyWith and lerps between variants', () {
      expect(
        SurfaceTheme.dark.copyWith(disabledOpacity: 0.5).disabledOpacity,
        0.5,
      );
      expect(
        SurfaceTheme.dark.copyWith().disabledOpacity,
        SurfaceTheme.dark.disabledOpacity,
      );
      final mid = SurfaceTheme.dark.lerp(SurfaceTheme.highContrast, 0.5);
      expect(
        mid.disabledOpacity,
        closeTo(
          (SurfaceTheme.dark.disabledOpacity +
                  SurfaceTheme.highContrast.disabledOpacity) /
              2,
          1e-9,
        ),
      );
    });

    test('highContrast registers a LooperTheme', () {
      expect(AppTheme.highContrast.extension<LooperTheme>(), isNotNull);
    });

    // #1674 decision 3: the 7" readout lifts its two dimmest tiers for a
    // panel whose backlight bleeds, and only those. The main screen keeps
    // SurfaceTheme.dark.
    test('the readout lifts muted text and borders, and nothing else', () {
      const dark = SurfaceTheme.dark;
      final readout = AppTheme.readout.extension<SurfaceTheme>()!;
      expect(readout, same(SurfaceTheme.readout));
      expect(AppTheme.neon.extension<SurfaceTheme>(), same(dark));
      expectRoutingGraphMatchesSurface(
        AppTheme.readout.extension<RoutingGraphTheme>(),
        readout,
      );
      expect(readout.textMuted, dark.textTertiary);
      expect(readout.borderSubtle, const Color(0xFF4A4A50));
      expect(
        _colors(
          readout.copyWith(
            textMuted: dark.textMuted,
            borderSubtle: dark.borderSubtle,
          ),
        ),
        _colors(dark),
        reason: 'the readout changes no other token',
      );
      // The ink tiers stay translucent: an opaque highlight would cover a
      // pressed button.
      expect(AppTheme.readout.highlightColor, AppTheme.neon.highlightColor);
      expect(
        AppTheme.readout.extension<LooperTheme>(),
        same(AppTheme.neon.extension<LooperTheme>()),
      );

      final background = AppTheme.readout
          .extension<LooperTheme>()!
          .waveformBackground;
      expect(ratio(readout.textMuted, background), greaterThanOrEqualTo(5.9));
      expect(ratio(readout.textMuted, readout.card), greaterThanOrEqualTo(5.2));
      expect(
        ratio(readout.borderSubtle, readout.card),
        greaterThanOrEqualTo(2.05),
      );
    });

    // The ColorScheme carries hand-written copies of SurfaceTheme tokens
    // (Material widgets resolve from the scheme, not the extension). Pin them
    // so a palette change that misses a mirror fails here instead of drifting
    // silently — three of these had to be hand-synced in the #499 migration.
    test('the ColorScheme mirrors of SurfaceTheme tokens stay in sync', () {
      expect(AppTheme.neon.colorScheme.primary, SurfaceTheme.dark.textPrimary);
      expect(AppTheme.neon.colorScheme.secondary, SurfaceTheme.dark.accent);
      expect(AppTheme.neon.colorScheme.surface, SurfaceTheme.dark.surface);
      expect(
        AppTheme.highContrast.colorScheme.primary,
        SurfaceTheme.highContrast.textPrimary,
      );
      expect(
        AppTheme.highContrast.colorScheme.secondary,
        SurfaceTheme.highContrast.accent,
      );
      expect(
        AppTheme.highContrast.colorScheme.surface,
        SurfaceTheme.highContrast.surface,
      );
    });

    // SurfaceTheme carries 40+ colour fields; `lerp` and `copyWith` list every
    // one by hand, so a field that is dropped (or crossed with its neighbour)
    // is invisible to the per-token tests above. Lerping to the endpoints
    // catches both without naming a single field.
    test('lerp reaches both endpoints for every colour field', () {
      const dark = SurfaceTheme.dark;
      const hc = SurfaceTheme.highContrast;
      expect(_colors(dark.lerp(hc, 0)), _colors(dark));
      expect(_colors(dark.lerp(hc, 1)), _colors(hc));
      // A no-op copyWith must likewise preserve every field.
      expect(_colors(dark.copyWith()), _colors(dark));
    });
  });
}

/// Every colour field of [s], in declaration order.
///
/// `lerp`/`copyWith` list all 40+ fields by hand, so a dropped or crossed
/// field is invisible to per-token assertions. Comparing this projection at
/// the lerp endpoints catches both — keep it in sync when a token is added.
List<Color> _colors(SurfaceTheme s) => [
  s.background,
  s.surface,
  s.card,
  s.cardHigh,
  s.line,
  s.control,
  s.controlStrong,
  s.scrim,
  s.dropShadow,
  s.borderHairline,
  s.borderSubtle,
  s.borderStrong,
  s.accent,
  s.onAccent,
  s.accentSurface,
  s.accentAlt,
  s.fx,
  s.fxSurface,
  s.warning,
  s.success,
  s.successSurface,
  s.rec,
  s.recSurface,
  s.recTint,
  s.recLine,
  s.recDeep,
  s.textPrimary,
  s.textSecondary,
  s.textTertiary,
  s.textMuted,
  s.wetRoute,
  s.dryRoute,
  ...s.lanePalette,
  s.ledOff,
  s.ledGreen,
  s.ledRed,
  s.ledAmber,
  s.ledBlue,
  s.ringGlow,
  s.chromeGradientTop,
  s.chromeGradientBottom,
  s.chromeBar,
  s.meterTrack,
  s.pageGlow,
  s.menuArtGround,
  s.menuArtLine,
  s.menuPowerLine,
  s.encoderFocus,
  s.frameBackground,
  s.frameRule,
  s.frameControlLine,
  s.frameControlFill,
  s.frameText,
  s.frameCrumb,
  s.frameIcon,
  s.knobFaceTop,
  s.knobFaceBottom,
];
