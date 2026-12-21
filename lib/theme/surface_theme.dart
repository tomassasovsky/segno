import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/model/interaction_mode.dart';

/// The neutral "setup surface" design tokens (onboarding, settings, and the
/// routing graphs) plus the routing-graph role colours, layered onto
/// [ThemeData] via a [ThemeExtension] so widgets resolve them from
/// `Theme.of(context)` instead of reading module-level constants.
///
/// Values are sourced from the Segno design system (issue #499): the design
/// file's token set is authoritative and this class mirrors it.
///
/// Read it ergonomically with the [SurfaceThemeX.surface] extension:
/// `context.surface.card`, `context.surface.wetRoute`, etc.
@immutable
class SurfaceTheme extends ThemeExtension<SurfaceTheme> {
  /// Creates a [SurfaceTheme].
  const new({
    required this.background,
    required this.surface,
    required this.card,
    required this.cardHigh,
    required this.line,
    required this.control,
    required this.controlStrong,
    required this.scrim,
    required this.dropShadow,
    required this.borderHairline,
    required this.borderSubtle,
    required this.borderStrong,
    required this.accent,
    required this.onAccent,
    required this.accentSurface,
    required this.accentAlt,
    required this.holdTrack,
    required this.holdProgress,
    required this.holdPendingText,
    required this.fx,
    required this.fxSurface,
    required this.warning,
    required this.warningTint,
    required this.warningLine,
    required this.success,
    required this.successSurface,
    required this.rec,
    required this.recSurface,
    required this.recTint,
    required this.recLine,
    required this.recDeep,
    required this.textPrimary,
    required this.textSecondary,
    required this.textTertiary,
    required this.textMuted,
    required this.wetRoute,
    required this.dryRoute,
    required this.lanePalette,
    required this.ledOff,
    required this.ledGreen,
    required this.ledRed,
    required this.ledAmber,
    required this.ledBlue,
    required this.ringGlow,
    required this.chromeGradientTop,
    required this.chromeGradientBottom,
    required this.chromeBar,
    required this.meterTrack,
    required this.pageGlow,
    required this.menuArtGround,
    required this.menuArtLine,
    required this.menuPowerLine,
    required this.encoderFocus,
    required this.frameBackground,
    required this.frameRule,
    required this.frameControlLine,
    required this.frameControlFill,
    required this.frameText,
    required this.frameCrumb,
    required this.frameIcon,
    required this.panelSelectedFill,
    required this.panelSelectedLine,
    required this.panelSelectedText,
    required this.panelChipFill,
    required this.panelChipLine,
    required this.panelValue,
    required this.panelQuiet,
    required this.panelSliderGround,
    required this.panelSliderFill,
    required this.panelSliderEdge,
    required this.panelDialogLine,
    required this.panelMeterCell,
    required this.panelWell,
    required this.touchTarget,
    required this.touchTargetLine,
    required this.knobFaceTop,
    required this.knobFaceBottom,
    required this.disabledOpacity,
    required this.traceDimOpacity,
  });

  /// The neutral surface palette (DS `bg-base`, `bg-surface`, `bg-raised`,
  /// `bg-elevated`, `border-default`).
  final Color background;
  final Color surface;
  final Color card;
  final Color cardHigh;
  final Color line;

  /// Control-surface fills (DS `bg-control`, `bg-control-strong`): the
  /// resting fill of an interactive chip/segment, and its strong sibling for
  /// emphasised or active control surfaces.
  final Color control;
  final Color controlStrong;

  /// Overlay scrim behind dialogs and trays (DS `bg-scrim`).
  final Color scrim;

  /// The cast shadow under a surface that sits *over* the stage — the tray
  /// sheet, which the mockups lift off the tracks grid rather than letting it
  /// sit flush against it, and the stage status bar, which is lifted the same
  /// way off the tracks below it.
  ///
  /// A token rather than a literal in `tray_panel.dart` because
  /// `test/theme/token_adoption_test.dart` fails on any colour literal in the
  /// view layer, and rightly: a hex there is invisible to a palette migration
  /// and to the high-contrast variant, where a shadow has to deepen along
  /// with the scrim to keep separating the two surfaces.
  final Color dropShadow;

  /// The white-alpha border tiers below [line] (DS `border-hairline`,
  /// `border-subtle`): hairline is the resting card edge, subtle is the
  /// hover-tier lift; both are also the interaction-state overlay fills.
  final Color borderHairline;
  final Color borderSubtle;

  /// The strong border tier above [line] (DS `border-strong`).
  final Color borderStrong;

  final Color accent;
  final Color onAccent;

  /// Accent-family surfaces (DS `accent-surface`, `accent-alt`): the tinted
  /// fill behind selected/accented content, and the lighter accent used for
  /// secondary accents on dark fills.
  ///
  /// [accentSurface] is deliberately **flat**, not an alpha wash like
  /// [recSurface] and [successSurface]: the pen's `accent-surface` token is
  /// opaque (adopted verbatim in the #499 reconcile), because this token's
  /// main job is the fill of a *selected* control — tabs, rail items, rows —
  /// which must cover whatever sits beneath it. [fxSurface] (the FX mode's
  /// fill) is flat for the same reason, where REC and MUTE render washes; that
  /// difference is the design, not drift (#737).
  ///
  /// Its **lightness** is a contrast constraint, not a free choice (#768).
  /// [accent] as label text on this fill is the dominant selected-state
  /// pattern in the app — the selected pill tab and rail item, the Signal
  /// panel's active rows, the on-screen keyboard's selected key, the
  /// accent-tone console dialog button — and that pair has
  /// to clear the 4.5:1 AA floor (WCAG 1.4.3) at 14px w700. Because the fill
  /// shares [accent]'s hue, the two are separated by luminance alone: the
  /// pen's `#16233d` / `#234069` measured 4.25:1 and 4.32:1, so both flavors
  /// were darkened until the pair cleared. Hue and saturation are the pen's,
  /// only the luminance moved. The readers that do NOT use [accent] stack
  /// something lighter still ([textPrimary], [textMuted]), so those gained
  /// contrast too. The four level-bar fills carry no text at all; their
  /// 1.4.11 boundary is the 2–4px [accent] edge they draw beside the fill,
  /// never the fill itself, which has never come close to 3:1 against its own
  /// track in either flavor.
  ///
  /// `test/theme/app_theme_test.dart` pins the floor — brightening this token
  /// without brightening [accent] with it will fail there.
  final Color accentSurface;
  final Color accentAlt;

  /// The Pending Hold cue (#1229, pen 10 `PRSrG`): [holdProgress] fills the
  /// 3 px bar under a pedal whose hold is pending, over [holdTrack];
  /// [holdPendingText] is that pedal's brightened `Hold · …` line.
  final Color holdTrack;
  final Color holdProgress;
  final Color holdPendingText;

  /// The FX-mode accent family (DS `fx`, `fx-surface`, `fx-wash`) — the purple
  /// the performance stage and its chrome adopt in FX mode (owner's call,
  /// 2026-08-26 on #692: rec=red, mute=green, **fx=purple**, replacing the blue
  /// [accent] FX previously borrowed). Kept distinct from [accent] on purpose:
  /// [accent] is the app-wide selected-control blue (tabs, rails, rows), so
  /// recolouring it would have turned every selection purple. FX is a MODE, not
  /// a selection, and reads as its own hue.
  ///
  /// [fx] is the label/outline colour; [fxSurface] is the **flat** fill the FX
  /// mode chip and the FX stage paint behind it (flat, not an alpha wash, for
  /// the same #737 reason [accentSurface] is — a mode fill must cover what it
  /// sits on, and the high-contrast flavor overrides it wholesale). The stage
  /// dressing itself recedes the meter (`meterColor` at 0.4 alpha) and paints
  /// the Scaffold [fxSurface]; it lays no separate tile wash.
  ///
  /// The [fx]-on-[fxSurface] pair carries the FX chip's 14px w700 label, so it
  /// clears the 4.5:1 AA floor (WCAG 1.4.3) in both flavors — the pair pinned
  /// in `test/theme/app_theme_test.dart`. High contrast is where FX slipped
  /// under AA before (#768/#770), so its pair is checked there too.
  final Color fx;
  final Color fxSurface;

  /// The caution colour for non-blocking notices (e.g. "no active outputs"),
  /// brightened in the high-contrast variant so it stays legible (WCAG 1.4.3).
  final Color warning;

  /// The [warning] family's wash and line, mirroring [recTint] and [recLine]:
  /// the fill and rule of a warning-tone notice (#1562). Tokens rather than an
  /// inline `warning.withValues(alpha: …)`, so the high-contrast flavour can
  /// lift them with the rest of the palette.
  final Color warningTint;
  final Color warningLine;

  /// Positive/confirmation colour (DS `success`), and its tinted wash — the
  /// [success] sibling of [recSurface], used behind pills that read positive
  /// (the mode pills' MUTE state). It is a token rather than an inline
  /// `success.withValues(alpha: …)` so the high-contrast flavor can boost it
  /// the way it boosts [recSurface]; a hardcoded alpha would pin mute at the
  /// dark flavor's fill and leave it visibly weaker than the REC pill beside
  /// it (#737).
  final Color success;
  final Color successSurface;

  /// The UI-chrome record red family (DS `rec`, `rec-surface`, `rec-tint`,
  /// `rec-line`, `rec-deep`): REC pills, armed banners, and armed-row tints.
  /// Distinct from the stage record hue (`LooperTheme.recordColor`,
  /// DS `signal-rec`) by design — chrome red is softer than stage red.
  final Color rec;
  final Color recSurface;
  final Color recTint;
  final Color recLine;
  final Color recDeep;

  final Color textPrimary;
  final Color textSecondary;
  final Color textTertiary;

  /// The dimmest text tier (DS `text-muted`, ~3.4:1 on [card]): large text
  /// and non-essential ornament only — never body copy (WCAG 1.4.3 applies
  /// to the three tiers above).
  final Color textMuted;

  /// Routing-graph send-role colours: wet (effected) and dry (clean).
  final Color wetRoute;
  final Color dryRoute;

  /// Eight distinct hues, one per lane (cycled), so a lane's node, cards, and
  /// wires share one traceable colour.
  final List<Color> lanePalette;

  /// The palette hue for [lane] (cycled past the palette length).
  Color laneColor(int lane) => lanePalette[lane % lanePalette.length];

  /// The outline + fill a chrome surface paints for [mode]: rec red over its
  /// wash, mute the design system's `success` green over its wash, FX [fx]
  /// purple over the flat [fxSurface] (owner's calls: rec=red / mute=green
  /// 2026-08-20 on #737/#693, fx=purple 2026-08-26 on #692 — replacing the blue
  /// [accent] FX used to borrow, which read as "just another selection").
  ///
  /// The single source for that mapping. It used to be a three-arm `switch`
  /// copy-pasted into the desktop `ModeIndicator` and the stage status bar's
  /// mode pill, each commented "these can never disagree" with nothing
  /// enforcing it and a test per widget that only ever checked its own arm
  /// (#768). A fourth mode, or a hue change, now edits one place.
  ///
  /// Both halves are TOKENS on purpose (#737): the fill was an inline
  /// `colour.withValues(alpha: 0.16)`, which the high-contrast flavor cannot
  /// reach — it lifts the washes to a heavier weight, so a hardcode pinned
  /// one chip at the dark flavor's fill while the pill beside it brightened.
  ///
  /// This is the CHROME family, for the surfaces that sit close to the eye.
  /// The two-metre readouts (`_ModeWord`, the 7" mode chip) deliberately read
  /// the LED palette instead, so the panel throws the same hues the pedal's
  /// own MODE LED does — see `console_readout_view.dart` for that reasoning.
  ({Color outline, Color fill}) modePair(InteractionMode mode) =>
      switch (mode) {
        InteractionMode.record => (outline: rec, fill: recSurface),
        InteractionMode.mute => (outline: success, fill: successSurface),
        InteractionMode.fx => (outline: fx, fill: fxSurface),
        // Amber, the hue the pedal's own MODE LED throws for custom — one
        // colour for the mode wherever it is shown.
        InteractionMode.custom ||
        InteractionMode.mixer ||
        InteractionMode.fade ||
        InteractionMode.reverse ||
        InteractionMode.speed ||
        InteractionMode.peel ||
        InteractionMode.tuner => (outline: ledAmber, fill: cardHigh),
        InteractionMode.multiply ||
        InteractionMode.divide ||
        InteractionMode.sessions => (outline: ledAmber, fill: cardHigh),
      };

  /// Pedal LED palette — the on-screen pedal faceplate renders the firmware's
  /// LED colors from these so they honor the high-contrast variant instead of
  /// hardcoding hues. [ledGreen]/[ledRed]/[ledAmber]/[ledBlue] map the pedal's
  /// `PedalTrackLed` / `GlobalColor` semantics and are not restylable;
  /// [ledOff] (an unlit dot) and [ringGlow] (the encoder ring's ambient rim
  /// when idle) are panel neutrals that follow the ramp's hue.
  final Color ledOff;
  final Color ledGreen;
  final Color ledRed;
  final Color ledAmber;
  final Color ledBlue;
  final Color ringGlow;

  /// Signal-surface recessed/gradient fills — the deep "instrument panel"
  /// backdrops that sit below the cards. Sourced from tokens (rather than raw
  /// literals) so the whole Signal surface deepens under the high-contrast
  /// variant instead of staying fixed while the rest of the palette shifts.
  ///
  /// [chromeGradientTop]/[chromeGradientBottom] paint the top chrome bar's
  /// vertical gradient; [chromeBar] is the flat hint-strip / legend fill;
  /// [meterTrack] is the recessed input level-meter groove; [pageGlow] is the
  /// inner stop of the page's radial backdrop; [knobFaceTop]/[knobFaceBottom]
  /// are the rotary knob's radial-gradient cap.
  final Color chromeGradientTop;
  final Color chromeGradientBottom;
  final Color chromeBar;
  final Color meterTrack;
  final Color pageGlow;

  /// The ground the Segno menu artwork is painted on. The Settings tiles fill
  /// with it so each picture sits on its tile without a visible square: the
  /// art is opaque on this exact colour, in every flavour.
  final Color menuArtGround;

  /// The 1 px line inside each Settings tile, the pen's `#556881`.
  final Color menuArtLine;

  /// The line around the Settings title bar's Power button, the pen's
  /// `#5f5f5f`.
  final Color menuPowerLine;

  /// The encoder's focus: the 3 px sky the redesign draws inside a focused
  /// control (`#38bdf8`, SEG-229), since amber now reads as overdub.
  final Color encoderFocus;

  /// The settings frame every Loop settings and Settings page is drawn in,
  /// as the pen draws it on all of them (`05 Loop setup / 01 Settings` and
  /// the section 05 to 08 screens).
  ///
  /// [frameBackground] is the page, `#111215`; [frameRule] the line under the
  /// top bar, `#3d3d3d`; [frameControlLine] the line around Back and Stage,
  /// `#515d6e`; [frameControlFill] Stage's fill, `#202735`; [frameText] the
  /// title and Stage's label, `#e7edf6`; [frameCrumb] the breadcrumb,
  /// `#b5b5b5`; [frameIcon] Back's chevron, `#f5f1e9`. Those are the dark
  /// flavour's; high contrast strengthens them (WCAG 1.4.11).
  final Color frameBackground;
  final Color frameRule;
  final Color frameControlLine;
  final Color frameControlFill;
  final Color frameText;
  final Color frameCrumb;
  final Color frameIcon;

  /// The panels drawn on the settings frame (the Instruments page, pen 54):
  /// a selected control's fill, `#2c3c52`, line, `#91abcd`, and text,
  /// `#edf3fc`; an unselected chip's fill, `#191f29`, and line, `#404b5d`;
  /// a value readout or second line, `#b4c5de`; a quiet legend, `#99a8be`;
  /// a slider's ground, `#14161b`, fill, `#7187a5`, and edge, `#d1e0f4`; a
  /// dialog's line, `#657893`; an unlit meter cell, `#273446`; and the well
  /// a touch keyboard sits in, `#090b0e`. The panels themselves are
  /// [frameControlFill] lined with [menuArtLine]. Those are the dark
  /// flavour's; high contrast strengthens them.
  final Color panelSelectedFill;
  final Color panelSelectedLine;
  final Color panelSelectedText;
  final Color panelChipFill;
  final Color panelChipLine;
  final Color panelValue;
  final Color panelQuiet;
  final Color panelSliderGround;
  final Color panelSliderFill;
  final Color panelSliderEdge;
  final Color panelDialogLine;
  final Color panelMeterCell;
  final Color panelWell;

  /// Touch calibration's target (pen 30, "Displays & touch calibration"): the
  /// ring, `#d8e8fa`, and [touchTargetLine] its crosshair, `#afc8e8`. Bright
  /// and cool on the calibration area so the eye finds the centre at once.
  final Color touchTarget;

  /// Touch calibration target's crosshair; see [touchTarget].
  final Color touchTargetLine;

  final Color knobFaceTop;
  final Color knobFaceBottom;

  /// The opacity a **disabled** control renders at (R26): a bypassed FX card's
  /// body, a disabled effect's summary chip, a chain-disabled summary row. The
  /// single source for disabled dimming, so no widget hardcodes an opacity —
  /// and so the high-contrast variant can dim less aggressively and keep the
  /// dimmed text legible (WCAG 1.4.3).
  final double disabledOpacity;

  /// The opacity a row renders at when a tap-to-trace is active and the row is
  /// not lit. Separate from [disabledOpacity] and deliberately deeper: this
  /// wraps whole rows whose contents may ALREADY carry the disabled dim, and
  /// the two multiply — so the pair is chosen to keep a dimmed control inside
  /// an untraced row legible rather than to be reused for disabled state.
  final double traceDimOpacity;

  /// The UI typeface (DS `font-ui`, bundled under `assets/fonts/`).
  static const String displayFont = 'Inter';

  /// The settings frame's typeface: the pen sets the top bar's breadcrumb and
  /// Stage, and the page title, in Arimo (bundled under `assets/fonts/`,
  /// Apache 2.0).
  static const String frameFont = 'Arimo';

  /// The main looper screen's legend face, after the Helvetica of the Segno
  /// printed overlay: Arimo, bundled under `assets/fonts/` and metric-matched
  /// to Arial. The appliance image carries no system fonts, so a face the app
  /// does not bundle draws no text at all there (#1524).
  static const String legendFont = frameFont;

  /// The monospace typeface used for numerics, gate/section labels, and any
  /// "machine" readout (channel ids, dB values, FX names) — DS `font-mono`,
  /// bundled under `assets/fonts/`.
  static const String monoFont = 'JetBrains Mono';

  /// The bundled faces a character missing from a text's own face is drawn
  /// from, in order: every text's fallback, set on the theme.
  ///
  /// Inter has no musical sharp or flat (U+266F, U+266D), which the Tuner's
  /// note names use, and the appliance has no system fonts to fall back to,
  /// so without these the glyph draws as nothing there (#1730). Arimo first,
  /// a sans close to Inter in shape and weight, which has the sharp; then
  /// JetBrains Mono, which has the flat and every other character the app's
  /// strings use (`test/theme/font_coverage_test.dart`).
  static const List<String> fontFallback = [frameFont, monoFont];

  @override
  SurfaceTheme copyWith({
    Color? background,
    Color? surface,
    Color? card,
    Color? cardHigh,
    Color? line,
    Color? control,
    Color? controlStrong,
    Color? scrim,
    Color? dropShadow,
    Color? borderHairline,
    Color? borderSubtle,
    Color? borderStrong,
    Color? accent,
    Color? onAccent,
    Color? accentSurface,
    Color? accentAlt,
    Color? holdTrack,
    Color? holdProgress,
    Color? holdPendingText,
    Color? fx,
    Color? fxSurface,
    Color? warning,
    Color? warningTint,
    Color? warningLine,
    Color? success,
    Color? successSurface,
    Color? rec,
    Color? recSurface,
    Color? recTint,
    Color? recLine,
    Color? recDeep,
    Color? textPrimary,
    Color? textSecondary,
    Color? textTertiary,
    Color? textMuted,
    Color? wetRoute,
    Color? dryRoute,
    List<Color>? lanePalette,
    Color? ledOff,
    Color? ledGreen,
    Color? ledRed,
    Color? ledAmber,
    Color? ledBlue,
    Color? ringGlow,
    Color? chromeGradientTop,
    Color? chromeGradientBottom,
    Color? chromeBar,
    Color? meterTrack,
    Color? pageGlow,
    Color? menuArtGround,
    Color? menuArtLine,
    Color? menuPowerLine,
    Color? encoderFocus,
    Color? frameBackground,
    Color? frameRule,
    Color? frameControlLine,
    Color? frameControlFill,
    Color? frameText,
    Color? frameCrumb,
    Color? frameIcon,
    Color? panelSelectedFill,
    Color? panelSelectedLine,
    Color? panelSelectedText,
    Color? panelChipFill,
    Color? panelChipLine,
    Color? panelValue,
    Color? panelQuiet,
    Color? panelSliderGround,
    Color? panelSliderFill,
    Color? panelSliderEdge,
    Color? panelDialogLine,
    Color? panelMeterCell,
    Color? panelWell,
    Color? touchTarget,
    Color? touchTargetLine,
    Color? knobFaceTop,
    Color? knobFaceBottom,
    double? disabledOpacity,
    double? traceDimOpacity,
  }) => SurfaceTheme(
    background: background ?? this.background,
    surface: surface ?? this.surface,
    card: card ?? this.card,
    cardHigh: cardHigh ?? this.cardHigh,
    line: line ?? this.line,
    control: control ?? this.control,
    controlStrong: controlStrong ?? this.controlStrong,
    scrim: scrim ?? this.scrim,
    dropShadow: dropShadow ?? this.dropShadow,
    borderHairline: borderHairline ?? this.borderHairline,
    borderSubtle: borderSubtle ?? this.borderSubtle,
    borderStrong: borderStrong ?? this.borderStrong,
    accent: accent ?? this.accent,
    onAccent: onAccent ?? this.onAccent,
    accentSurface: accentSurface ?? this.accentSurface,
    accentAlt: accentAlt ?? this.accentAlt,
    holdTrack: holdTrack ?? this.holdTrack,
    holdProgress: holdProgress ?? this.holdProgress,
    holdPendingText: holdPendingText ?? this.holdPendingText,
    fx: fx ?? this.fx,
    fxSurface: fxSurface ?? this.fxSurface,
    warning: warning ?? this.warning,
    warningTint: warningTint ?? this.warningTint,
    warningLine: warningLine ?? this.warningLine,
    success: success ?? this.success,
    successSurface: successSurface ?? this.successSurface,
    rec: rec ?? this.rec,
    recSurface: recSurface ?? this.recSurface,
    recTint: recTint ?? this.recTint,
    recLine: recLine ?? this.recLine,
    recDeep: recDeep ?? this.recDeep,
    textPrimary: textPrimary ?? this.textPrimary,
    textSecondary: textSecondary ?? this.textSecondary,
    textTertiary: textTertiary ?? this.textTertiary,
    textMuted: textMuted ?? this.textMuted,
    wetRoute: wetRoute ?? this.wetRoute,
    dryRoute: dryRoute ?? this.dryRoute,
    lanePalette: lanePalette ?? this.lanePalette,
    ledOff: ledOff ?? this.ledOff,
    ledGreen: ledGreen ?? this.ledGreen,
    ledRed: ledRed ?? this.ledRed,
    ledAmber: ledAmber ?? this.ledAmber,
    ledBlue: ledBlue ?? this.ledBlue,
    ringGlow: ringGlow ?? this.ringGlow,
    chromeGradientTop: chromeGradientTop ?? this.chromeGradientTop,
    chromeGradientBottom: chromeGradientBottom ?? this.chromeGradientBottom,
    chromeBar: chromeBar ?? this.chromeBar,
    meterTrack: meterTrack ?? this.meterTrack,
    pageGlow: pageGlow ?? this.pageGlow,
    menuArtGround: menuArtGround ?? this.menuArtGround,
    menuArtLine: menuArtLine ?? this.menuArtLine,
    menuPowerLine: menuPowerLine ?? this.menuPowerLine,
    encoderFocus: encoderFocus ?? this.encoderFocus,
    frameBackground: frameBackground ?? this.frameBackground,
    frameRule: frameRule ?? this.frameRule,
    frameControlLine: frameControlLine ?? this.frameControlLine,
    frameControlFill: frameControlFill ?? this.frameControlFill,
    frameText: frameText ?? this.frameText,
    frameCrumb: frameCrumb ?? this.frameCrumb,
    frameIcon: frameIcon ?? this.frameIcon,
    panelSelectedFill: panelSelectedFill ?? this.panelSelectedFill,
    panelSelectedLine: panelSelectedLine ?? this.panelSelectedLine,
    panelSelectedText: panelSelectedText ?? this.panelSelectedText,
    panelChipFill: panelChipFill ?? this.panelChipFill,
    panelChipLine: panelChipLine ?? this.panelChipLine,
    panelValue: panelValue ?? this.panelValue,
    panelQuiet: panelQuiet ?? this.panelQuiet,
    panelSliderGround: panelSliderGround ?? this.panelSliderGround,
    panelSliderFill: panelSliderFill ?? this.panelSliderFill,
    panelSliderEdge: panelSliderEdge ?? this.panelSliderEdge,
    panelDialogLine: panelDialogLine ?? this.panelDialogLine,
    panelMeterCell: panelMeterCell ?? this.panelMeterCell,
    panelWell: panelWell ?? this.panelWell,
    touchTarget: touchTarget ?? this.touchTarget,
    touchTargetLine: touchTargetLine ?? this.touchTargetLine,
    knobFaceTop: knobFaceTop ?? this.knobFaceTop,
    knobFaceBottom: knobFaceBottom ?? this.knobFaceBottom,
    disabledOpacity: disabledOpacity ?? this.disabledOpacity,
    traceDimOpacity: traceDimOpacity ?? this.traceDimOpacity,
  );

  @override
  SurfaceTheme lerp(ThemeExtension<SurfaceTheme>? other, double t) {
    if (other is! SurfaceTheme) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t) ?? a;
    return SurfaceTheme(
      background: c(background, other.background),
      surface: c(surface, other.surface),
      card: c(card, other.card),
      cardHigh: c(cardHigh, other.cardHigh),
      line: c(line, other.line),
      control: c(control, other.control),
      controlStrong: c(controlStrong, other.controlStrong),
      scrim: c(scrim, other.scrim),
      dropShadow: c(dropShadow, other.dropShadow),
      borderHairline: c(borderHairline, other.borderHairline),
      borderSubtle: c(borderSubtle, other.borderSubtle),
      borderStrong: c(borderStrong, other.borderStrong),
      accent: c(accent, other.accent),
      onAccent: c(onAccent, other.onAccent),
      accentSurface: c(accentSurface, other.accentSurface),
      accentAlt: c(accentAlt, other.accentAlt),
      holdTrack: c(holdTrack, other.holdTrack),
      holdProgress: c(holdProgress, other.holdProgress),
      holdPendingText: c(holdPendingText, other.holdPendingText),
      fx: c(fx, other.fx),
      fxSurface: c(fxSurface, other.fxSurface),
      warning: c(warning, other.warning),
      warningTint: c(warningTint, other.warningTint),
      warningLine: c(warningLine, other.warningLine),
      success: c(success, other.success),
      successSurface: c(successSurface, other.successSurface),
      rec: c(rec, other.rec),
      recSurface: c(recSurface, other.recSurface),
      recTint: c(recTint, other.recTint),
      recLine: c(recLine, other.recLine),
      recDeep: c(recDeep, other.recDeep),
      textPrimary: c(textPrimary, other.textPrimary),
      textSecondary: c(textSecondary, other.textSecondary),
      textTertiary: c(textTertiary, other.textTertiary),
      textMuted: c(textMuted, other.textMuted),
      wetRoute: c(wetRoute, other.wetRoute),
      dryRoute: c(dryRoute, other.dryRoute),
      ledOff: c(ledOff, other.ledOff),
      ledGreen: c(ledGreen, other.ledGreen),
      ledRed: c(ledRed, other.ledRed),
      ledAmber: c(ledAmber, other.ledAmber),
      ledBlue: c(ledBlue, other.ledBlue),
      ringGlow: c(ringGlow, other.ringGlow),
      chromeGradientTop: c(chromeGradientTop, other.chromeGradientTop),
      chromeGradientBottom: c(chromeGradientBottom, other.chromeGradientBottom),
      chromeBar: c(chromeBar, other.chromeBar),
      meterTrack: c(meterTrack, other.meterTrack),
      pageGlow: c(pageGlow, other.pageGlow),
      menuArtGround: c(menuArtGround, other.menuArtGround),
      menuArtLine: c(menuArtLine, other.menuArtLine),
      menuPowerLine: c(menuPowerLine, other.menuPowerLine),
      encoderFocus: c(encoderFocus, other.encoderFocus),
      frameBackground: c(frameBackground, other.frameBackground),
      frameRule: c(frameRule, other.frameRule),
      frameControlLine: c(frameControlLine, other.frameControlLine),
      frameControlFill: c(frameControlFill, other.frameControlFill),
      frameText: c(frameText, other.frameText),
      frameCrumb: c(frameCrumb, other.frameCrumb),
      frameIcon: c(frameIcon, other.frameIcon),
      panelSelectedFill: c(panelSelectedFill, other.panelSelectedFill),
      panelSelectedLine: c(panelSelectedLine, other.panelSelectedLine),
      panelSelectedText: c(panelSelectedText, other.panelSelectedText),
      panelChipFill: c(panelChipFill, other.panelChipFill),
      panelChipLine: c(panelChipLine, other.panelChipLine),
      panelValue: c(panelValue, other.panelValue),
      panelQuiet: c(panelQuiet, other.panelQuiet),
      panelSliderGround: c(panelSliderGround, other.panelSliderGround),
      panelSliderFill: c(panelSliderFill, other.panelSliderFill),
      panelSliderEdge: c(panelSliderEdge, other.panelSliderEdge),
      panelDialogLine: c(panelDialogLine, other.panelDialogLine),
      panelMeterCell: c(panelMeterCell, other.panelMeterCell),
      panelWell: c(panelWell, other.panelWell),
      touchTarget: c(touchTarget, other.touchTarget),
      touchTargetLine: c(touchTargetLine, other.touchTargetLine),
      knobFaceTop: c(knobFaceTop, other.knobFaceTop),
      knobFaceBottom: c(knobFaceBottom, other.knobFaceBottom),
      disabledOpacity:
          lerpDouble(disabledOpacity, other.disabledOpacity, t) ??
          disabledOpacity,
      traceDimOpacity:
          lerpDouble(traceDimOpacity, other.traceDimOpacity, t) ??
          traceDimOpacity,
      lanePalette: [
        for (var i = 0; i < lanePalette.length; i++)
          c(
            lanePalette[i],
            i < other.lanePalette.length
                ? other.lanePalette[i]
                : lanePalette[i],
          ),
      ],
    );
  }

  /// The shared dark "setup surface" tokens used by onboarding, settings, and
  /// the routing graphs. The same values in every [ThemeData] variant — these
  /// surfaces read identically regardless of the active app theme.
  ///
  /// The neutral ramp is the DS's neutral grey (the pre-#499 ramp was
  /// blue-tinted). Text tokens meet WCAG 2.2 AA contrast (1.4.3) against
  /// [card]: `textSecondary` ~6.5:1, `textTertiary` ~5.3:1; [textMuted] is
  /// below the body-copy floor by design (see its doc).
  static const SurfaceTheme dark = SurfaceTheme(
    background: Color(0xFF0B0B0C),
    surface: Color(0xFF141417),
    card: Color(0xFF161618),
    cardHigh: Color(0xFF1E1E21),
    line: Color(0xFF2A2A2E),
    control: Color(0xFF26262A),
    controlStrong: Color(0xFF3A3A40),
    scrim: Color(0x6B08080A),
    dropShadow: Color(0x99000000),
    borderHairline: Color(0x0BFFFFFF),
    borderSubtle: Color(0x1FFFFFFF),
    borderStrong: Color(0xFF3A3A40),
    accent: Color(0xFF3B82F6),
    onAccent: Color(0xFFFFFFFF),
    // Darkened from the pen's #16233D (4.25:1 under `accent`) to clear AA on
    // the FX chip's label — see the token's doc (#768).
    accentSurface: Color(0xFF121C31),
    accentAlt: Color(0xFF738CF2),
    holdTrack: Color(0xFF303B4B),
    holdProgress: Color(0xFFA8C7FA),
    holdPendingText: Color(0xFFD2E3FF),
    // #692: FX mode = purple. `fx` on the flat `fxSurface` measures 4.74:1
    // (>= AA for the 14px w700 chip label); on bg-base 5.32:1. Both pinned in
    // app_theme_test.dart.
    fx: Color(0xFFA06BE0),
    fxSurface: Color(0xFF1E1430),
    warning: Color(0xFFE0A94A),
    warningTint: Color(0x21E0A94A),
    warningLine: Color(0x66E0A94A),
    success: Color(0xFF30A46C),
    successSurface: Color(0x2430A46C),
    rec: Color(0xFFE5484D),
    recSurface: Color(0x24E5484D),
    recTint: Color(0x21E5484D),
    recLine: Color(0x66E5484D),
    recDeep: Color(0xFF2A1214),
    textPrimary: Color(0xFFF3F4F7),
    textSecondary: Color(0xFF9A9AA2),
    textTertiary: Color(0xFF8A8A92),
    textMuted: Color(0xFF6B6B73),
    wetRoute: Color(0xFF3B82F6),
    dryRoute: Color(0xFFF59E0B),
    lanePalette: [
      Color(0xFF3B82F6), // blue
      Color(0xFFF59E0B), // amber
      Color(0xFF2DD4BF), // teal
      Color(0xFFA78BFA), // violet
      Color(0xFFF472B6), // pink
      Color(0xFF34D399), // green
      Color(0xFFFB923C), // orange
      Color(0xFF38BDF8), // sky
    ],
    ledOff: Color(0xFF232325),
    ledGreen: Color(0xFF34D399),
    ledRed: Color(0xFFEF4444),
    ledAmber: Color(0xFFF59E0B),
    ledBlue: Color(0xFF3B82F6),
    ringGlow: Color(0xFF3A3A3D),
    chromeGradientTop: Color(0xFF111113),
    chromeGradientBottom: Color(0xFF0C0C0D),
    chromeBar: Color(0xFF0B0B0C),
    meterTrack: Color(0xFF0E0E0F),
    pageGlow: Color(0xFF121214),
    menuArtGround: Color(0xFF202735),
    menuArtLine: Color(0xFF556881),
    menuPowerLine: Color(0xFF5F5F5F),
    encoderFocus: Color(0xFF38BDF8),
    frameBackground: Color(0xFF111215),
    frameRule: Color(0xFF3D3D3D),
    frameControlLine: Color(0xFF515D6E),
    frameControlFill: Color(0xFF202735),
    frameText: Color(0xFFE7EDF6),
    frameCrumb: Color(0xFFB5B5B5),
    frameIcon: Color(0xFFF5F1E9),
    panelSelectedFill: Color(0xFF2C3C52),
    panelSelectedLine: Color(0xFF91ABCD),
    panelSelectedText: Color(0xFFEDF3FC),
    panelChipFill: Color(0xFF191F29),
    panelChipLine: Color(0xFF404B5D),
    panelValue: Color(0xFFB4C5DE),
    panelQuiet: Color(0xFF99A8BE),
    panelSliderGround: Color(0xFF14161B),
    panelSliderFill: Color(0xFF7187A5),
    panelSliderEdge: Color(0xFFD1E0F4),
    panelDialogLine: Color(0xFF657893),
    panelMeterCell: Color(0xFF273446),
    panelWell: Color(0xFF090B0E),
    touchTarget: Color(0xFFD8E8FA),
    touchTargetLine: Color(0xFFAFC8E8),
    knobFaceTop: Color(0xFF232325),
    knobFaceBottom: Color(0xFF121214),
    disabledOpacity: 0.4,
    traceDimOpacity: 0.28,
  );

  /// The 7" readout's variant of [dark], read from two metres on a panel
  /// whose backlight bleeds into its blacks (#1674, owner decision 3). Only
  /// its two dimmest tiers change; every other token is [dark]'s, and the
  /// main screen keeps [dark] unchanged.
  ///
  /// - [textMuted] takes [dark]'s [textTertiary] grey: 5.9:1 on the readout's
  ///   background and 5.3:1 on [card], up from 3.8:1 and 3.4:1. Everything the
  ///   readout draws in the muted tier lifts with it: "Empty", the BPM unit,
  ///   the Loop panel's section labels, lock icons and dotted rule, the tempo
  ///   keypad's title, and the waveform's bar numbers.
  /// - [borderSubtle] is an opaque grey, 2.05:1 against [card] instead of the
  ///   12% white's 1.41:1: the footer strip, the Loop panel's tempo card and
  ///   the plain buttons' edges. Opaque, so its contrast does not depend on
  ///   what is under it. On the readout this token is only ever a border; the
  ///   theme's ink tiers keep [dark]'s alpha (`AppTheme.readout`).
  static final SurfaceTheme readout = dark.copyWith(
    textMuted: dark.textTertiary,
    borderSubtle: const Color(0xFF4A4A50),
  );

  /// High-contrast variant of [dark], selected automatically when the OS
  /// reports a high-contrast preference (macOS "Increase Contrast" / Windows
  /// High Contrast, surfaced via `MediaQuery.highContrast`). Text rises toward
  /// pure white, lines clear the 3:1 non-text threshold (1.4.11), and the
  /// route/lane hues brighten so wiring stays distinguishable.
  ///
  /// Re-derived from the pre-#499 HC palette by the rule "preserve lightness,
  /// drop the blue tint" so it matches the DS's neutral ramp; the measured
  /// contrast floors are asserted relationally in `test/theme/`.
  static const SurfaceTheme highContrast = SurfaceTheme(
    background: Color(0xFF000000),
    surface: Color(0xFF000000),
    card: Color(0xFF0A0A0B),
    cardHigh: Color(0xFF171719),
    line: Color(0xFF6E6E6E),
    control: Color(0xFF2E2E30),
    controlStrong: Color(0xFF4A4A4C),
    scrim: Color(0xA0000000),
    dropShadow: Color(0xCC000000),
    borderHairline: Color(0x1FFFFFFF),
    borderSubtle: Color(0x3DFFFFFF),
    borderStrong: Color(0xFF8A8A8A),
    accent: Color(0xFF6BA8FF),
    onAccent: Color(0xFF000000),
    // Darkened from #234069 (4.32:1 under `accent` — below AA, in the flavor
    // that exists for contrast) so the FX chip's label clears 4.5:1 (#768).
    accentSurface: Color(0xFF203A5E),
    accentAlt: Color(0xFF9AB4FF),
    holdTrack: Color(0xFF4A586C),
    holdProgress: Color(0xFFC6DAFF),
    holdPendingText: Color(0xFFFFFFFF),
    // #692: the FX purple, lifted for the high-contrast flavor — `fx` on
    // `fxSurface` measures 6.83:1, on black 10.53:1 (this is the flavor where
    // FX slipped under AA before, #768/#770, so it is checked explicitly).
    fx: Color(0xFFC9A8FF),
    fxSurface: Color(0xFF33245A),
    warning: Color(0xFFFFD27A),
    warningTint: Color(0x2EFFD27A),
    warningLine: Color(0x99FFD27A),
    success: Color(0xFF6EE7B7),
    successSurface: Color(0x336EE7B7),
    rec: Color(0xFFFF6B6B),
    recSurface: Color(0x33FF6B6B),
    recTint: Color(0x2EFF6B6B),
    recLine: Color(0x99FF6B6B),
    recDeep: Color(0xFF361619),
    textPrimary: Color(0xFFFFFFFF),
    textSecondary: Color(0xFFD8D8D8),
    textTertiary: Color(0xFFB4B4B4),
    textMuted: Color(0xFF9A9A9A),
    wetRoute: Color(0xFF6BA8FF),
    dryRoute: Color(0xFFFFC04D),
    lanePalette: [
      Color(0xFF6BA8FF), // blue
      Color(0xFFFFC04D), // amber
      Color(0xFF5EEAD4), // teal
      Color(0xFFC4B5FD), // violet
      Color(0xFFF9A8D4), // pink
      Color(0xFF6EE7B7), // green
      Color(0xFFFDBA74), // orange
      Color(0xFF7DD3FC), // sky
    ],
    ledOff: Color(0xFF3A3A3C),
    ledGreen: Color(0xFF6EE7B7),
    ledRed: Color(0xFFFF6B6B),
    ledAmber: Color(0xFFFFC04D),
    ledBlue: Color(0xFF6BA8FF),
    ringGlow: Color(0xFF6E6E6E),
    chromeGradientTop: Color(0xFF0B0B0C),
    chromeGradientBottom: Color(0xFF050506),
    chromeBar: Color(0xFF060607),
    meterTrack: Color(0xFF040405),
    pageGlow: Color(0xFF0B0B0C),
    menuArtGround: Color(0xFF202735),
    menuArtLine: Color(0xFF556881),
    menuPowerLine: Color(0xFF5F5F5F),
    encoderFocus: Color(0xFF38BDF8),
    // The pen's frame at high contrast: the page goes to this flavour's
    // black, the rule and the control lines to its `line` and `borderStrong`
    // (Back has no fill, so its line is its only edge and must clear 3:1),
    // and the text to its white and `textSecondary`.
    frameBackground: Color(0xFF000000),
    frameRule: Color(0xFF6E6E6E),
    frameControlLine: Color(0xFF8A8A8A),
    frameControlFill: Color(0xFF202735),
    frameText: Color(0xFFFFFFFF),
    frameCrumb: Color(0xFFD8D8D8),
    frameIcon: Color(0xFFFFFFFF),
    panelSelectedFill: Color(0xFF34507A),
    panelSelectedLine: Color(0xFFC4D7F0),
    panelSelectedText: Color(0xFFFFFFFF),
    panelChipFill: Color(0xFF0A0D12),
    panelChipLine: Color(0xFF8A9AB0),
    panelValue: Color(0xFFD8E4F4),
    panelQuiet: Color(0xFFC8D2E0),
    panelSliderGround: Color(0xFF000000),
    panelSliderFill: Color(0xFF9AB4D8),
    panelSliderEdge: Color(0xFFFFFFFF),
    panelDialogLine: Color(0xFF9AAAC2),
    panelMeterCell: Color(0xFF3A4A60),
    panelWell: Color(0xFF000000),
    touchTarget: Color(0xFFFFFFFF),
    touchTargetLine: Color(0xFFFFFFFF),
    knobFaceTop: Color(0xFF2E2E30),
    knobFaceBottom: Color(0xFF171719),
    // Dim less than [dark]: a disabled control must still clear the contrast
    // floor under the high-contrast preference.
    disabledOpacity: 0.62,
    // Lifted alongside [disabledOpacity]: an untraced row holding a disabled
    // control multiplies the two, and high contrast must stay readable.
    traceDimOpacity: 0.5,
  );
}

/// Ergonomic access to the [SurfaceTheme] from a [BuildContext].
extension SurfaceThemeX on BuildContext {
  /// The [SurfaceTheme] for this context.
  SurfaceTheme get surface => Theme.of(this).extension<SurfaceTheme>()!;
}
