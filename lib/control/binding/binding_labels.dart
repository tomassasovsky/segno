import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/binding/control_availability.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/instruments/view/instrument_labels.dart'
    show parameterName;
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/fx_names.dart';

/// How a binding's target and its control are NAMED, in one place.
///
/// Pure functions of the target and the localizations, so the same words reach
/// the picker entry, the row, and the Semantics announcement — three spellings
/// of one target would read as three different mappings. Shared by the pedal
/// assignment screen and MIDI controls page, which is
/// why they live next to the binding model rather than inside either feature.

/// Names the chain at [address] — its stage and position.
///
/// [trackNames] is the rig's own naming, threaded in so a target list reads
/// `drums lane 1` rather than `Track 1 lane 1` (#526). It also fixes an
/// off-by-one these labels carried from the start: they printed the RAW
/// channel, so a binding on the second track read "Track 1" while every other
/// surface called it TRACK 2.
String fxStageLabel(
  AppLocalizations l10n,
  List<String> trackNames,
  FxAddress address,
) => switch (address.stage) {
  // 1-based, like every other name the rig gives a jack. This arm printed
  // the RAW index, so the first input read "Input 0" while the Tracks face
  // called the same jack In 1 — the same off-by-one the track arms had.
  FxStage.input => l10n.pedalAssignStageInput(address.index + 1),
  FxStage.loop => l10n.pedalAssignStageLoop(
    l10n.trackName(trackNames, address.index),
    (address.lane ?? 0) + 1,
  ),
  FxStage.track => l10n.pedalAssignStageTrack(
    l10n.trackName(trackNames, address.index),
  ),
  FxStage.allTracks => l10n.pedalAssignStageAllTracks,
  // By destination ORDINAL, not by jack pair or by the rig's alias: this
  // label has neither the device's channel count (which decides whether the
  // last destination is a pair or a single jack) nor the rename map, and a
  // binding row that guessed either would name a socket the interface may not
  // have.
  FxStage.output => l10n.pedalAssignStageOutput(address.index + 1),
};

/// Names a discrete (`enabled`-flipping) [target] — one whole chain, one rack
/// in it, or one effect inside it.
///
/// Pure, so it cannot read a rack's or an effect's name from the rig; a
/// surface that can calls [fxRackName] or [fxSlotName] first.
String bindingTargetLabel(
  AppLocalizations l10n,
  List<String> trackNames,
  FxBindingTarget target,
) {
  final stage = fxStageLabel(l10n, trackNames, target.address);
  return switch (target) {
    FxChainTarget() => l10n.pedalAssignChainTarget(stage),
    // The slot id is the only stable name an effect has here — the effect TYPE
    // can repeat within one chain, so it could not identify which slot the
    // binding points at.
    FxSlotTarget(:final slotId) => '$stage · $slotId',
    FxRackTarget() => '$stage · ${l10n.externalActivationRack}',
  };
}

/// What a bound switch says it points at: [bindingTargetLabel], with a rack
/// named by its own name when [rig] still has it.
String boundTargetLabel(
  AppLocalizations l10n,
  List<String> trackNames,
  ControlRig rig,
  FxBindingTarget target,
) => switch (target) {
  final FxRackTarget rack => switch (fxRackName(rig, rack)) {
    final name? => '${fxStageLabel(l10n, trackNames, rack.address)} · $name',
    null => bindingTargetLabel(l10n, trackNames, rack),
  },
  _ => bindingTargetLabel(l10n, trackNames, target),
};

/// Names a continuous (value-writing) [target].
///
/// [rig] is consulted for an FX parameter's own label, which only the live
/// chain knows; a target whose slot is gone falls back to the bare parameter
/// index rather than vanishing, since a stale row still has to say what it
/// used to drive.
String valueTargetLabel(
  AppLocalizations l10n,
  List<String> trackNames,
  ControlRig rig,
  ControlValueTarget target,
) => switch (target) {
  TrackVolumeTarget(:final channel) => l10n.midiLearnTargetVolume(
    l10n.trackName(trackNames, channel),
  ),
  LaneVolumeTarget(:final channel, :final lane) => _laneVolumeLabel(
    l10n,
    trackNames,
    channel,
    lane,
  ),
  MonitorVolumeTarget(:final input) =>
    '${l10n.pedalAssignStageInput(input + 1)} · '
        '${l10n.expressionControlVolume}',
  InstrumentLevelTarget(:final instrument) =>
    '${rig.instrumentNames[instrument] ?? l10n.bindingRemovedInstrument} · '
        '${l10n.expressionControlVolume}',
  InstrumentPanTarget(:final instrument) =>
    '${rig.instrumentNames[instrument] ?? l10n.bindingRemovedInstrument} · '
        '${l10n.routingPan}',
  TrackPanTarget(:final channel) =>
    '${l10n.trackName(trackNames, channel)} · ${l10n.routingPan}',
  InputPanTarget(:final input) =>
    '${l10n.pedalAssignStageInput(input + 1)} · ${l10n.routingPan}',
  PairBalanceTarget(:final input) =>
    '${l10n.pedalAssignStageInput(input + 1)} / ${l10n.pedalAssignStageInput(input + 2)} · ${l10n.routingBalance}',
  OutputLevelTarget(:final bus) =>
    '${l10n.pedalAssignStageOutput(bus + 1)} · ${l10n.routingOutputLevel}',
  OutputBalanceTarget(:final bus) =>
    '${l10n.pedalAssignStageOutput(bus + 1)} · ${l10n.routingBalance}',
  ClickVolumeTarget() => l10n.clickVolumeLabel,
  ClickModeValueTarget() =>
    '${l10n.expressionDestinationLoopDefaults} · ${l10n.loopTempoHearClick}',
  CountInValueTarget() =>
    '${l10n.expressionDestinationLoopDefaults} · ${l10n.loopTempoCountIn}',
  DefaultDecayTarget() =>
    '${l10n.expressionDestinationLoopDefaults} · ${l10n.loopDecayLabel}',
  TrackDecayTarget(:final channel) =>
    '${l10n.trackName(trackNames, channel)} · ${l10n.loopDecayLabel}',
  DefaultOneShotTarget() =>
    '${l10n.expressionDestinationLoopDefaults} · ${l10n.loopPlaybackLabel}',
  TrackOneShotTarget(:final channel) =>
    '${l10n.trackName(trackNames, channel)} · ${l10n.loopPlaybackLabel}',
  DefaultRecordLengthTarget() =>
    '${l10n.expressionDestinationLoopDefaults} · ${l10n.loopLengthLabel}',
  TrackRecordLengthTarget(:final channel) =>
    '${l10n.trackName(trackNames, channel)} · ${l10n.loopLengthLabel}',
  DefaultRecordTimingTarget() =>
    '${l10n.expressionDestinationLoopDefaults} · ${l10n.loopTimingLabel}',
  TrackRecordTimingTarget(:final channel) =>
    '${l10n.trackName(trackNames, channel)} · ${l10n.loopTimingLabel}',
  DefaultFadeTarget() =>
    '${l10n.expressionDestinationLoopDefaults} · ${l10n.fadeDurationLabel}',
  TrackFadeTarget(:final channel) =>
    '${l10n.trackName(trackNames, channel)} · ${l10n.fadeDurationLabel}',
  MasterGainTarget() => l10n.midiLearnTargetMaster,
  BackingLevelTarget() => l10n.mixerBackingVolume,
  BackingPanTarget() => l10n.mixerBackingPan,
  ClickPanTarget() => l10n.mixerClickPan,
  InstrumentParamTarget(:final instrument) =>
    '${rig.instrumentNames[instrument] ?? l10n.bindingRemovedInstrument} · '
        '${instrumentParamName(l10n, rig, target)}',
  FxParamTarget(:final address, :final slotId, :final param) =>
    l10n.midiLearnTargetParam(
      fxStageLabel(l10n, trackNames, address),
      slotId,
      fxParamName(l10n, rig, target) ?? '#$param',
    ),
};

/// The name of an instrument's parameter, as its slider has it. One the
/// instrument's sound does not have is named by its key alone.
String instrumentParamName(
  AppLocalizations l10n,
  ControlRig rig,
  InstrumentParamTarget target,
) => switch (rig.instrumentParams[target]) {
  final family? => parameterName(l10n, family, target.param),
  null => l10n.instrumentsParam(target.param),
};

String _laneVolumeLabel(
  AppLocalizations l10n,
  List<String> trackNames,
  int channel,
  int lane,
) {
  final stage = fxStageLabel(
    l10n,
    trackNames,
    FxAddress(stage: FxStage.loop, index: channel, lane: lane),
  );
  return '$stage · ${l10n.expressionControlVolume}';
}

/// The display name of the effect sitting in [target]'s slot, or `null` when
/// the slot is gone, named as every surface names it ([fxBlockName]).
///
/// The effect's own name, not its slot id: a list of `slot-7f2a` rows names
/// nothing a performer recognises. The id stays the binding's identity — it is
/// what survives a reorder — and this is only what the row says.
String? fxSlotName(AppLocalizations l10n, ControlRig rig, FxSlotTarget target) {
  final entries = rig.chainEntriesAt(target.address);
  if (entries == null) return null;
  for (final fx in entries) {
    if (fx.slotId == target.slotId) return fxBlockName(l10n, fx);
  }
  return null;
}

/// The name of the rack [target] names, or `null` when the rack is gone.
///
/// The rack's own name, which the player may have changed, never its id: the
/// id is the binding's identity, and this is what the row says.
String? fxRackName(ControlRig rig, FxRackTarget target) {
  for (final fx
      in rig.chainEntriesAt(target.address) ?? const <TrackEffect>[]) {
    if (fx.rack case final rack? when rack.id == target.rackId) {
      return rack.name;
    }
  }
  return null;
}

/// The live, localized name of the parameter [target] names, or `null` when
/// the chain, the slot, or the parameter index is gone.
///
/// The parameter's own name, without the chain or the effect around it — what
/// a picker already inside one effect's section has room for.
///
/// Goes through the SAME [FxChainLookup] the resolvers use, so a label can
/// never describe a chain the mapping does not actually resolve against — a
/// lane-less Loop address names nothing here exactly as it writes nothing
/// there (A9).
String? fxParamName(
  AppLocalizations l10n,
  ControlRig rig,
  FxParamTarget target,
) {
  final entries = rig.chainEntriesAt(target.address);
  if (entries == null) return null;
  for (final fx in entries) {
    if (fx.slotId != target.slotId) continue;
    if (fx is! BuiltInEffect) return null;
    final params = fx.type.params;
    if (target.param < 0 || target.param >= params.length) return null;
    final controls = fxEntryControls(fx);
    final at = controls.params.indexOf(target.param);
    return l10n.fxParamKeyName(
      at < 0 ? params[target.param].key : controls.keys[at],
    );
  }
  return null;
}

String? controlEditBlockLabel(AppLocalizations l10n, ControlEditBlock? block) =>
    switch (block) {
      ControlEditBlock.clickCapture => l10n.clickModeCaptureLocked,
      ControlEditBlock.recordStartCapture => l10n.recordStartCaptureLocked,
      ControlEditBlock.lengthCapture => l10n.recordLengthCaptureLocked,
      ControlEditBlock.sharedLength => l10n.recordLengthSharedInMulti,
      ControlEditBlock.timingCapture => l10n.recordTimingCaptureLocked,
      null => null,
    };
