import 'package:looper_repository/looper_repository.dart';

/// One chain the effects of a track are in, with what it holds and its own
/// switch.
typedef TrackChain = ({FxAddress address, List<TrackEffect> effects, bool on});

/// The chains that hold [track]'s effects: those its recording brought from
/// each input, in order, then its own. Its own alone while none has any.
///
/// They switch together: what turns a track's effects on and off turns all of
/// them, as Effects off on its board does.
List<TrackChain> trackChains(Track track) {
  final own = (
    address: FxAddress(stage: FxStage.track, index: track.channel),
    effects: track.effects,
    on: track.chainEnabled,
  );
  final brought = [
    if (track.hasContent)
      for (final (index, lane) in track.lanes.indexed)
        if (lane.hasContent && lane.effects.isNotEmpty)
          (
            address: FxAddress(
              stage: FxStage.loop,
              index: track.channel,
              lane: index,
            ),
            effects: lane.effects,
            on: lane.chainEnabled,
          ),
  ];
  return [...brought, if (brought.isEmpty || own.effects.isNotEmpty) own];
}

/// Whether [track]'s effects are on: any of its chains is, and is not held off
/// for room ([held]).
bool trackEffectsOn(Track track, Set<FxAddress> held) =>
    trackChains(track)
        .any((chain) => chain.on && !held.contains(chain.address));
