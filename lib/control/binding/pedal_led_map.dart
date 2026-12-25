import 'package:equatable/equatable.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/looper/model/interaction_mode.dart';

/// What a lit pedal is showing. [PedalLight.of] says which of these take one
/// of the Pedal lights; the rest show the pedal's own colour (Setup › Pedal
/// colours), and MODE the mode's.
enum PedalLedState {
  /// Capturing a first pass.
  recording,

  /// Summing into an existing loop.
  overdubbing,

  /// A loop is playing, or in Mute mode armed to play. On Rec/Play, also a
  /// loop that is stopped or muted.
  playing,

  /// The selected track (Record cursor, Multiply/Divide target, Mixer
  /// channel).
  selected,

  /// FX mode: the chain or binding behind the switch is on.
  engaged,

  /// Fade mode: fading or faded out.
  fading,

  /// Reverse mode: playing reversed.
  reversed,

  /// Peel mode: a press would remove a layer.
  peelable,

  /// Tuner mode: the input being tuned.
  tuned,

  /// Tuner mode: the tuned input is muted.
  muted,

  /// MODE: the mode it is in. MODE is always lit.
  current,

  /// Bank: bank B, or a later Tuner page.
  laterBank,

  /// Custom mode: the pedal has a function, and one that can be off is on.
  lit,

  /// Custom mode: the pedal does what it does in Tracks. Dimmer than [lit],
  /// so what the performer put on a pedal stands out.
  usual,

  /// The pedal is held. Every press lights its pedal at once, MODE included.
  pressed,
}

/// The pedal's original LED colours: pure channels, not the screen palette's
/// tints, which read washed out on an LED. The console board applies gamma.
const PedalColor ledRed = PedalColor(255, 0, 0);

/// Overdubbing: the redesign's amber (`#FFB020`, SEG-229), so a layer
/// being added reads apart from a take being recorded.
const PedalColor ledAmber = PedalColor(255, 176, 32);

/// Playing; MODE in Mute mode.
const PedalColor ledGreen = PedalColor(0, 255, 0);

/// MODE in Mixer mode: the mode's colour (`FootRules`).
const PedalColor ledMixerMode = PedalColor(45, 212, 191);

/// MODE in FX mode.
const PedalColor ledFxMode = PedalColor(167, 139, 250);

/// MODE in Custom mode.
const PedalColor ledCustomMode = PedalColor(244, 114, 182);

/// MODE in the tools: Fade, Reverse, Speed, Transpose, Peel, Multiply,
/// Divide, Sessions and Tuner share one colour.
const PedalColor ledToolMode = PedalColor(147, 197, 253);

/// The press flash.
const PedalColor ledWhite = PedalColor.defaultColor;

/// One of the pedals' lights Setup › Pedal lights colours: one colour per
/// meaning, on every pedal that shows it.
enum PedalLight {
  /// A first take is going in.
  recording,

  /// A layer is going on top.
  overdub,

  /// The loop is heard.
  playing,

  /// The armed track in Tracks mode, whatever it is doing.
  selected,

  /// The pedal is held, in every mode.
  pressed;

  /// The light a pedal takes for [state] in [mode], or null when it lights
  /// in a colour of its own.
  ///
  /// A loop's recording, overdub and playing read the same wherever a pedal
  /// shows them, and so does a press. Selected is Tracks mode's: elsewhere
  /// the selected pedal lights in its own colour.
  static PedalLight? of(InteractionMode mode, PedalLedState state) =>
      switch (state) {
        PedalLedState.recording => recording,
        PedalLedState.overdubbing => overdub,
        PedalLedState.playing => playing,
        PedalLedState.pressed => pressed,
        PedalLedState.selected when mode == InteractionMode.record => selected,
        _ => null,
      };
}

/// The colour MODE lights in while [mode] is on: red in Tracks, and in a foot
/// mode the colour the top band names it in (`FootRules`, Mode colours).
PedalColor pedalModeColour(InteractionMode mode) => switch (mode) {
  InteractionMode.record => ledRed,
  InteractionMode.mute => ledGreen,
  InteractionMode.mixer => ledMixerMode,
  InteractionMode.fx => ledFxMode,
  InteractionMode.custom => ledCustomMode,
  InteractionMode.fade ||
  InteractionMode.reverse ||
  InteractionMode.speed ||
  InteractionMode.transpose ||
  InteractionMode.tempo ||
  InteractionMode.bounce ||
  InteractionMode.backing ||
  InteractionMode.peel ||
  InteractionMode.multiply ||
  InteractionMode.divide ||
  InteractionMode.sessions ||
  InteractionMode.tuner => ledToolMode,
};

/// The colour of each [PedalLight] (`SETUP / Pedal lights`).
///
/// Pure data, stored with the pedal setup. It holds only what differs from
/// the defaults, so Back to default is the removal of a choice.
class PedalLedMap extends Equatable {
  /// The defaults, with nothing chosen.
  const new() : _chosen = const {};

  const new _(this._chosen);

  /// Rebuilds the lights from their [toJson] form, rejecting a malformed
  /// colour. Other keys are ignored: the colours an earlier version stored
  /// per pedal group and per Custom assignment are not carried over.
  factory fromJson(Map<String, dynamic> json) {
    var lights = const PedalLedMap();
    for (final light in PedalLight.values) {
      if (!json.containsKey(light.name)) continue;
      final value = json[light.name];
      if (value is! int || value < 0 || value > 0xFFFFFF) {
        throw const FormatException('Invalid pedal light colour');
      }
      lights = lights.withColour(light, PedalColor.fromRgb(value));
    }
    return lights;
  }

  /// The twelve colours a light can take, in the board's order.
  static const List<PedalColor> palette = [
    ledWhite,
    ledRed,
    PedalColor(255, 106, 0),
    ledAmber,
    PedalColor(255, 230, 0),
    PedalColor(140, 255, 0),
    ledGreen,
    PedalColor(0, 255, 178),
    PedalColor(0, 213, 255),
    PedalColor(0, 102, 255),
    PedalColor(138, 60, 255),
    PedalColor(255, 60, 200),
  ];

  final Map<PedalLight, PedalColor> _chosen;

  /// Whether every light has its default colour.
  bool get isEmpty => _chosen.isEmpty;

  /// [light]'s colour until another is chosen.
  static PedalColor defaultOf(PedalLight light) => switch (light) {
    PedalLight.recording || PedalLight.selected => ledRed,
    PedalLight.overdub => ledAmber,
    PedalLight.playing => ledGreen,
    PedalLight.pressed => ledWhite,
  };

  /// The colour [light] shows.
  PedalColor of(PedalLight light) => _chosen[light] ?? defaultOf(light);

  /// These lights with [light] in [colour].
  PedalLedMap withColour(PedalLight light, PedalColor colour) => PedalLedMap._(
    Map.unmodifiable({
      for (final MapEntry(:key, :value) in _chosen.entries)
        if (key != light) key: value,
      if (colour != defaultOf(light)) light: colour,
    }),
  );

  /// These lights with [light] back in its default colour.
  PedalLedMap withDefault(PedalLight light) =>
      withColour(light, defaultOf(light));

  /// The canonical encoding, byte-stable for equal lights.
  Map<String, dynamic> toJson() => {
    for (final light in PedalLight.values)
      if (_chosen[light] case final colour?) light.name: colour.rgb,
  };

  @override
  List<Object?> get props => [for (final light in PedalLight.values) of(light)];
}
