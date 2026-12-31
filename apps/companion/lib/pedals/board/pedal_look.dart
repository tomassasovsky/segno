import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter/painting.dart';
import 'package:pedal_art/pedal_art.dart';

/// The words for the knob that a player reaches for first, the first one that
/// a pedal has. The console names its controls in the language of the app, so
/// each is here in both.
const List<Set<String>> _mainWords = [
  {'mix', 'mezcla'},
  {'depth', 'profundidad'},
  {'amount', 'cantidad'},
  {'drive'},
  {'level', 'nivel'},
];

/// How the app draws a pedal.
extension PedalLook on PedalInfo {
  /// The colour of its light, or null when it has no drawing.
  Color? get light => plugin ? null : kFxStompSpecs[look]?.led;

  /// The enclosure it has. One without a drawing is as large as a stomp box.
  FxStompFaceKind get faceKind =>
      kFxStompSpecs[look]?.face ?? FxStompFaceKind.box;

  /// What it shows with [settings], or null when it has no drawing: a hosted
  /// plugin, or a pedal that is newer than this app.
  FxStompFace? face(PedalSettings? settings) {
    final spec = plugin ? null : kFxStompSpecs[look];
    if (spec == null) return null;
    final isDial = spec.face == FxStompFaceKind.dial;
    return FxStompFace(
      spec: spec,
      led: settings?.on ?? false ? FxStompLed.on : FxStompLed.off,
      knobs: [
        for (final control
            in controls
                .where((control) => control.face)
                .take(spec.face.maxKnobs))
          if (settings?.values[control.index] case final value)
            FxStompKnob(
              label: control.label.toUpperCase(),
              setting: value?.setting ?? control.rest,
              value: isDial ? value?.text : null,
            ),
      ],
    );
  }

  /// The control under it on the board, or null when it has none.
  PedalControl? get mainControl {
    for (final words in _mainWords) {
      for (final control in controls) {
        if (words.contains(control.label.toLowerCase())) return control;
      }
    }
    return controls.firstOrNull;
  }
}

/// What a control says, and where it stops.
extension ControlText on PedalControl {
  /// How many positions it stops at, or null when it turns freely.
  int? get steps => switch (choices) {
    final choices? when choices.length > 1 => choices.length,
    _ => null,
  };

  /// Its words at [value], which is null until the console says it.
  String textOf(KnobValue? value) =>
      value == null ? '–' : textAt(value.setting, text: value.text);

  /// Its words anywhere else, for a screen reader. Null when only the console
  /// knows them.
  String Function(double setting)? get words =>
      choices == null ? null : (setting) => textAt(setting, text: '');

  /// Its words while it stands at [setting]. One with a few positions knows
  /// what each is called. The [text] of any other is the console's newest, a
  /// moment behind the finger.
  String textAt(double setting, {required String text}) => switch (choices) {
    final choices? when choices.isNotEmpty =>
      choices[(setting * (choices.length - 1)).round()],
    _ => text,
  };
}
