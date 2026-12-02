import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/binding_scope.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/fx_assignments.dart';
import 'package:segno/control/binding/midi_labels.dart';
import 'package:segno/control/binding/pedal_switch_names.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/l10n/l10n.dart';

/// What the controls acting on each card of the chain at [address] are
/// called, by the card's `fxGroupId` (a single effect's slot id, or a rack's
/// id), named as the assignment screens name them (#1757, #1760): the console
/// switches first (`Track 3`, or `Track 3 · Hold` when only its hold acts),
/// then the CTRL jacks (`CTRL 1`, `CTRL 2 · Button 2`), then the MIDI controls
/// (`CC 20 · Ch 1`). Each control once per card, however many of its
/// switches, parameters and gestures act there; a dual pedal's two buttons
/// are two controls. A rack's card gathers what is bound to the rack itself
/// and to the effects in it, which [chain] (the chain's entries) places in
/// their racks; an effect absent from it counts as a card of its own. A card
/// that nothing acts on is absent.
///
/// Only what acts: the console bindings in force (a loaded session's remap
/// replaces the globals), each resolved against the selected track when its
/// scope follows it; each jack's switches or expression under the type
/// plugged in; and the MIDI mappings that are switched on, while MIDI control
/// is. [fxAssignmentsTo] counts more, every stored assignment, because it
/// counts what removing the effects takes away.
Map<String, List<String>> fxAssignmentNames(
  AppLocalizations l10n,
  ControlState control,
  FxAddress address, {
  List<TrackEffect> chain = const [],
}) {
  final rackOf = {
    for (final effect in chain)
      if ((effect.slotId, effect.rack) case (final slot?, final rack?))
        slot: rack.id,
  };
  // Per card, each control by its identity: two MIDI mappings can
  // share a name (one CC on two devices) and are still two controls, and a
  // console switch's press and hold are one.
  final named = <String, Map<Object, String>>{};
  void add(Object? target, Object control, String name) {
    final slot = fxSlotNamed(target, address);
    final id = fxRackNamed(target, address) ?? rackOf[slot] ?? slot;
    if (id != null) {
      (named[id] ??= {}).putIfAbsent(control, () => name);
    }
  }

  for (final binding in control.bindings.bindings) {
    final key = binding.key;
    final name = pedalSwitchLabel(l10n, key.button, key.bank ?? 0);
    if (binding.decodeTarget() case final press?) {
      add(
        resolveBindingTarget(press, binding.scope, control.cursor),
        key,
        name,
      );
    }
    if (binding.decodeHoldTarget() case final hold?) {
      // Named for its hold only when the press does not act on the same
      // card: the press, added first, keeps the switch's plain name.
      add(
        resolveBindingTarget(hold, binding.holdScope, control.cursor),
        key,
        l10n.fxAssignedControlPart(name, l10n.pedalSetupHold),
      );
    }
  }
  for (final jack in PedalCtrlJack.values) {
    final setup = control.pedalSetup.external.forJack(jack);
    final name = externalJackName(l10n, jack);
    if (setup.type == ExternalJackType.expression) {
      for (final mapping in setup.expression.mappings) {
        add(mapping.target, jack, name);
      }
    }
    final switches = setup.type.switchCount;
    for (var index = 0; index < switches; index++) {
      final button = setup.switchAt(index)!;
      final label = switches == 1
          ? name
          : l10n.fxAssignedControlPart(name, l10n.externalButton(index + 1));
      // A latching switch reports no contact, so its Held and Released rows
      // never act (as in [fxReachOf]).
      final latching = button.hardware == ExternalSwitchHardware.latching;
      for (final target in [
        for (final row in button.controls.activations)
          if (!latching ||
              row.condition == ExternalCondition.on ||
              row.condition == ExternalCondition.off)
            row.target,
        for (final row in button.controls.parameters)
          if (!latching || row.condition == ExternalValueCondition.onOff)
            row.target,
      ]) {
        add(target, (jack, index), label);
      }
    }
  }
  if (control.midiControlEnabled) {
    for (final mapping in control.midiMappings.mappings) {
      if (!mapping.enabled) continue;
      final name = midiSourceName(l10n, mapping.source);
      for (final midi in mapping.controls) {
        add(midiKeyTarget(midi.key), mapping.id, name);
      }
    }
  }
  return {
    for (final MapEntry(:key, :value) in named.entries)
      key: value.values.toList(),
  };
}
