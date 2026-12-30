import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_art/pedal_art.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/model/fx_labels.dart';

/// Where a knob points when the pedal does not show its settings
/// ([FxPedalPicture.live] is false), in reading order: the design's own
/// sample angles.
const List<double> _kRestingSettings = [
  .5 - 60 / 270,
  .5 + 30 / 270,
  .5 - 20 / 270,
  .5 + 70 / 270,
  .5 + 10 / 270,
  .5 - 100 / 270,
];

/// The face [pedal] is drawn with, or `null` for a look missing from
/// [kFxStompSpecs].
///
/// The knobs are the entry's own controls ([fxStompKnobs]), so a pedal never
/// shows a control that does not exist; they point at the entry's settings
/// when the pedal is live. A live pedal's LED is on while the effect is
/// engaged; a still pedal shows no state ([FxStompLed.still]).
FxStompFace? fxStompFace(AppLocalizations l10n, FxPedalPicture pedal) {
  final FxPedalPicture(:effect, :look, :controls, :live) = pedal;
  final spec = kFxStompSpecs[look];
  // A look missing from the table draws no pedal; a test keeps the table
  // complete.
  if (spec == null) return null;
  final knobs = fxStompKnobs(look, controls, room: spec.face.maxKnobs);
  final name = pedal.name;
  return FxStompFace(
    spec: spec,
    // In the look's own case: an upper-case face prints its name in capitals.
    name: name == null
        ? null
        : spec.name == spec.name.toUpperCase()
        ? name.toUpperCase()
        : name,
    live: live,
    led: !live
        ? FxStompLed.still
        : effect.enabled && pedal.chainOn
        ? FxStompLed.on
        : FxStompLed.off,
    knobs: [
      for (final (n, i) in knobs.indexed)
        FxStompKnob(
          label: l10n.fxParamKeyName(controls.keys[i]).toUpperCase(),
          setting: live && effect is BuiltInEffect
              ? fxEntryShownSetting(effect, controls.params[i])
              : _kRestingSettings[n % _kRestingSettings.length],
          value:
              live &&
                  spec.face == FxStompFaceKind.dial &&
                  effect is BuiltInEffect
              ? l10n.fxPedalDbText(
                  fxEntryParam(
                    effect,
                    controls.params[i],
                  ).valueAt(fxEntryShownSetting(effect, controls.params[i])),
                )
              : null,
        ),
    ],
  );
}
