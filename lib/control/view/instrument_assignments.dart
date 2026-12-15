import 'package:controller_repository/controller_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_action_labels.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/expression_catalogue.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/midi_labels.dart';
import 'package:segno/control/binding/pedal_setup.dart';
import 'package:segno/control/binding/pedal_switch_names.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/l10n/l10n.dart';

/// One control assigned to an instrument: where it is, and what it does.
typedef InstrumentAssignment = ({String control, String does});

/// Every control assigned to [instrument] (#1197), as its Pedals & controls
/// sheet lists them: the Custom switches, the pedals in use on the CTRL
/// jacks, then the MIDI mappings. A jack's other pedal types keep their
/// assignments but run none, so they are not listed.
List<InstrumentAssignment> instrumentAssignments(
  AppLocalizations l10n,
  ControlState control,
  String instrument,
) {
  String? action(ControlAction? action) =>
      action is InstrumentAction && action.instrument == instrument
      ? instrumentActionLabel(l10n, action)
      : null;
  String? value(ControlValueTarget? target) => switch (target) {
    InstrumentLevelTarget(instrument: final id) ||
    InstrumentPanTarget(instrument: final id) ||
    InstrumentParamTarget(instrument: final id) when id == instrument =>
      expressionTargetName(l10n, const [], control.rig, target!).control,
    _ => null,
  };
  final rows = <InstrumentAssignment>[];
  void add(String place, String? does) {
    if (does != null) rows.add((control: place, does: does));
  }

  final setup = control.pedalSetup;
  for (final MapEntry(:key, value: pair) in setup.custom.entries) {
    final name = pedalSwitchLabel(l10n, key.button, key.bank ?? 0);
    add(l10n.actionScoped(name, l10n.pedalSetupPress), action(pair.press));
    add(l10n.actionScoped(name, l10n.pedalSetupHold), action(pair.hold));
  }
  for (final jack in PedalCtrlJack.values) {
    final plugged = setup.external.forJack(jack);
    final jackName = externalJackName(l10n, jack);
    if (plugged.type == ExternalJackType.expression) {
      for (final mapping in plugged.expression.mappings) {
        add(
          l10n.actionScoped(jackName, l10n.externalTypeExpression),
          value(mapping.target),
        );
      }
      continue;
    }
    for (var index = 0; index < 2; index++) {
      final button = plugged.switchAt(index);
      if (button == null) continue;
      final name = l10n.actionScoped(jackName, l10n.externalButton(index + 1));
      if (button.hardware == ExternalSwitchHardware.latching) {
        add(
          l10n.actionScoped(name, l10n.externalOnChange),
          action(button.change),
        );
      } else {
        final ControlGesturePair(:press, :hold) = button.gestures;
        add(l10n.actionScoped(name, l10n.pedalSetupPress), action(press));
        add(l10n.actionScoped(name, l10n.pedalSetupHold), action(hold));
      }
      for (final parameter in button.controls.parameters) {
        add(name, value(parameter.target));
      }
    }
  }
  for (final mapping in control.midiMappings.mappings) {
    final name = midiSourceName(l10n, mapping.source);
    for (final driven in mapping.controls) {
      add(name, switch (driven) {
        MidiActionControl(:final key) => action(ControlAction.tryParse(key)),
        MidiParameterControl(:final key) => value(
          ControlValueTarget.tryParse(key),
        ),
      });
    }
  }
  return rows;
}
