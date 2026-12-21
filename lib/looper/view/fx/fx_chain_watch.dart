import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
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
