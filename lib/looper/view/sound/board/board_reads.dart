import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/audio_setup/cubit/outputs_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:segno/looper/view/edit_panel/fx_edit_flows.dart';
import 'package:segno/looper/view/sound/board/board_glyphs.dart';
import 'package:segno/theme/theme.dart';

/// What [input] is called. Watched.
String watchInputName(BuildContext context, int input) =>
    watchFxDestinationName(context, FxDestination.liveInput(input));

/// The picture of [input], from its name. Watched.
BoardGlyph watchInputGlyph(BuildContext context, int input) => boardInputGlyph(
  watchInputName(context, input),
  instrument: input >= kInstrumentSourceBase,
);

/// What [spot] is called. Watched.
String watchSpotName(BuildContext context, SoundSpot spot) => switch (spot) {
  PlayerSpot(:final player) => player.label(context.l10n),
  ChainSpot(:final destination) => watchFxDestinationName(context, destination),
};

/// The picture of [spot] in the bottom row. Watched.
BoardGlyph watchSpotGlyph(
  BuildContext context,
  SoundSpot spot,
) => switch (spot) {
  PlayerSpot(player: SoundPlayer.backing) => BoardGlyph.note,
  PlayerSpot(player: SoundPlayer.click) => BoardGlyph.click,
  ChainSpot(:final destination) => switch (destination.kind) {
    FxDestinationKind.liveInput => watchInputGlyph(context, destination.index),
    FxDestinationKind.recordedTrack => BoardGlyph.mix,
    FxDestinationKind.output => boardOutputGlyph(watchSpotName(context, spot)),
  },
};

/// The picture of an output called [name].
BoardGlyph boardOutputGlyph(String name) {
  final words = name.toLowerCase();
  return const ['phone', 'auric', 'cascos'].any(words.contains)
      ? BoardGlyph.phones
      : BoardGlyph.speaker;
}

/// The highest level [spot] can have, its own number: a track and a player
/// go to twice as loud as they were made.
double spotLevelMost(SoundSpot spot) => switch (spot) {
  PlayerSpot() => 2,
  ChainSpot(:final destination) =>
    destination.kind == FxDestinationKind.recordedTrack ? 2 : 1,
};

/// The level [spot] goes back to: as it was made, or for an instrument the
/// level a new one has.
double spotLevelRest(BuildContext context, SoundSpot spot) => switch (spot) {
  ChainSpot(:final destination)
      when destination.kind == FxDestinationKind.liveInput &&
          SoundRig.of(context.read<LooperBloc>().state).instruments
              .any((source) => source.input == destination.index) =>
    kNewInstrumentLevel,
  _ => 1,
};

double _trackLevel(LooperState state, int channel) =>
    state.tracks
        .where((track) => track.channel == channel)
        .firstOrNull
        ?.volume ??
    1;

/// The level of [spot], or null when it has none. Watched.
double? watchSpotLevel(BuildContext context, SoundSpot spot) => switch (spot) {
  PlayerSpot(player: SoundPlayer.backing) =>
    context.select<BackingMixCubit, double>((c) => c.state.mix.level),
  PlayerSpot(player: SoundPlayer.click) => context.select<TempoCubit, double>(
    (c) => c.state.clickVolume,
  ),
  ChainSpot(:final destination) => switch (destination.kind) {
    FxDestinationKind.liveInput => context.select<MonitorCubit, double>(
      (c) => c.state.forInput(destination.index).volume,
    ),
    FxDestinationKind.recordedTrack =>
      destination.isAllTracks
          ? null
          : context.select<LooperBloc, double>(
              (b) => _trackLevel(b.state, destination.index),
            ),
    FxDestinationKind.output => context.select<LooperBloc, double>(
      (b) => b.state.outputSetup.of(destination.index).level,
    ),
  },
};

/// The level of [spot] now, or null when it has none.
double? readSpotLevel(BuildContext context, SoundSpot spot) => switch (spot) {
  PlayerSpot(player: SoundPlayer.backing) =>
    context.read<BackingMixCubit>().state.mix.level,
  PlayerSpot(player: SoundPlayer.click) =>
    context.read<TempoCubit>().state.clickVolume,
  ChainSpot(:final destination) => switch (destination.kind) {
    FxDestinationKind.liveInput =>
      context.read<MonitorCubit>().state.forInput(destination.index).volume,
    FxDestinationKind.recordedTrack =>
      destination.isAllTracks
          ? null
          : _trackLevel(context.read<LooperBloc>().state, destination.index),
    FxDestinationKind.output =>
      context.read<LooperBloc>().state.outputSetup.of(destination.index).level,
  },
};

/// The outputs [spot] plays through as a mask, or null for what has none to
/// choose. Watched.
int? watchSpotMask(BuildContext context, SoundSpot spot) => switch (spot) {
  PlayerSpot(player: SoundPlayer.backing) =>
    context.select<BackingMixCubit, int>((c) => c.state.mix.outputMask),
  PlayerSpot(player: SoundPlayer.click) => context.select<TempoCubit, int>(
    (c) => c.state.clickOutputMask,
  ),
  ChainSpot(:final destination) => switch (destination.kind) {
    FxDestinationKind.liveInput => context.select<MonitorCubit, int>(
      (c) => c.state.forInput(destination.index).outputMask,
    ),
    FxDestinationKind.recordedTrack =>
      destination.isAllTracks
          ? null
          : context.select<LooperBloc, int>(
              (b) => TrackRoute.of(b.state, destination.index).mask,
            ),
    FxDestinationKind.output => null,
  },
};

/// What the board says under the name of an [input] the interface lacks, or
/// null. A removed instrument's name already says so. Watched.
String? watchInputNote(BuildContext context, int input) =>
    input < kInstrumentSourceBase &&
        context.select<LooperBloc, bool>(
          (b) => SoundRig.of(b.state).lacks(soundInputShown(b.state, input)),
        )
    ? context.l10n.boardNotOnInterface
    : null;

/// Every output [mask] can reach here, in order, with its name and whether the
/// interface has it. Watched.
List<({int bus, String name, bool here})> watchOutputs(
  BuildContext context,
  int mask,
) {
  final (buses, channels) = context.select<LooperBloc, (int, int)>((b) {
    final rig = SoundRig.of(b.state);
    return (rig.buses, rig.outputChannels);
  });
  final names = context.select<OutputsCubit, Map<int, String>>(
    (c) => c.state.names,
  );
  return [
    for (final bus in soundBuses(mask, buses: buses))
      (
        bus: bus,
        here: bus < buses,
        name: bus < buses
            ? context.l10n.outputName(names, bus, channels: channels)
            : context.l10n.outputPairLabel(2 * bus + 1, 2 * bus + 2),
      ),
  ];
}

/// How loud [spot] is now from 0 to 1, on the meter's scale. The players and
/// the instruments are not metered on their own.
double spotPeak(MeterLevels levels, SoundSpot spot, {required int channels}) {
  final peak = switch (spot) {
    PlayerSpot() => 0.0,
    ChainSpot(:final destination) => switch (destination.kind) {
      FxDestinationKind.liveInput =>
        destination.index >= kInstrumentSourceBase
            ? 0.0
            : levels.inputPeak(destination.index),
      FxDestinationKind.recordedTrack =>
        destination.isAllTracks
            ? [for (var i = 0; i < channels; i++) levels.track(i).peak]
                  .fold<double>(0, (most, each) => each > most ? each : most)
            : levels.track(destination.index).peak,
      FxDestinationKind.output => [
        levels.outputChannelPeak(destination.index * 2),
        levels.outputChannelPeak(destination.index * 2 + 1),
      ].reduce((a, b) => a > b ? a : b),
    },
  };
  return peakMeterFill(meterPeak(peak));
}

/// The names of the inputs the player has given one. Watched.
Map<int, String> watchInputNames(BuildContext context) =>
    context.select<InputsCubit, Map<int, String>>((c) => c.state.names);
