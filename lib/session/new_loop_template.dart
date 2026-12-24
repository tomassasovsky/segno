import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';

/// What a New session sets up on top of the empty rig (#1513 D4): a chain for
/// some tracks, a name for each of them and the inputs they record. Resolved
/// above the session layer, which never sees where they came from.
class NewLoopTemplate extends Equatable {
  /// Creates a template that puts [trackChains] on their tracks, names them
  /// [names] and has them record [trackInputs].
  const new({
    required this.trackChains,
    required this.names,
    this.trackInputs = const {},
  });

  /// The track chain each channel (0-based) starts with. It replaces the
  /// chain the track carried, and the channel's lane chains are dropped.
  final Map<int, FxChainEnvelope> trackChains;

  /// The name each channel takes. Track names are global settings, so this
  /// outlives the loop.
  final Map<int, String> names;

  /// The inputs each channel records, one per lane, with both sides of a
  /// stereo pair (SEG-280). They replace the ones the track had. A channel
  /// that is not here keeps its own.
  final Map<int, List<int>> trackInputs;

  /// This template with [trackInputs].
  NewLoopTemplate recording(Map<int, List<int>> trackInputs) => NewLoopTemplate(
    trackChains: trackChains,
    names: names,
    trackInputs: trackInputs,
  );

  @override
  List<Object?> get props => [trackChains, names, trackInputs];
}

/// Whether [template] fits the effects budget on [looper]'s live chains,
/// by the rule every effects edit uses ([LooperRepository.fxGrowthNs]): the
/// growth is the template's chains in place of its channels' track chains,
/// with those channels' lane chains dropped, and only a growth larger than
/// [LooperRepository.fxRoomNs] is refused. A template that makes an
/// over-budget rig lighter is never refused.
bool newLoopTemplateFits(LooperRepository looper, NewLoopTemplate template) {
  final channels = template.trackChains.keys.toSet();
  final growth = looper.fxGrowthNs({
    for (final MapEntry(key: channel, value: chain)
        in template.trackChains.entries)
      FxAddress(stage: FxStage.track, index: channel): chain.entries,
    for (final (channel, lane) in looper.allLaneChains().keys)
      if (channels.contains(channel))
        FxAddress(stage: FxStage.loop, index: channel, lane: lane): const [],
  });
  return growth <= 0 || growth <= looper.fxRoomNs;
}

/// Whether every input [template] records can be recorded on [looper] now:
/// the interface has it ([LooperRepository.isSource]), and no track records
/// one side of a stereo pair alone. Applying a rig checks neither, and a
/// missing input records silence.
bool newLoopTemplateInputsExist(
  LooperRepository looper,
  NewLoopTemplate template,
) => template.trackInputs.values.every(
  (inputs) =>
      inputs.every(looper.isSource) &&
      looper.inputSetup.pairs.keys.every(
        (lower) => inputs.contains(lower) == inputs.contains(lower + 1),
      ),
);
