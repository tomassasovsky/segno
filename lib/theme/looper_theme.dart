import 'dart:math' show ln10, log;

import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/model/meter_scale.dart';
import 'package:segno/theme/surface_theme.dart';

export 'package:segno/looper/model/meter_scale.dart'
    show kClipPeak, kMeterFloorDb, meterPeak;

/// Maps engine peak amplitude (`0..1`) to meter fill (`0..1`), linear in
/// decibels over [kMeterFloorDb]..0 dBFS.
///
/// dB-linear so the fill lines up with the shared dBFS scale drawn beside the
/// track columns (the accepted stage): a -18 dBFS peak sits 70% of the way
/// up, exactly where the scale says -18. Full scale maps to 100%; silence and
/// anything under the floor to 0.
double peakMeterFill(double peak) {
  if (peak <= 0) return 0;
  final db = 20 * log(peak.clamp(0.0, 1.0)) / ln10;
  return ((db - kMeterFloorDb) / -kMeterFloorDb).clamp(0.0, 1.0);
}

/// The dB marks the track column's meter draws, with the height each sits
/// at (`LOOK AND FEEL / TrackMeter`): 0 dB at 90%, -12 at 65%, -24 at 40%
/// and -48 at 15%.
const List<({double db, double height})> kStageMeterMarks = [
  (db: 0, height: 0.9),
  (db: -12, height: 0.65),
  (db: -24, height: 0.4),
  (db: -48, height: 0.15),
];

/// Maps engine peak amplitude (`0..1`) to the track column meter's fill,
/// through the board's marks ([kStageMeterMarks]) and down to nothing at
/// [kMeterFloorDb], so a level sits at the mark that names it.
double stageMeterFill(double peak) {
  if (peak <= 0) return 0;
  final db = 20 * log(peak.clamp(0.0, 1.0)) / ln10;
  final points = [...kStageMeterMarks, (db: kMeterFloorDb, height: 0.0)];
  if (db >= points.first.db) return points.first.height;
  for (var i = 1; i < points.length; i++) {
    final upper = points[i - 1];
    final lower = points[i];
    if (db >= lower.db) {
      final t = (db - lower.db) / (upper.db - lower.db);
      return lower.height + t * (upper.height - lower.height);
    }
  }
  return 0;
}

/// The distinct appearances a track meter (peak bar) can take. A `muted`
/// case overlays the track's transport state, so the per-mode meter tables
/// key off a single concept.
enum LooperMeterState {
  /// No audio recorded.
  empty,

  /// Capturing the first pass.
  recording,

  /// Summing input into the existing loop.
  overdubbing,

  /// Looping playback.
  playing,

  /// Playback halted; buffer retained.
  stopped,

  /// Muted (overlays any state).
  muted,
}

/// The two ends of a meter's vertical gradient: `top` at the top of the fill,
/// `bottom` at its foot. The gradient spans the fill, not the meter, so a
/// quiet bar is as bright at its top as a loud one.
typedef MeterGradient = ({Color top, Color bottom});

/// Segno-specific design tokens layered on top of [ThemeData] via a
/// [ThemeExtension], so the looper grid and visualizer pick up per-mode colors
/// (per-track accents, waveform stroke, tile surfaces) without hard-coding them
/// in widgets.
@immutable
class LooperTheme extends ThemeExtension<LooperTheme> {
  /// Creates a [LooperTheme].
  const new({
    required this.tileBackground,
    required this.tileBorder,
    required this.waveformColors,
    required this.waveformBackground,
    required this.recordColor,
    required this.recordMeterColors,
    required this.muteMeterColors,
    required this.stageMeterGradients,
    required this.toolbarIconColor,
  });

  /// Background of a track tile.
  final Color tileBackground;

  /// Border/divider color on a track tile.
  final Color tileBorder;

  /// Waveform stroke/fill colors by [LooperMeterState].
  ///
  /// The waveform is part of the same transport legend as the track meter and
  /// the pedal LEDs, so it keys off the same state vocabulary rather than
  /// carrying one fixed accent: the surface says what the track is *doing*, not
  /// merely that it is a waveform.
  final Map<LooperMeterState, Color> waveformColors;

  /// Background behind the waveform. A neutral that re-tints with the palette
  /// ramp — not part of the state legend above.
  final Color waveformBackground;

  /// The STAGE record red (DS `signal-rec`): the transport's beat-indicator
  /// dots and a track's pending-arm badge, the two surfaces that still read
  /// it.
  ///
  /// It no longer dresses the mode indicator, which this doc used to name:
  /// that chip and the stage status bar's pill both take the softer UI-chrome
  /// red from [SurfaceTheme.modePair] (#737, #768). The two reds are distinct
  /// by design — see [SurfaceTheme.rec].
  final Color recordColor;

  /// Track-meter (peak bar) colors by [LooperMeterState] in record mode.
  final Map<LooperMeterState, Color> recordMeterColors;

  /// Track-meter (peak bar) colors by [LooperMeterState] in mute mode.
  final Map<LooperMeterState, Color> muteMeterColors;

  /// The Tracks view's track meter fill by [LooperMeterState] (SEG-114): each
  /// state keeps its colour as a gradient that darkens toward the foot of the
  /// bar, as the Looper X's level meter does. The other track meters (the
  /// Mixer's) and the progress bar stay solid in [meterColor].
  final Map<LooperMeterState, MeterGradient> stageMeterGradients;

  /// Icon color for the toolbar's unarmed/neutral icon buttons (Play/Stop
  /// All, Clear All, Signal, Settings, Session, and the
  /// unarmed performance-record button).
  final Color toolbarIconColor;

  /// The meter color for [state] in the current mode ([mode] selects the
  /// mute or record table). Transparent if the table omits it.
  ///
  /// FX and Custom share the Mute table. The meters continue to show the
  /// track's transport state independently of its pedal assignments.
  Color meterColor(LooperMeterState state, {required InteractionMode mode}) =>
      switch (mode) {
        InteractionMode.mute ||
        InteractionMode.fx ||
        InteractionMode.custom ||
        InteractionMode.mixer ||
        InteractionMode.fade ||
        InteractionMode.reverse ||
        InteractionMode.speed ||
        InteractionMode.transpose ||
        InteractionMode.quantize ||
        InteractionMode.tempo ||
        InteractionMode.bounce ||
        InteractionMode.backing ||
        InteractionMode.peel ||
        InteractionMode.tuner => muteMeterColors,
        InteractionMode.multiply ||
        InteractionMode.divide ||
        InteractionMode.sessions => muteMeterColors,
        InteractionMode.record => recordMeterColors,
      }[state] ??
      Colors.transparent;

  /// The Tracks view's meter gradient for [state]. Transparent if the table
  /// omits it. No per-mode split: the stage meter shows the track's state
  /// alone, and the record and mute tables of [meterColor] agree on every
  /// state.
  MeterGradient stageMeterGradient(LooperMeterState state) =>
      stageMeterGradients[state] ??
      (top: Colors.transparent, bottom: Colors.transparent);

  /// The waveform color for [state]. Transparent if the table omits it.
  ///
  /// Unlike the meters there is no per-mode split: the waveform draws the
  /// mixed output, and no interaction mode changes what that means.
  Color waveformColor(LooperMeterState state) =>
      waveformColors[state] ?? Colors.transparent;

  @override
  LooperTheme copyWith({
    Color? tileBackground,
    Color? tileBorder,
    Map<LooperMeterState, Color>? waveformColors,
    Color? waveformBackground,
    Color? recordColor,
    Map<LooperMeterState, Color>? recordMeterColors,
    Map<LooperMeterState, Color>? muteMeterColors,
    Map<LooperMeterState, MeterGradient>? stageMeterGradients,
    Color? toolbarIconColor,
  }) => LooperTheme(
    tileBackground: tileBackground ?? this.tileBackground,
    tileBorder: tileBorder ?? this.tileBorder,
    waveformColors: waveformColors ?? this.waveformColors,
    waveformBackground: waveformBackground ?? this.waveformBackground,
    recordColor: recordColor ?? this.recordColor,
    recordMeterColors: recordMeterColors ?? this.recordMeterColors,
    muteMeterColors: muteMeterColors ?? this.muteMeterColors,
    stageMeterGradients: stageMeterGradients ?? this.stageMeterGradients,
    toolbarIconColor: toolbarIconColor ?? this.toolbarIconColor,
  );

  static Map<K, MeterGradient> _lerpGradientMap<K>(
    Map<K, MeterGradient> a,
    Map<K, MeterGradient> b,
    double t,
  ) => {
    for (final MapEntry(:key, :value) in a.entries)
      key: (
        top: Color.lerp(value.top, b[key]?.top, t) ?? value.top,
        bottom: Color.lerp(value.bottom, b[key]?.bottom, t) ?? value.bottom,
      ),
  };

  static Map<K, Color> _lerpColorMap<K>(
    Map<K, Color> a,
    Map<K, Color> b,
    double t,
  ) => {
    for (final entry in a.entries)
      entry.key: Color.lerp(entry.value, b[entry.key], t) ?? entry.value,
  };

  @override
  LooperTheme lerp(ThemeExtension<LooperTheme>? other, double t) {
    if (other is! LooperTheme) return this;
    return LooperTheme(
      tileBackground:
          Color.lerp(tileBackground, other.tileBackground, t) ?? tileBackground,
      tileBorder: Color.lerp(tileBorder, other.tileBorder, t) ?? tileBorder,
      waveformColors: _lerpColorMap(waveformColors, other.waveformColors, t),
      waveformBackground:
          Color.lerp(waveformBackground, other.waveformBackground, t) ??
          waveformBackground,
      recordColor: Color.lerp(recordColor, other.recordColor, t) ?? recordColor,
      recordMeterColors: _lerpColorMap(
        recordMeterColors,
        other.recordMeterColors,
        t,
      ),
      muteMeterColors: _lerpColorMap(muteMeterColors, other.muteMeterColors, t),
      stageMeterGradients: _lerpGradientMap(
        stageMeterGradients,
        other.stageMeterGradients,
        t,
      ),
      toolbarIconColor:
          Color.lerp(toolbarIconColor, other.toolbarIconColor, t) ??
          toolbarIconColor,
    );
  }
}
