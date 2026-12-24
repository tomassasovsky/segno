import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/binding/binding_labels.dart';
import 'package:segno/control/binding/control_availability.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/fx_binding_resolver.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/fx_art.dart';

/// Picker categories; Loop controls are separate from FX stage categories.
enum ExpressionDestinationKind {
  liveInput,
  instruments,
  recordedTrack,
  output,
  loopControls,
}

/// What an expression pedal can be pointed at, organized the way the accepted
/// screen asks for it: pick a destination, then a control on it.
///
/// The targets themselves are part 4b's [ControlValueTarget]s, unchanged and
/// read straight from the live rig — this adds only the grouping and the names,
/// which the flat MIDI-learn list did not need and this screen does.
///
/// The first three kinds retain the Effects page's stage meanings; Loop
/// controls is an additional destination with no FX-chain counterpart.

/// One control a destination offers.
class ExpressionControl extends Equatable {
  /// Creates an [ExpressionControl].
  const new({
    required this.target,
    required this.label,
    this.art,
    this.disabledReason,
  });

  /// What it writes.
  final ControlValueTarget target;

  /// Its name within its group — the parameter, not the chain around it.
  final String label;

  /// The picture of the effect it belongs to, or `null` for a control that
  /// is not an effect's.
  final FxArt? art;

  /// Temporary owner lock; the target still exists and remains identifiable.
  final String? disabledReason;

  @override
  List<Object?> get props => [target, label, art, disabledReason];
}

/// A heading and the controls under it: one effect's parameters, or the
/// destination's own.
class ExpressionControlGroup extends Equatable {
  /// Creates an [ExpressionControlGroup].
  const new({required this.label, required this.controls});

  /// The heading.
  final String label;

  /// The controls, in the order the rig reports them.
  final List<ExpressionControl> controls;

  @override
  List<Object?> get props => [label, controls];
}

/// One effect a destination offers to turn on and off.
class ExpressionActivation extends Equatable {
  /// Creates an [ExpressionActivation].
  const new({required this.target, required this.label, this.art});

  /// The chain, the rack or the effect.
  final FxBindingTarget target;

  /// Its name within the destination.
  final String label;

  /// Its picture, or `null`.
  final FxArt? art;

  @override
  List<Object?> get props => [target, label, art];
}

/// One place a pedal can reach, and everything it offers there.
class ExpressionDestination extends Equatable {
  /// Creates an [ExpressionDestination].
  const new({
    required this.id,
    required this.kind,
    required this.label,
    required this.groups,
    this.activations = const [],
  });

  /// A stable key for the screen to remember which destination is open. Not
  /// persisted: a mapping stores its target, which is identity enough.
  final String id;

  /// Which tab of the picker this sits under.
  final ExpressionDestinationKind kind;

  /// What the destination row says.
  final String label;

  /// Its controls, grouped under their headings.
  final List<ExpressionControlGroup> groups;

  /// The effects here a button can turn on and off: the whole chain first,
  /// then each rack in it followed by its effects, in signal order. Empty
  /// unless the catalogue was asked for them — an expression pedal sweeps
  /// values and has nothing to switch.
  final List<ExpressionActivation> activations;

  /// Every control here, flattened.
  Iterable<ExpressionControl> get controls =>
      groups.expand((group) => group.controls);

  @override
  List<Object?> get props => [id, kind, label, groups, activations];
}

/// Names [target] in the three pieces the screen needs: the destination it
/// lives on, the group within that destination, and the control itself.
///
/// Three rather than one string because the screen shows different pairs of
/// them in different places — a picker already inside one effect's section
/// needs only the parameter, a mapping row needs the destination over the rest.
/// [expressionRowName] composes the row's half.
///
/// Derived from the target alone wherever it can be, so a mapping whose effect
/// has been removed still says where it pointed. Only the group and the control
/// need the live rig, and both fall back to what the mapping itself holds — the
/// slot id and the parameter's index. A row that went blank would be worse than
/// one naming a number.
({String destination, String group, String control}) expressionTargetName(
  AppLocalizations l10n,
  List<String> trackNames,
  ControlRig rig,
  ControlValueTarget target,
) => switch (target) {
  TrackVolumeTarget(:final channel) => (
    destination: l10n.trackName(trackNames, channel),
    group: l10n.trackName(trackNames, channel),
    control: l10n.expressionControlVolume,
  ),
  LaneVolumeTarget(:final channel, :final lane) => (
    destination: fxStageLabel(
      l10n,
      trackNames,
      FxAddress(stage: FxStage.loop, index: channel, lane: lane),
    ),
    group: fxStageLabel(
      l10n,
      trackNames,
      FxAddress(stage: FxStage.loop, index: channel, lane: lane),
    ),
    control: l10n.expressionControlVolume,
  ),
  MonitorVolumeTarget(:final input) => (
    destination: l10n.pedalAssignStageInput(input + 1),
    group: l10n.pedalAssignStageInput(input + 1),
    control: l10n.expressionControlVolume,
  ),
  InstrumentLevelTarget(:final instrument) => (
    destination:
        rig.instrumentNames[instrument] ?? l10n.bindingRemovedInstrument,
    group: rig.instrumentNames[instrument] ?? l10n.bindingRemovedInstrument,
    control: l10n.expressionControlVolume,
  ),
  InstrumentPanTarget(:final instrument) => (
    destination:
        rig.instrumentNames[instrument] ?? l10n.bindingRemovedInstrument,
    group: rig.instrumentNames[instrument] ?? l10n.bindingRemovedInstrument,
    control: l10n.routingPan,
  ),
  TrackPanTarget(:final channel) => (
    destination: l10n.trackName(trackNames, channel),
    group: l10n.trackName(trackNames, channel),
    control: l10n.routingPan,
  ),
  InputPanTarget(:final input) => (
    destination: l10n.pedalAssignStageInput(input + 1),
    group: l10n.pedalAssignStageInput(input + 1),
    control: l10n.routingPan,
  ),
  PairBalanceTarget(:final input) => (
    destination: l10n.pedalAssignStageInput(input + 1),
    group:
        '${l10n.pedalAssignStageInput(input + 1)} / ${l10n.pedalAssignStageInput(input + 2)}',
    control: l10n.routingBalance,
  ),
  OutputLevelTarget(:final bus) => (
    destination: l10n.pedalAssignStageOutput(bus + 1),
    group: l10n.pedalAssignStageOutput(bus + 1),
    control: l10n.routingOutputLevel,
  ),
  OutputBalanceTarget(:final bus) => (
    destination: l10n.pedalAssignStageOutput(bus + 1),
    group: l10n.pedalAssignStageOutput(bus + 1),
    control: l10n.routingBalance,
  ),
  ClickVolumeTarget() => (
    destination: l10n.routingSourceClick,
    group: l10n.routingSourceClick,
    control: l10n.expressionControlVolume,
  ),
  ClickModeValueTarget() => (
    destination: l10n.expressionDestinationLoopDefaults,
    group: l10n.loopTempoHearClick,
    control: l10n.loopTempoHearClick,
  ),
  CountInValueTarget() => (
    destination: l10n.expressionDestinationLoopDefaults,
    group: l10n.loopTempoCountIn,
    control: l10n.loopTempoCountIn,
  ),
  DefaultDecayTarget() => (
    destination: l10n.expressionDestinationLoopDefaults,
    group: l10n.loopPlaybackLabel,
    control: l10n.loopDecayLabel,
  ),
  TrackDecayTarget(:final channel) => (
    destination: l10n.trackName(trackNames, channel),
    group: l10n.loopPlaybackLabel,
    control: l10n.loopDecayLabel,
  ),
  DefaultOneShotTarget() => (
    destination: l10n.expressionDestinationLoopDefaults,
    group: l10n.loopPlaybackLabel,
    control: '${l10n.loopPlaybackLoop} / ${l10n.loopPlaybackOnce}',
  ),
  TrackOneShotTarget(:final channel) => (
    destination: l10n.trackName(trackNames, channel),
    group: l10n.loopPlaybackLabel,
    control: '${l10n.loopPlaybackLoop} / ${l10n.loopPlaybackOnce}',
  ),
  DefaultRecordLengthTarget() => (
    destination: l10n.expressionDestinationLoopDefaults,
    group: l10n.loopLengthLabel,
    control: l10n.loopLengthBars,
  ),
  TrackRecordLengthTarget(:final channel) => (
    destination: l10n.trackName(trackNames, channel),
    group: l10n.loopLengthLabel,
    control: l10n.loopLengthBars,
  ),
  DefaultRecordTimingTarget() => (
    destination: l10n.expressionDestinationLoopDefaults,
    group: l10n.loopTimingLabel,
    control: l10n.loopTimingLabel,
  ),
  TrackRecordTimingTarget(:final channel) => (
    destination: l10n.trackName(trackNames, channel),
    group: l10n.loopTimingLabel,
    control: l10n.loopTimingLabel,
  ),
  DefaultFadeTarget() => (
    destination: l10n.expressionDestinationLoopDefaults,
    group: l10n.fadeDurationLabel,
    control: l10n.fadeDurationLabel,
  ),
  TrackFadeTarget(:final channel) => (
    destination: l10n.trackName(trackNames, channel),
    group: l10n.fadeDurationLabel,
    control: l10n.fadeDurationLabel,
  ),
  MasterGainTarget() => (
    destination: l10n.fxEditorMasterTitle,
    group: l10n.fxEditorMasterTitle,
    control: l10n.expressionControlGain,
  ),
  BackingLevelTarget() => (
    destination: l10n.routingSourceBacking,
    group: l10n.routingSourceBacking,
    control: l10n.expressionControlVolume,
  ),
  BackingPanTarget() => (
    destination: l10n.routingSourceBacking,
    group: l10n.routingSourceBacking,
    control: l10n.routingPan,
  ),
  ClickPanTarget() => (
    destination: l10n.routingSourceClick,
    group: l10n.routingSourceClick,
    control: l10n.routingPan,
  ),
  InstrumentParamTarget(:final instrument) => (
    destination:
        rig.instrumentNames[instrument] ?? l10n.bindingRemovedInstrument,
    group: rig.instrumentNames[instrument] ?? l10n.bindingRemovedInstrument,
    control: instrumentParamName(l10n, rig, target),
  ),
  // An effect that is gone has no name left to read, and its id would mean
  // nothing to the player.
  FxParamTarget(:final address, :final slotId, :final param) =>
    switch (fxSlotName(
      l10n,
      rig,
      FxSlotTarget(address: address, slotId: slotId),
    )) {
      final effect? => (
        destination: fxStageLabel(l10n, trackNames, address),
        group: effect,
        control: fxParamName(l10n, rig, target) ?? '#$param',
      ),
      null => (
        destination: fxStageLabel(l10n, trackNames, address),
        group: l10n.bindingMissingEffect,
        control: l10n.bindingMissingEffect,
      ),
    },
};

/// What a mapping row says under its destination: the control, with the group
/// in front of it when the group is something other than the destination
/// itself.
String expressionRowName(
  AppLocalizations l10n,
  List<String> trackNames,
  ControlRig rig,
  ControlValueTarget target,
) {
  final name = expressionTargetName(l10n, trackNames, rig, target);
  return name.group == name.destination ||
          name.group == l10n.bindingMissingEffect ||
          ((target is RecordTimingValueTarget ||
                  target is ClickModeValueTarget ||
                  target is CountInValueTarget ||
                  target is FadeValueTarget) &&
              name.group == name.control)
      ? name.control
      : '${name.group} · ${name.control}';
}

/// Every destination the live rig offers, in reading order within each kind.
///
/// A track's own fader and the effects on its whole-track chain are ONE
/// destination, because they are one thing to the performer — the rig reports
/// them from different places, which is not a reason to ask for the track
/// twice.
///
/// [withActivations] adds each destination's effects as things to turn on and
/// off, which is what an external BUTTON can do and an expression pedal cannot.
/// A destination whose chain offers only activations — a hosted plugin has no
/// continuous parameters here — exists only when they are asked for.
List<ExpressionDestination> expressionDestinations(
  AppLocalizations l10n,
  List<String> trackNames,
  ControlAvailability availability, {
  bool withActivations = false,
}) {
  final drafts = <String, _Draft>{};
  // One picture per pedal, however many of its parameters are listed.
  final arts = <Object, FxArt?>{};
  FxArt? artOf(Object target) => arts.putIfAbsent(switch (target) {
    FxParamTarget(:final address, :final slotId) ||
    FxSlotTarget(:final address, :final slotId) => (address, slotId),
    FxRackTarget(:final address, :final rackId) => (address, #rack, rackId),
    _ => target,
  }, () => expressionTargetArt(availability.rig, target));
  _Draft draftFor(
    ({String id, ExpressionDestinationKind kind, int order}) place,
    String label,
  ) => drafts.putIfAbsent(
    place.id,
    () => _Draft(
      id: place.id,
      kind: place.kind,
      order: place.order,
      label: label,
    ),
  );

  for (final target in availability.targets) {
    final place = _placeOf(availability.rig, target);
    if (place == null) continue;
    final names = expressionTargetName(
      l10n,
      trackNames,
      availability.rig,
      target,
    );
    draftFor(place, names.destination).groups
        .putIfAbsent(names.group, () => [])
        .add(
          ExpressionControl(
            target: target,
            label: names.control,
            art: artOf(target),
            disabledReason: controlEditBlockLabel(
              l10n,
              availability.blockedBy(target),
            ),
          ),
        );
  }
  if (withActivations) {
    for (final target in availability.rig.bindingTargets) {
      final place = _placeOfAddress(target.address);
      if (place == null) continue;
      draftFor(
        place,
        _addressLabel(l10n, trackNames, target.address),
      ).activations.add(
        ExpressionActivation(
          target: target,
          label: expressionActivationName(l10n, availability.rig, target),
          art: artOf(target),
        ),
      );
    }
  }
  final ordered = drafts.values.toList()
    ..sort((a, b) => a.order.compareTo(b.order));
  return [
    for (final draft in ordered)
      ExpressionDestination(
        id: draft.id,
        kind: draft.kind,
        label: draft.label,
        groups: [
          for (final entry in draft.groups.entries)
            ExpressionControlGroup(label: entry.key, controls: entry.value),
        ],
        activations: draft.activations,
      ),
  ];
}

/// The picture a row draws for [target], or `null` for a target with none.
///
/// Resolved the way the Effects page resolves it, so a pedal in a row here is
/// the pedal on that page:
///
/// - a parameter, or one effect, draws the pedal it belongs to;
/// - a rack draws its rack's picture;
/// - a whole chain draws its rack's picture when the chain IS one rack, and
///   nothing when it is several, or none — there is no single pedal to show;
/// - a fader or the master gain draws nothing, as the pen draws them.
///
/// A target the rig no longer has draws nothing: there is no entry left to
/// ask what it was.
FxArt? expressionTargetArt(ControlRig rig, Object target) {
  FxArt? entryArt(FxAddress address, String slotId) {
    for (final fx in rig.chainEntriesAt(address) ?? const <TrackEffect>[]) {
      // Not live: these rows do not rebuild when a setting changes.
      if (fx.slotId == slotId) return fxEntryArt(fx, live: false);
    }
    return null;
  }

  return switch (target) {
    FxParamTarget(:final address, :final slotId) => entryArt(address, slotId),
    FxSlotTarget(:final address, :final slotId) => entryArt(address, slotId),
    FxRackTarget(:final address, :final rackId) => switch (rig
        .rackGroupAt(address, rackId)
        ?.rack
        ?.art) {
      final art? => FxRackPicture(art),
      null => null,
    },
    // One rack, end to end: anything else is a chain the picture would
    // misname.
    FxChainTarget(:final address) => switch (fxSoleRack(
      rig.chainEntriesAt(address) ?? const [],
    )?.art) {
      final art? => FxRackPicture(art),
      null => null,
    },
    _ => null,
  };
}

/// Whether [target] is an effect, one of its parameters or a rack that was
/// taken out of its chain. A parameter an effect still there no longer has is
/// not one, nor is anything on an output the interface does not have now: its
/// effects are kept, and are back with that output.
bool controlEffectRemoved(ControlRig rig, Object? target) {
  final address = switch (target) {
    FxParamTarget(:final address) ||
    FxSlotTarget(:final address) ||
    FxRackTarget(:final address) => address,
    _ => null,
  };
  if (address == null) return false;
  final entries = rig.chainEntriesAt(address);
  if (entries == null) return address.stage != FxStage.output;
  return switch (target) {
    FxParamTarget(:final slotId) ||
    FxSlotTarget(:final slotId) => !entries.any((fx) => fx.slotId == slotId),
    FxRackTarget(:final rackId) => !entries.any((fx) => fx.rack?.id == rackId),
    _ => false,
  };
}

/// Names an activation within its destination: the effect's own name, the
/// rack's, or the whole chain. A chain that is one rack end to end is offered
/// as its rack ([FxBindingResolver.availableBindingTargets]), so a whole-chain
/// row is always every effect.
///
/// A rack or an effect that is gone has no name left to read, so its row says
/// it was a rack, or that the effect is missing; the row itself shows the
/// binding as missing (R25).
String expressionActivationName(
  AppLocalizations l10n,
  ControlRig rig,
  FxBindingTarget target,
) => switch (target) {
  FxChainTarget() => l10n.externalActivationChain,
  final FxRackTarget rack =>
    fxRackName(rig, rack) ?? l10n.externalActivationRack,
  final FxSlotTarget slot =>
    fxSlotName(l10n, rig, slot) ?? l10n.bindingMissingEffect,
};

/// The destination's label for [address], the way [expressionTargetName] names
/// it for a parameter on the same chain — so a track reached through its chain
/// and through its fader reads as one place.
String _addressLabel(
  AppLocalizations l10n,
  List<String> trackNames,
  FxAddress address,
) => fxStageLabel(l10n, trackNames, address);

/// Where [target] belongs, or `null` for a target no destination covers.
({String id, ExpressionDestinationKind kind, int order})? _placeOf(
  ControlRig rig,
  ControlValueTarget target,
) => switch (target) {
  TrackVolumeTarget(:final channel) ||
  TrackPanTarget(:final channel) => _trackPlace(channel),
  TrackDecayTarget(:final channel) ||
  TrackOneShotTarget(:final channel) ||
  TrackRecordLengthTarget(:final channel) ||
  TrackRecordTimingTarget(:final channel) ||
  TrackFadeTarget(:final channel) => _trackPlace(channel),
  LaneVolumeTarget(:final channel, :final lane) => _placeOfAddress(
    FxAddress(stage: FxStage.loop, index: channel, lane: lane),
  ),
  MonitorVolumeTarget(:final input) ||
  InputPanTarget(:final input) ||
  PairBalanceTarget(
    :final input,
  ) => _placeOfAddress(FxAddress(stage: FxStage.input, index: input)),
  OutputLevelTarget(:final bus) || OutputBalanceTarget(:final bus) =>
    _placeOfAddress(FxAddress(stage: FxStage.output, index: bus)),
  InstrumentLevelTarget(:final instrument) ||
  InstrumentPanTarget(:final instrument) ||
  InstrumentParamTarget(:final instrument) => (
    id: 'instrument:$instrument',
    kind: ExpressionDestinationKind.instruments,
    order:
        _instrumentOrder +
        rig.instrumentNames.keys.toList().indexOf(instrument),
  ),
  ClickVolumeTarget() || ClickPanTarget() => (
    id: 'click',
    kind: ExpressionDestinationKind.output,
    order: _clickOrder,
  ),
  BackingLevelTarget() || BackingPanTarget() => (
    id: 'backing',
    kind: ExpressionDestinationKind.output,
    order: _backingOrder,
  ),
  ClickModeValueTarget() => (
    id: 'loop:defaults',
    kind: ExpressionDestinationKind.loopControls,
    order: _loopControlsOrder,
  ),
  CountInValueTarget() => (
    id: 'loop:defaults',
    kind: ExpressionDestinationKind.loopControls,
    order: _loopControlsOrder,
  ),
  DefaultDecayTarget() ||
  DefaultOneShotTarget() ||
  DefaultRecordLengthTarget() ||
  DefaultRecordTimingTarget() ||
  DefaultFadeTarget() => (
    id: 'loop:defaults',
    kind: ExpressionDestinationKind.loopControls,
    order: _loopControlsOrder,
  ),
  MasterGainTarget() => (
    id: 'master',
    kind: ExpressionDestinationKind.output,
    order: _masterOrder,
  ),
  FxParamTarget(:final address) => _placeOfAddress(address),
};

// The bands keep the kinds apart and leave room inside each one, so a track
// sorts next to its own lanes however the rig happened to report them.
const int _inputOrder = 100000;
const int _instrumentOrder = 150000;
const int _recordedOrder = 200000;
const int _allTracksOrder = 290000;
const int _outputOrder = 300000;
const int _backingOrder = 370000;
const int _clickOrder = 380000;
const int _masterOrder = 390000;
const int _loopControlsOrder = 400000;

({String id, ExpressionDestinationKind kind, int order}) _trackPlace(
  int channel,
) => (
  id: 'track:$channel',
  kind: ExpressionDestinationKind.recordedTrack,
  order: _recordedOrder + channel * 100,
);

/// Where a chain at [address] belongs, or `null` when it names no chain.
({String id, ExpressionDestinationKind kind, int order})? _placeOfAddress(
  FxAddress address,
) => switch (address) {
  FxAddress(stage: FxStage.input, :final index) => (
    id: 'input:$index',
    kind: ExpressionDestinationKind.liveInput,
    order: _inputOrder + index,
  ),
  FxAddress(stage: FxStage.track, :final index) => _trackPlace(index),
  FxAddress(stage: FxStage.loop, :final index, lane: final lane?) => (
    id: 'loop:$index:$lane',
    kind: ExpressionDestinationKind.recordedTrack,
    // Straight after the track it is a part of, in lane order.
    order: _recordedOrder + index * 100 + lane + 1,
  ),
  FxAddress(stage: FxStage.allTracks) => (
    id: 'allTracks',
    kind: ExpressionDestinationKind.recordedTrack,
    order: _allTracksOrder,
  ),
  FxAddress(stage: FxStage.output, :final index) => (
    id: 'output:$index',
    kind: ExpressionDestinationKind.output,
    order: _outputOrder + index,
  ),
  // A Loop address with no lane names no chain, so it offers nothing — the
  // same nothing the resolvers write to it.
  FxAddress(stage: FxStage.loop) => null,
};

/// One destination under construction: a map keyed by heading, so groups keep
/// the order their first control arrived in.
class _Draft {
  new({
    required this.id,
    required this.kind,
    required this.order,
    required this.label,
  });

  final String id;
  final ExpressionDestinationKind kind;
  final int order;
  final String label;
  final Map<String, List<ExpressionControl>> groups = {};
  final List<ExpressionActivation> activations = [];
}

/// What the picker's tab says for [kind] — the Effects page's own words.
String expressionKindLabel(
  AppLocalizations l10n,
  ExpressionDestinationKind kind,
) => switch (kind) {
  ExpressionDestinationKind.liveInput => l10n.fxKindLiveInputs,
  ExpressionDestinationKind.instruments => l10n.actionGroupInstruments,
  ExpressionDestinationKind.recordedTrack => l10n.fxKindRecordedTracks,
  ExpressionDestinationKind.output => l10n.fxKindOutputs,
  ExpressionDestinationKind.loopControls => l10n.expressionKindLoopControls,
};
