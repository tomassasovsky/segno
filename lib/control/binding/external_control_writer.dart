import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/binding/control_rig_reader.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/fx_binding_resolver.dart';
import 'package:segno/control/binding/fx_binding_target.dart';

/// Submits each affected FX owner once, including all power and value edits.
/// Owners are independently admitted; callers await native recipe settlement.
extension ExternalControlWriter on LooperRepository {
  Set<FxAddress> writeExternalFx({
    required Map<FxBindingTarget, bool> activations,
    required Map<FxParamTarget, double> parameters,
  }) {
    final rig = LooperRigReads(this);
    // A track's effects switch together, each by its own word if it has one.
    final powers = {
      for (final MapEntry(:key, :value) in activations.entries)
        if (key is FxChainTarget && rig.bindingResolves(key))
          for (final at in chainsSwitchedWith(key.address, enabled: value))
            FxChainTarget(at): value,
      ...activations,
    };
    final owners = <FxAddress>{
      for (final target in powers.keys)
        if (rig.bindingResolves(target)) target.address,
      for (final target in parameters.keys)
        if (rig.valueResolves(target)) target.address,
    };
    final press = <FxAddress, ({List<TrackEffect> entries, bool on})>{};
    for (final address in owners) {
      final original = chainEntriesAt(address);
      final currentPower = chainEnabledAt(address);
      if (original == null || currentPower == null) continue;
      // Racks first, as whole switches over their modules' own (#1711); an
      // activation of one module then still has the last word on it.
      var racked = original;
      for (final MapEntry(key: target, value: on) in powers.entries) {
        if (target case FxRackTarget(address: final at, :final rackId)
            when at == address) {
          racked = fxWithRackEnabled(racked, rackId, enabled: on) ?? racked;
        }
      }
      press[address] = (
        entries: [
          for (final effect in racked)
            _edited(effect, address, powers, parameters),
        ],
        on: powers[FxChainTarget(address)] ?? currentPower,
      );
    }
    // Every chain of the press is weighed as landed (#1723): the side an
    // A/B press switches on is admitted beside the side it switches off.
    final accepted = <FxAddress>{};
    fxPress(press, () {
      for (final MapEntry(key: address, value: (:entries, on: power))
          in press.entries) {
        // A chain switched off because it did not fit comes back on only
        // through its own switch, which weighs it (#1515); refused, the
        // write is not accepted.
        if (powers[FxChainTarget(address)] ?? false) {
          if (fxChainHeld(address) &&
              !setChainEnabledAt(address, enabled: true).isOk) {
            continue;
          }
        }
        final result = switch (address.stage) {
          FxStage.input => setMonitorEffects(
            input: address.index,
            effects: entries,
            chainEnabled: power,
          ),
          FxStage.loop => setLaneEffects(
            channel: address.index,
            lane: address.lane!,
            effects: entries,
            chainEnabled: power,
          ),
          FxStage.track => setTrackEffects(
            channel: address.index,
            effects: entries,
            chainEnabled: power,
          ),
          FxStage.allTracks => setAllTracksEffects(
            effects: entries,
            chainEnabled: power,
          ),
          FxStage.output => setOutputEffects(
            bus: address.index,
            effects: entries,
            chainEnabled: power,
          ),
        };
        if (result.isOk) accepted.add(address);
      }
    });
    return accepted;
  }
}

TrackEffect _edited(
  TrackEffect effect,
  FxAddress address,
  Map<FxBindingTarget, bool> activations,
  Map<FxParamTarget, double> parameters,
) {
  final id = effect.slotId;
  final enabled = id == null
      ? effect.enabled
      : activations[FxSlotTarget(address: address, slotId: id)] ??
            effect.enabled;
  return switch (effect) {
    BuiltInEffect() => fxEntryWithSettings(effect, {
      if (id != null)
        for (var p = 0; p < effect.type.params.length; p++)
          p: ?parameters[FxParamTarget(address: address, slotId: id, param: p)],
    }).copyWith(enabled: enabled),
    PluginEffect() => effect.copyWith(enabled: enabled),
  };
}
