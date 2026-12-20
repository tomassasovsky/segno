import 'package:controller_repository/controller_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/cubit/control_cubit.dart';

/// Whether [target] names one of the effects [slotIds] in the chain at
/// [address], one of their parameters, or one of the racks [rackIds] there
/// (#1711).
///
/// A whole-chain target names the chain, not an effect, so it never matches.
bool fxTargetNamesEffect(
  Object? target,
  FxAddress address,
  Set<String> slotIds, {
  Set<String> rackIds = const {},
}) =>
    slotIds.contains(fxSlotNamed(target, address)) ||
    rackIds.contains(fxRackNamed(target, address));

/// The slot id of the effect [target] names in the chain at [address], by
/// itself or by one of its parameters, or `null`.
String? fxSlotNamed(Object? target, FxAddress address) => switch (target) {
  FxSlotTarget(address: final a, :final slotId) when a == address => slotId,
  FxParamTarget(address: final a, :final slotId) when a == address => slotId,
  _ => null,
};

/// The id of the rack [target] names in the chain at [address], or `null`.
String? fxRackNamed(Object? target, FxAddress address) => switch (target) {
  FxRackTarget(address: final a, :final rackId) when a == address => rackId,
  _ => null,
};

/// The target a MIDI control [key] stands for, or `null`.
Object? midiKeyTarget(String key) =>
    ControlValueTarget.tryParse(key) ?? FxBindingTarget.tryParse(key);

/// Whether the MIDI control [key] names one of the effects [slotIds] or the
/// racks [rackIds] in the chain at [address] (see [fxTargetNamesEffect]).
bool fxMidiKeyNamesEffect(
  String key,
  FxAddress address,
  Set<String> slotIds, {
  Set<String> rackIds = const {},
}) =>
    fxTargetNamesEffect(midiKeyTarget(key), address, slotIds, rackIds: rackIds);

/// How many MIDI and pedal assignments removing the assignments to the
/// effects [slotIds] and the racks [rackIds] in the chain at [address] takes
/// out of [control]: the ones `ControlCubit.removeFxAssignments` removes.
///
/// Counts every stored assignment that names one of those effects or one of
/// their parameters: each MIDI control, each FX mode control of a built-in
/// pedal in either bank, and each external pedal activation, parameter and
/// expression mapping, under every type a jack stores.
int fxAssignmentsTo(
  ControlState control,
  FxAddress address,
  Set<String> slotIds, {
  Set<String> rackIds = const {},
}) {
  bool names(Object? target) =>
      fxTargetNamesEffect(target, address, slotIds, rackIds: rackIds);
  var count = 0;
  void add(Object? target) {
    if (names(target)) count++;
  }

  for (final mapping in control.midiMappings.mappings) {
    for (final midi in mapping.controls) {
      add(midiKeyTarget(midi.key));
    }
  }
  for (final controls in control.pedalSetup.fxControls.values) {
    controls.activations.map((row) => row.target).forEach(add);
    controls.parameters.map((row) => row.target).forEach(add);
  }
  for (final jack in control.pedalSetup.external.jacks.values) {
    for (final setup in [jack.single, jack.dualFirst, jack.dualSecond]) {
      for (final row in setup.controls.activations) {
        add(row.target);
      }
      for (final row in setup.controls.parameters) {
        add(row.target);
      }
    }
    for (final mapping in jack.expression.mappings) {
      add(mapping.target);
    }
  }
  return count;
}

/// What every control in [control] can turn on (#1723): the reach the
/// effects budget reserves room for (`LooperRepository.setFxReach`).
///
/// - Each built-in pedal's FX mode controls, in both banks, as for a
///   momentary external switch (SEG-197).
/// - Every Track-stage chain: the default FX mode controls and the Track
///   effects on command switch them on, so the defaults add nothing.
/// - Each enabled MIDI mapping's effect switches. A button (toggle or
///   momentary) alternates the switches it turns on at its top with those it
///   turns on at its bottom; a knob or a Program Change may leave any of
///   them on.
/// - Each external switch's activations under the type its jack is set to:
///   those active while On alternate with those active while Off, and, on a
///   momentary switch, those active while Held with those active while
///   Released. MIDI mappings count while MIDI control is off, since switching
///   it back on is never weighed.
/// - The effect settings each of those MIDI mappings, external switch
///   parameter rows and, on a jack set to an expression pedal, expression
///   mappings move: an EQ is charged for every band a moved setting can
///   switch on (`fxEqSectionsRunning`).
List<FxControlReach> fxReachOf(ControlState control) {
  const channels = ControlState.tracksPerBank * ControlState.bankCount;
  return [
    for (final controls in control.pedalSetup.fxControls.values)
      ..._switchReach(controls, momentary: true),
    FxControlReach(
      whenOn: {
        for (var channel = 0; channel < channels; channel++)
          FxSwitchKey.chain(FxAddress(stage: FxStage.track, index: channel)),
      },
    ),
    for (final mapping in control.midiMappings.mappings)
      if (mapping.enabled) _midiReach(mapping),
    for (final jack in control.pedalSetup.external.jacks.values)
      for (var index = 0; index < 2; index++)
        if (jack.switchAt(index) case final setup?)
          ..._switchReach(
            setup.controls,
            // A latching switch reports no contact, so its Held and Released
            // rows never switch anything.
            momentary: setup.hardware == ExternalSwitchHardware.momentary,
          ),
    for (final jack in control.pedalSetup.external.jacks.values)
      if (jack.type == ExternalJackType.expression)
        if (_moves([
              for (final mapping in jack.expression.mappings) mapping.target,
            ])
            case final moves when moves.isNotEmpty)
          FxControlReach(moves: moves),
  ];
}

/// What a switch's [controls] can switch on and move: those active while On
/// alternate with those active while Off and, on a [momentary] switch, those
/// active while Held with those active while Released.
List<FxControlReach> _switchReach(
  ExternalControls controls, {
  required bool momentary,
}) => [
  _externalReach(controls, ExternalCondition.on, ExternalCondition.off),
  if (momentary)
    _externalReach(
      controls,
      ExternalCondition.held,
      ExternalCondition.released,
    ),
  if (_moves([for (final row in controls.parameters) row.target])
      case final moves when moves.isNotEmpty)
    FxControlReach(moves: moves),
];

/// The effect settings among [targets].
Set<FxParamKey> _moves(Iterable<Object?> targets) => {
  for (final target in targets)
    if (target case FxParamTarget(:final address, :final slotId, :final param))
      FxParamKey(address, slotId, param),
};

/// The effect switches a MIDI [mapping] can turn on (an effect switch is on
/// at a value of a half or more), and the effect settings it moves.
FxControlReach _midiReach(MidiMapping mapping) {
  final high = <FxSwitchKey>{};
  final low = <FxSwitchKey>{};
  for (final midi in mapping.controls) {
    if (midi is! MidiParameterControl) continue;
    final key = FxBindingTarget.tryParse(midi.key)?.switchKey;
    if (key == null) continue;
    if (midi.high >= 0.5) high.add(key);
    if (midi.low >= 0.5) low.add(key);
  }
  final moves = _moves([
    for (final midi in mapping.controls) midiKeyTarget(midi.key),
  ]);
  return switch (mapping.behavior) {
    MidiBehavior.toggle || MidiBehavior.momentary => FxControlReach(
      whenOn: high,
      whenOff: low,
      moves: moves,
    ),
    MidiBehavior.continuous || MidiBehavior.trigger => FxControlReach(
      whenOn: {...high, ...low},
      moves: moves,
    ),
  };
}

/// One of an external switch's two facts ([on] and its opposite [off]):
/// the switches active on each side.
FxControlReach _externalReach(
  ExternalControls controls,
  ExternalCondition on,
  ExternalCondition off,
) => FxControlReach(
  whenOn: {
    for (final row in controls.activations)
      if (row.condition == on) row.target.switchKey,
  },
  whenOff: {
    for (final row in controls.activations)
      if (row.condition == off) row.target.switchKey,
  },
);
