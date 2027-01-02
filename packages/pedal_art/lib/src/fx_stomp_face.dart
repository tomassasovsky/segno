import 'dart:math' as math;

import 'package:equatable/equatable.dart';
import 'package:pedal_art/src/fx_stomp_spec.dart';

/// What one pedal shows: how it looks ([spec]), its knobs and its LED.
class FxStompFace extends Equatable {
  /// Creates an [FxStompFace].
  new({
    required this.spec,
    required this.knobs,
    this.led = FxStompLed.on,
    this.live = true,
    String? name,
  }) : name = name ?? spec.name,
       assert(
         knobs.length <= spec.face.maxKnobs,
         'a face draws at most its maxKnobs knobs',
       );

  /// How the pedal looks.
  final FxStompSpec spec;

  /// The name printed on it: the look's own ([FxStompSpec.name]) unless the
  /// pedal names itself.
  final String name;

  /// The knobs, in reading order: at most the face's
  /// [FxStompFaceKind.maxKnobs].
  final List<FxStompKnob> knobs;

  /// What the LED shows.
  final FxStompLed led;

  /// Whether the knobs follow the effect, so they turn on a layer of their
  /// own. A still pedal's never turn.
  final bool live;

  /// The same pedal with its LED showing [led].
  FxStompFace withLed(FxStompLed led) =>
      FxStompFace(spec: spec, name: name, knobs: knobs, led: led, live: live);

  @override
  List<Object?> get props => [spec, name, knobs, led, live];
}

/// What a pedal's LED shows.
enum FxStompLed {
  /// Lit, with its glow: the effect is engaged.
  on,

  /// Dark: the effect is bypassed.
  off,

  /// Its lens, unlit and not dark: a still pedal, which shows no state
  /// because its surface does not follow the rig.
  still,
}

/// One knob on a pedal.
class FxStompKnob extends Equatable {
  /// Creates an [FxStompKnob].
  const new({required this.label, required this.setting, this.value});

  /// The label under the knob.
  final String label;

  /// Where the knob points, from 0 (fully left) to 1 (fully right).
  final double setting;

  /// The setting as the pedal prints it ([FxStompFaceKind.dial]), or `null`
  /// for none.
  final String? value;

  @override
  List<Object?> get props => [label, setting, value];
}

/// The controls a pedal of [look] shows as knobs on a face with room for
/// [room], as positions into [controls]: the entry's own, each with its key.
///
/// Every control while they fit. A variant with more shows the first [room]
/// in the order of [controls], except where [kFxStompKnobKeys] names the ones
/// a look's pedal shows instead.
List<int> fxStompKnobs(
  String look,
  ({List<int> params, List<String> keys}) controls, {
  required int room,
}) {
  final count = controls.keys.length;
  if (count <= room) return [for (var i = 0; i < count; i++) i];
  final preferred = kFxStompKnobKeys[look] ?? const <String>{};
  final picked = [
    for (var i = 0; i < count; i++)
      if (preferred.contains(controls.keys[i])) i,
  ];
  // The table's controls first, then the rest in order until the face is
  // full: a face never holds more than [room], nor fewer while there are
  // controls left.
  return [
    ...picked.take(room),
    ...[
      for (var i = 0; i < count; i++)
        if (!picked.contains(i)) i,
    ].take(room - math.min(room, picked.length)),
  ]..sort();
}

/// The controls a module's pedal shows when its variant has more than its
/// face holds, by control key, where the first ones would be the wrong ones.
///
/// Ed's Rack's four-band EQ lists every band's cut, gain, frequency and Q,
/// so its first six are the low band and a mid. Its module face shows the
/// four band gains, which is what every other four-band EQ variant shows,
/// and the two cuts. The Harmonizer lists its choices first; its pedal shows
/// the levels, which count in both of its modes.
const Map<String, Set<String>> kFxStompKnobKeys = {
  'Four-band EQ': {
    'low_cut',
    'low_gain',
    'lo_mid_gain',
    'hi_mid_gain',
    'high_gain',
    'high_cut',
  },
  'Harmonizer': {'lead_level', 'harm_level', 'voice_1_level', 'voice_2_level'},
};
