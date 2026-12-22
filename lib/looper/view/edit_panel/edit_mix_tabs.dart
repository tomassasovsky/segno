import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/audio_setup/cubit/outputs_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fade_durations_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:segno/looper/view/edit_panel/edit_choices.dart';
import 'package:segno/looper/view/edit_panel/edit_controls_view.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';

/// A track's level as it reads: `+2.9 dB`, `0.0 dB`, or `-∞ dB`.
String editLevelText(AppLocalizations l10n, double volume) {
  if (volume <= 0) return l10n.soundDb('-∞');
  final db = 20 * math.log(volume) / math.ln10;
  final text = db.abs() < 0.05 ? '0.0' : db.toStringAsFixed(1);
  return l10n.soundDb(db >= 0.05 ? '+$text' : text);
}

/// An output's level as it reads, in whole decibels: `0 dB`, `-6 dB`.
String editOutputLevelText(AppLocalizations l10n, double level) {
  if (level <= 0) return l10n.soundDb('-∞');
  final db = (20 * math.log(level) / math.ln10).round();
  return l10n.soundDb(db == 0 ? '0' : '$db');
}

/// A pan as it reads: `Centre`, `30% L` or `30% R`.
String editPanText(AppLocalizations l10n, double pan) {
  final percent = (pan.abs() * 100).round();
  if (percent == 0) return l10n.soundCentre;
  return pan < 0
      ? l10n.editPanelPanLeft(percent)
      : l10n.editPanelPanRight(percent);
}

/// The fade time's range, as the fade settings keep it.
const int _fadeMinMs = 500;
const int _fadeMaxMs = 30000;

/// How far one step of the encoder moves a level or a pan.
const double _step = 0.05;

/// The players Sound lists after the tracks and outputs.
enum SoundPlayer {
  /// The song file.
  backing,

  /// The metronome.
  click;

  /// What it is called.
  String label(AppLocalizations l10n) => switch (this) {
    backing => l10n.soundBacking,
    click => l10n.soundClick,
  };
}

/// `Plays through`: the outputs a source sent by [mask] reaches, one cell
/// each.
class _PlaysThrough extends StatelessWidget {
  const new({
    required this.mask,
    required this.onMask,
    this.rows = 1,
    super.key,
  });

  final int mask;
  final ValueChanged<int> onMask;
  final int rows;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (buses, channels) = context.select<LooperBloc, (int, int)>((b) {
      final rig = SoundRig.of(b.state);
      return (rig.buses, rig.outputChannels);
    });
    final names = context.select<OutputsCubit, Map<int, String>>(
      (c) => c.state.names,
    );
    return EditChoiceSection(
      title: l10n.editPanelPlaysThrough,
      hint: buses == 0
          ? l10n.routingNoDestinationsYet
          : mask == 0
          ? l10n.editPanelPlaysNowhere
          : null,
      columns: 2,
      rows: rows,
      choices: [
        for (final bus in soundBuses(mask, buses: buses))
          EditChoice(
            id: bus,
            label: bus < buses
                ? l10n.outputName(names, bus, channels: channels)
                : l10n.outputPairLabel(2 * bus + 1, 2 * bus + 2),
            on: outputMaskDrivesBus(mask, bus),
            onTap: () => onMask(toggledBusMask(mask, bus, channels: channels)),
          ),
      ],
    );
  }
}

/// A track's Mix and routing tab (SEG-240, `SoundMapTrack`): the inputs it
/// records, the outputs it plays through, then Level, Pan, Fade time, Mute
/// and Reverse. A push of the encoder mutes the track.
class TrackMixTab extends StatelessWidget {
  /// Creates a [TrackMixTab].
  const new({required this.channel, super.key});

  /// The track.
  final int channel;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final bloc = context.read<LooperBloc>();
    final track = context.select<LooperBloc, Track?>(
      (b) => b.state.tracks.where((t) => t.channel == channel).firstOrNull,
    );
    final route = context.select<LooperBloc, TrackRoute>(
      (b) => TrackRoute.of(b.state, channel),
    );
    final rig = context.select<LooperBloc, SoundRig>(
      (b) => SoundRig.of(b.state),
    );
    final inputNames = context.select<InputsCubit, Map<int, String>>(
      (c) => c.state.names,
    );
    final name = context.select<TracksCubit, String>(
      (c) => l10n.trackName(c.state.names, channel),
    );
    final fadeMs = context.select<FadeDurationsCubit, int?>(
      (c) => c.state?.effectiveMs(channel),
    );
    if (track == null) return const SizedBox.shrink();
    // The device's sources, then any this track still records that the
    // device has not got, so it can be switched off.
    final listed = [
      for (final source in rig.inputs) source.input,
      for (final source in rig.instruments) source.input,
    ];
    final sources = [
      ...listed,
      for (final input in route.inputs)
        if (!listed.contains(input) &&
            !rig.inputs.any((s) => s.paired && s.input + 1 == input))
          input,
    ];
    void mute() => bloc.add(LooperMuteToggled(channel));
    void reverse() =>
        unawaited(context.read<ControlCubit>().toggleTrackReverse(channel));

    return EditControlsView(
      key: const Key('edit_panel_mix'),
      name: name,
      hint: l10n.editPanelTurnMute,
      onPush: mute,
      choices: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 32,
          children: [
            Expanded(
              flex: 3,
              child: EditChoiceSection(
                key: const Key('edit_records_from'),
                title: l10n.editPanelRecordsFrom,
                hint: route.locked
                    ? l10n.routingLockedInputs
                    : route.full
                    ? l10n.routingTrackFull(kMaxLanes)
                    : l10n.editPanelRecordsFromHint,
                columns: 3,
                rows: 2,
                choices: [
                  for (final input in sources)
                    EditChoice(
                      id: input,
                      label: l10n.inputName(
                        inputNames,
                        input,
                        sources: rig.sources,
                      ),
                      on: route.inputs.contains(input),
                      onTap: route.canSwitch(input)
                          ? () => bloc.add(
                              LooperRecordingInputChanged(
                                channel,
                                input,
                                selected: !route.inputs.contains(input),
                              ),
                            )
                          : null,
                    ),
                ],
              ),
            ),
            Expanded(
              flex: 2,
              child: _PlaysThrough(
                key: const Key('edit_plays_through'),
                mask: route.mask,
                rows: 2,
                onMask: (mask) =>
                    bloc.add(LooperTrackOutputChanged(channel, mask)),
              ),
            ),
          ],
        ),
      ],
      controls: [
        EditControl(
          tile: EditTileData(
            name: l10n.editPanelLevel,
            value: editLevelText(l10n, track.volume),
            fraction: track.volume / 2,
            off: track.muted,
          ),
          // Steps count from the live value, so a fast turn loses none.
          onStep: (delta) => bloc.add(LooperVolumeStepped(channel, delta)),
          onSet: (fraction) =>
              bloc.add(LooperVolumeChanged(channel, fraction * 2)),
        ),
        EditControl(
          tile: EditTileData(
            name: l10n.editPanelPan,
            value: editPanText(l10n, track.pan),
            fraction: (track.pan + 1) / 2,
          ),
          onStep: (delta) =>
              bloc.add(LooperTrackPanStepped(channel, delta * _step)),
          onSet: (fraction) =>
              bloc.add(LooperTrackPanChanged(channel, pan: fraction * 2 - 1)),
        ),
        EditControl(
          tile: EditTileData(
            name: l10n.editPanelFadeTime,
            value: fadeMs == null
                ? l10n.editPanelNothing
                : l10n.editPanelSeconds(_seconds(fadeMs)),
            fraction: fadeMs == null
                ? 0
                : (fadeMs - _fadeMinMs) / (_fadeMaxMs - _fadeMinMs),
            off: fadeMs == null,
          ),
          onStep: (delta) =>
              context.read<FadeDurationsCubit>().step(channel, delta * 500),
        ),
        _onOff(l10n, l10n.soundMute, on: track.muted, onTap: mute),
        _onOff(l10n, l10n.editPanelReverse, on: track.reversed, onTap: reverse),
      ],
    );
  }

  /// [ms] in seconds: `2`, or `2.5`.
  static String _seconds(int ms) =>
      ms % 1000 == 0 ? '${ms ~/ 1000}' : (ms / 1000).toStringAsFixed(1);
}

/// An on or off setting's tile.
EditControl _onOff(
  AppLocalizations l10n,
  String name, {
  required bool on,
  required VoidCallback onTap,
}) => EditControl(
  tile: EditTileData(
    name: name,
    value: on ? l10n.editPanelOn : l10n.editPanelOff,
    fraction: null,
    off: !on,
  ),
  onStep: (_) => onTap(),
  onTap: onTap,
);

/// A live input's or an instrument's Mix and routing tab (SEG-240,
/// `SoundMapInput`): the tracks it records into, when it is heard live, the
/// outputs it plays through, and its pan.
class InputMixTab extends StatelessWidget {
  /// Creates an [InputMixTab].
  const new({required this.input, super.key});

  /// The input.
  final int input;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final bloc = context.read<LooperBloc>();
    final monitors = context.read<MonitorCubit>();
    final (:mode, :mask, :muted) = context
        .select<MonitorCubit, ({MonitorMode mode, int mask, bool muted})>((c) {
          final monitor = c.state.forInput(input);
          return (
            mode: monitor.mode,
            mask: monitor.outputMask,
            muted: monitor.muted,
          );
        });
    final rig = context.select<LooperBloc, SoundRig>(
      (b) => SoundRig.of(b.state),
    );
    final (paired, pan) = context.select<LooperBloc, (bool, double)>((b) {
      final setup = b.state.inputSetup;
      final paired = setup.isPairLeft(input);
      return (paired, paired ? setup.balanceOf(input) : setup.panOf(input));
    });
    final names = context.select<InputsCubit, Map<int, String>>(
      (c) => c.state.names,
    );
    final trackNames = context.select<TracksCubit, List<String>>(
      (c) => c.state.names,
    );
    final routes = context.select<LooperBloc, List<TrackRoute>>(
      (b) => [
        for (final channel in rig.channels) TrackRoute.of(b.state, channel),
      ],
    );
    void panTo(double value) {
      final next = value.clamp(-1.0, 1.0);
      bloc.add(
        paired
            ? LooperInputBalanceChanged(input, balance: next)
            : LooperInputPanChanged(input, pan: next),
      );
    }

    return EditControlsView(
      key: const Key('edit_panel_input'),
      name: l10n.inputName(names, input, sources: rig.sources),
      hint: l10n.editPanelTurnChange,
      choices: [
        EditChoiceSection(
          key: const Key('edit_records_into'),
          title: l10n.soundRecordsInto,
          hint: routes.any((route) => route.locked)
              ? l10n.editPanelRecordsIntoLocked
              : l10n.editPanelRecordsIntoHint,
          columns: 8,
          choices: [
            for (final (i, channel) in rig.channels.indexed)
              EditChoice(
                id: channel,
                label: l10n.numberedTrackName(trackNames, channel),
                on: routes[i].inputs.contains(input),
                onTap: routes[i].canSwitch(input)
                    ? () => bloc.add(
                        LooperRecordingInputChanged(
                          channel,
                          input,
                          selected: !routes[i].inputs.contains(input),
                        ),
                      )
                    : null,
              ),
          ],
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 32,
          children: [
            Expanded(
              child: EditChoiceSection(
                key: const Key('edit_hear_live'),
                title: l10n.soundHearLive,
                hint: muted ? l10n.routingHearMuted : null,
                columns: 3,
                choices: [
                  for (final (value, word) in [
                    (MonitorMode.off, l10n.soundHearNever),
                    (MonitorMode.auto, l10n.soundHearRecording),
                    (MonitorMode.on, l10n.soundHearAlways),
                  ])
                    EditChoice(
                      id: value,
                      label: word,
                      on: value == mode,
                      onTap: () => unawaited(monitors.setMode(input, value)),
                    ),
                ],
              ),
            ),
            Expanded(
              child: _PlaysThrough(
                key: const Key('edit_plays_through'),
                mask: mask,
                onMask: (next) =>
                    unawaited(monitors.setOutputMask(input, next)),
              ),
            ),
          ],
        ),
      ],
      controls: [
        EditControl(
          tile: EditTileData(
            name: paired ? l10n.routingBalance : l10n.editPanelPan,
            value: editPanText(l10n, pan),
            fraction: (pan + 1) / 2,
          ),
          onStep: (delta) => paired
              ? panTo(bloc.state.inputSetup.balanceOf(input) + delta * _step)
              : bloc.add(LooperInputPanStepped(input, delta * _step)),
          onSet: (fraction) => panTo(fraction * 2 - 1),
        ),
      ],
    );
  }
}

/// An output's Mix and routing tab (SEG-240, `SoundMapOutput`): everything
/// that can play there, then Level, Balance, Mute and Stereo or mono. A push
/// of the encoder mutes the output.
class OutputMixTab extends StatelessWidget {
  /// Creates an [OutputMixTab].
  const new({required this.bus, super.key});

  /// The output.
  final int bus;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final bloc = context.read<LooperBloc>();
    final monitors = context.read<MonitorCubit>();
    final rig = context.select<LooperBloc, SoundRig>(
      (b) => SoundRig.of(b.state),
    );
    final setup = context.select<LooperBloc, OutputBus>(
      (b) => b.state.outputSetup.of(bus),
    );
    final live = [
      for (final source in rig.inputs) source.input,
      for (final source in rig.instruments) source.input,
    ];
    final liveMasks = context.select<MonitorCubit, List<int>>(
      (c) => [for (final input in live) c.state.forInput(input).outputMask],
    );
    final trackMasks = context.select<LooperBloc, List<int>>(
      (b) => [
        for (final channel in rig.channels)
          TrackRoute.of(b.state, channel).mask,
      ],
    );
    final backing = context.select<BackingMixCubit, int>(
      (c) => c.state.mix.outputMask,
    );
    final click = context.select<TempoCubit, int>(
      (c) => c.state.clickOutputMask,
    );
    final inputNames = context.select<InputsCubit, Map<int, String>>(
      (c) => c.state.names,
    );
    final trackNames = context.select<TracksCubit, List<String>>(
      (c) => c.state.names,
    );
    final outputNames = context.select<OutputsCubit, Map<int, String>>(
      (c) => c.state.names,
    );
    final channels = rig.outputChannels;
    // An odd last jack is one channel: no balance, and only mono.
    final stereo = 2 * bus + 1 < channels;
    EditChoice sent(
      Object id,
      String label,
      int mask,
      ValueChanged<int> onMask,
    ) => EditChoice(
      id: id,
      label: label,
      on: outputMaskDrivesBus(mask, bus),
      onTap: () => onMask(toggledBusMask(mask, bus, channels: channels)),
    );
    void mute() => bloc.add(LooperOutputMuteChanged(bus, muted: !setup.muted));
    void levelTo(double level) =>
        bloc.add(LooperOutputLevelChanged(bus, level: level.clamp(0.0, 1.0)));
    void balanceTo(double balance) => bloc.add(
      LooperOutputBalanceChanged(bus, balance: balance.clamp(-1.0, 1.0)),
    );

    return EditControlsView(
      key: const Key('edit_panel_output'),
      name: l10n.outputName(outputNames, bus, channels: channels),
      hint: l10n.editPanelTurnMute,
      onPush: mute,
      choices: [
        EditChoiceSection(
          key: const Key('edit_plays_here'),
          title: l10n.editPanelPlaysHere,
          hint: l10n.editPanelPlaysHereHint,
          columns: 7,
          rows: 2,
          choices: [
            for (final (i, input) in live.indexed)
              sent(
                ('input', input),
                l10n.inputName(inputNames, input, sources: rig.sources),
                liveMasks[i],
                (mask) => unawaited(monitors.setOutputMask(input, mask)),
              ),
            for (final (i, channel) in rig.channels.indexed)
              sent(
                ('track', channel),
                l10n.numberedTrackName(trackNames, channel),
                trackMasks[i],
                (mask) => bloc.add(LooperTrackOutputChanged(channel, mask)),
              ),
            sent(
              SoundPlayer.backing,
              l10n.soundBacking,
              backing,
              context.read<BackingMixCubit>().setOutput,
            ),
            sent(
              SoundPlayer.click,
              l10n.soundClick,
              click,
              (mask) =>
                  unawaited(context.read<TempoCubit>().setClickOutput(mask)),
            ),
          ],
        ),
      ],
      controls: [
        EditControl(
          tile: EditTileData(
            name: l10n.editPanelLevel,
            value: editOutputLevelText(l10n, setup.level),
            fraction: setup.level,
            off: setup.muted,
          ),
          onStep: (delta) =>
              levelTo(bloc.state.outputSetup.of(bus).level + delta * _step),
          onSet: levelTo,
        ),
        if (stereo)
          EditControl(
            tile: EditTileData(
              name: l10n.routingBalance,
              value: editPanText(l10n, setup.balance),
              fraction: (setup.balance + 1) / 2,
            ),
            onStep: (delta) => balanceTo(
              bloc.state.outputSetup.of(bus).balance + delta * _step,
            ),
            onSet: (fraction) => balanceTo(fraction * 2 - 1),
          ),
        _onOff(l10n, l10n.soundMute, on: setup.muted, onTap: mute),
        if (stereo)
          EditControl(
            tile: EditTileData(
              name: l10n.editPanelStereoOrMono,
              value: setup.mono
                  ? l10n.routingOutputMono
                  : l10n.routingOutputStereo,
              fraction: null,
            ),
            onStep: (_) =>
                bloc.add(LooperOutputMonoChanged(bus, mono: !setup.mono)),
            onTap: () =>
                bloc.add(LooperOutputMonoChanged(bus, mono: !setup.mono)),
          ),
      ],
    );
  }
}

/// The backing track's or the click's settings in Sound: the outputs it
/// plays through, its level and its pan. Neither has effects.
class PlayerMixTab extends StatelessWidget {
  /// Creates a [PlayerMixTab].
  const new({required this.player, super.key});

  /// Which player.
  final SoundPlayer player;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tempo = context.read<TempoCubit>();
    final mix = context.read<BackingMixCubit>();
    final (int mask, double level, double pan) = switch (player) {
      SoundPlayer.backing =>
        context.select<BackingMixCubit, (int, double, double)>(
          (c) => (c.state.mix.outputMask, c.state.mix.level, c.state.mix.pan),
        ),
      SoundPlayer.click => (
        context.select<TempoCubit, int>((c) => c.state.clickOutputMask),
        context.select<TempoCubit, double>((c) => c.state.clickVolume),
        context.select<BackingMixCubit, double>((c) => c.state.clickPan),
      ),
    };
    void levelTo(double value) {
      final next = value.clamp(0.0, 2.0);
      switch (player) {
        case SoundPlayer.backing:
          mix.setLevel(next);
        case SoundPlayer.click:
          unawaited(tempo.setClickVolume(next));
      }
    }

    void panTo(double value) => switch (player) {
      SoundPlayer.backing => mix.setPan(value),
      SoundPlayer.click => mix.setClickPan(value),
    };
    double levelNow() => switch (player) {
      SoundPlayer.backing => mix.state.mix.level,
      SoundPlayer.click => tempo.state.clickVolume,
    };
    double panNow() => switch (player) {
      SoundPlayer.backing => mix.state.mix.pan,
      SoundPlayer.click => mix.state.clickPan,
    };

    return EditControlsView(
      key: const Key('edit_panel_player'),
      name: player.label(l10n),
      hint: l10n.editPanelTurnChange,
      choices: [
        _PlaysThrough(
          key: const Key('edit_plays_through'),
          mask: mask,
          rows: 2,
          onMask: (next) => switch (player) {
            SoundPlayer.backing => mix.setOutput(next),
            SoundPlayer.click => unawaited(tempo.setClickOutput(next)),
          },
        ),
      ],
      controls: [
        EditControl(
          tile: EditTileData(
            name: l10n.editPanelLevel,
            value: editLevelText(l10n, level),
            fraction: level / 2,
          ),
          onStep: (delta) => levelTo(levelNow() + delta * _step),
          onSet: (fraction) => levelTo(fraction * 2),
        ),
        EditControl(
          tile: EditTileData(
            name: l10n.editPanelPan,
            value: editPanText(l10n, pan),
            fraction: (pan + 1) / 2,
          ),
          onStep: (delta) => panTo(panNow() + delta * _step),
          onSet: (fraction) => panTo(fraction * 2 - 1),
        ),
      ],
    );
  }
}
