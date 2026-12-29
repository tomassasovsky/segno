import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/control/binding/track_effects.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';

/// The chain at [address] in [state], for every stage but a live input's,
/// whose chain the monitor cubit owns.
List<TrackEffect> fxChainAt(LooperState state, FxAddress address) =>
    switch (address.stage) {
      FxStage.input => const [],
      FxStage.loop =>
        state.tracks
                .elementAtOrNull(address.index)
                ?.lanes
                .elementAtOrNull(address.lane ?? 0)
                ?.effects ??
            const [],
      FxStage.track =>
        state.tracks.elementAtOrNull(address.index)?.effects ?? const [],
      FxStage.allTracks => state.allTracksChain.entries,
      FxStage.output => state.outputEffects(address.index),
    };

/// The chains that switch with the whole one at [address] in [state], in
/// signal order: a track's with those its recording brought ([trackChains]).
List<FxAddress> fxChainsWith(LooperState state, FxAddress address) =>
    switch (address.stage == FxStage.track
    ? state.tracks.elementAtOrNull(address.index)
    : null) {
      null => [address],
      final track => [for (final chain in trackChains(track)) chain.address],
    };

/// The chain at [address], watched: a live input's from the monitor cubit,
/// which owns it, and every other from the looper's state.
List<TrackEffect> watchFxChain(BuildContext context, FxAddress address) =>
    address.stage == FxStage.input
    ? context.select<MonitorCubit, List<TrackEffect>>(
        (m) => m.state.forInput(address.index).effects,
      )
    : context.select<LooperBloc, List<TrackEffect>>(
        (b) => fxChainAt(b.state, address),
      );

/// The chain at [address], read once, for a handler outside the build.
List<TrackEffect> readFxChain(BuildContext context, FxAddress address) =>
    address.stage == FxStage.input
    ? context.read<MonitorCubit>().state.forInput(address.index).effects
    : fxChainAt(context.read<LooperBloc>().state, address);

/// The saved switch of the whole chain at [address] in [state], for every
/// stage but a live input's, whose switch the monitor cubit owns and which
/// reads as on here. So does a chain that is not there.
bool fxChainSwitchAt(LooperState state, FxAddress address) =>
    switch (address.stage) {
      FxStage.input => true,
      FxStage.loop =>
        state.tracks
                .elementAtOrNull(address.index)
                ?.lanes
                .elementAtOrNull(address.lane ?? 0)
                ?.chainEnabled ??
            true,
      FxStage.track =>
        state.tracks.elementAtOrNull(address.index)?.chainEnabled ?? true,
      FxStage.allTracks => state.allTracksChain.chainEnabled,
      FxStage.output => state.outputChainEnabled(address.index),
    };

/// Whether the whole chain at [address] in [state] plays: its saved switch is
/// on ([fxChainSwitchAt]) and the effects budget does not hold it off
/// ([LooperState.fxHeld]).
bool fxChainOnAt(LooperState state, FxAddress address) =>
    !state.fxHeld.contains(address) && fxChainSwitchAt(state, address);

/// Whether the chain at [address], switched on by the player, is silent for
/// want of room: the effects budget holds it off and it still does not fit.
/// Watched.
bool watchFxChainShortOfRoom(BuildContext context, FxAddress address) {
  final repository = context.read<LooperRepository>();
  return context.select<LooperBloc, bool>(
        (b) => _heldForRoom(b.state, repository, address),
      ) &&
      (address.stage != FxStage.input ||
          context.select<MonitorCubit, bool>(
            (m) => m.state.forInput(address.index).chainEnabled,
          ));
}

/// [watchFxChainShortOfRoom], read once, for a handler.
bool readFxChainShortOfRoom(BuildContext context, FxAddress address) =>
    _heldForRoom(
      context.read<LooperBloc>().state,
      context.read<LooperRepository>(),
      address,
    ) &&
    (address.stage != FxStage.input ||
        context
            .read<MonitorCubit>()
            .state
            .forInput(address.index)
            .chainEnabled);

bool _heldForRoom(
  LooperState state,
  LooperRepository repository,
  FxAddress address,
) =>
    state.fxHeld.contains(address) &&
    fxChainSwitchAt(state, address) &&
    !repository.fxHeldChainFits(address);

/// Whether the whole chain at [address] plays ([fxChainOnAt]), watched.
bool watchFxChainOn(BuildContext context, FxAddress address) =>
    context.select<LooperBloc, bool>((b) => fxChainOnAt(b.state, address)) &&
    (address.stage != FxStage.input ||
        context.select<MonitorCubit, bool>(
          (m) => m.state.forInput(address.index).chainEnabled,
        ));

/// Whether the whole chain at [address] plays ([fxChainOnAt]), read once, for
/// a handler.
bool readFxChainOn(BuildContext context, FxAddress address) =>
    fxChainOnAt(context.read<LooperBloc>().state, address) &&
    (address.stage != FxStage.input ||
        context
            .read<MonitorCubit>()
            .state
            .forInput(address.index)
            .chainEnabled);
