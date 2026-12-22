import 'package:segno/control/binding/binding_labels.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/fx_names.dart';

/// What the FX foot mode's pedals say: the stage and the readout read the
/// same words from here.
class FootFxWords {
  /// Creates a [FootFxWords].
  const new(this.l10n, this.trackNames);

  /// The app's texts.
  final AppLocalizations l10n;

  /// Every track's stored name.
  final List<String> trackNames;

  /// What a press of [pedal] does next, or null when it does nothing in FX
  /// mode or keeps its looper job.
  String? press(FootFxPedal pedal) {
    final press = pedal.press;
    if (press == null || pedal.emptyChain) return null;
    return _action(pedal, press, momentary: press.momentary);
  }

  /// What a hold of [pedal] does next, or null when it has none. The hold's
  /// own tag says it is held.
  String? hold(FootFxPedal pedal) => switch (pedal.hold) {
    null => null,
    final hold => _action(pedal, hold, momentary: false),
  };

  String _action(
    FootFxPedal pedal,
    FootFxTarget drives, {
    required bool momentary,
  }) {
    final reading = drives.reading;
    final name = _name(drives);
    if (reading == null || name == null) return l10n.footFxTargetMissing;
    final own = pedal.isOwnChain(drives);
    if (momentary) {
      return own ? l10n.footFxHoldChainOn : l10n.footFxHoldOn(name);
    }
    // A pedal that is on only while held never turns its target off.
    final off = reading.on && !drives.momentary;
    if (own) return off ? l10n.footFxTurnChainOff : l10n.footFxTurnChainOn;
    return off ? l10n.footFxTurnOff(name) : l10n.footFxTurnOn(name);
  }

  /// How [drives] reads now, on while it is heard: its own switch, or what
  /// silences it when that is on. Null when it is gone.
  ({String words, bool on})? state(FootFxTarget drives) {
    final reading = drives.reading;
    final name = _name(drives);
    if (reading == null || name == null) return null;
    final String words;
    if (reading.on && !reading.sounds) {
      final rack = drives.slot?.rack;
      words = rack != null && rack.bypassed
          ? l10n.footFxTargetOff(rack.name)
          : l10n.footFxChainOff;
    } else if (drives.target is FxChainTarget) {
      words = reading.on ? l10n.footFxChainOn : l10n.footFxChainOff;
    } else {
      words = reading.on
          ? l10n.footFxTargetOn(name)
          : l10n.footFxTargetOff(name);
    }
    return (words: words, on: reading.sounds);
  }

  /// Where [drives] is: `Input 2`, or the track's name.
  String place(FootFxTarget drives) =>
      fxStageLabel(l10n, trackNames, drives.target!.address);

  /// The effect's or rack's name, or the chain's place: `Input 2 chain`.
  /// Null when the effect or rack is gone.
  String? _name(FootFxTarget drives) => switch (drives.target) {
    null => null,
    FxChainTarget() => l10n.footFxPlaceChain(place(drives)),
    FxSlotTarget() => switch (drives.slot) {
      null => null,
      final slot => fxBlockName(l10n, slot),
    },
    FxRackTarget(:final rackId) =>
      drives.entries
          ?.where((entry) => entry.rack?.id == rackId)
          .firstOrNull
          ?.rack
          ?.name,
  };
}
