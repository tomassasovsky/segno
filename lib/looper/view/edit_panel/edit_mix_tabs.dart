import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/audio_setup/cubit/outputs_cubit.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fade_durations_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/view/edit_panel/edit_controls_view.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';

/// A track's level as it reads: `+2.9 dB`, `0.0 dB`, or `-∞ dB`.
String editLevelText(AppLocalizations l10n, double volume) {
  if (volume <= 0) return l10n.soundDb('-∞');
  final db = 20 * math.log(volume) / math.ln10;
  final text = db.abs() < 0.05 ? '0.0' : db.toStringAsFixed(1);
  return l10n.soundDb(db >= 0.05 ? '+$text' : text);
}

/// A pan as it reads: `Centre`, `30% L` or `30% R`.
String editPanText(AppLocalizations l10n, double pan) {
  final percent = (pan.abs() * 100).round();
  if (percent == 0) return l10n.soundCentre;
  return pan < 0
      ? l10n.editPanelPanLeft(percent)
      : l10n.editPanelPanRight(percent);
}

/// The outputs [mask] reaches, joined: `Main + Monitor`, or `Nothing`.
String editOutputsText(
  AppLocalizations l10n, {
  required int mask,
  required int buses,
  required int channels,
  required Map<int, String> names,
}) {
  final reached = [
    for (var bus = 0; bus < buses; bus++)
      if (mask & outputBusMask(bus, channels: channels) != 0)
        l10n.outputName(names, bus, channels: channels),
  ];
  return reached.isEmpty ? l10n.editPanelNothing : reached.join(' + ');
}

/// The masks a turn steps through: each output alone, then all of them.
List<int> editOutputMasks({required int buses, required int channels}) {
  final single = [
    for (var bus = 0; bus < buses; bus++)
      outputBusMask(bus, channels: channels),
  ];
  return [
    ...single,
    if (single.length > 1) single.fold(0, (all, mask) => all | mask),
  ];
}

/// [masks]' next after [current], [delta] steps on, wrapping.
int _stepMask(List<int> masks, int current, int delta) {
  if (masks.isEmpty) return current;
  final at = masks.indexOf(current);
  final from = at < 0 ? (delta > 0 ? -1 : 0) : at;
  return masks[(from + delta) % masks.length];
}

/// The fade time's range, as the fade settings keep it.
const int _fadeMinMs = 500;
const int _fadeMaxMs = 30000;

/// A track's Mix tab (SEG-233, `PanelMix`): Level, Pan, Sends to, Records
/// from, Reverse and Fade time. A push of the encoder mutes the track.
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
    final (buses, channels, inputs) = context
        .select<LooperBloc, (int, int, int)>(
          (b) => (
            b.state.outputBusCount,
            b.state.status.outputChannels,
            b.state.status.inputChannels,
          ),
        );
    final outputNames = context.select<OutputsCubit, Map<int, String>>(
      (c) => c.state.names,
    );
    final inputNames = context.select<InputsCubit, Map<int, String>>(
      (c) => c.state.names,
    );
    final sources = context.select<LooperBloc, List<LiveSource>>(
      (b) => b.state.liveSources,
    );
    final fadeMs = context.select<FadeDurationsCubit, int?>(
      (c) => c.state?.effectiveMs(channel),
    );
    if (track == null) return const SizedBox.shrink();
    final masks = editOutputMasks(buses: buses, channels: channels);
    final recordsFrom = [
      for (var input = 0; input < math.max(inputs, 1); input++)
        if (track.inputMask & (1 << input) != 0)
          l10n.inputName(inputNames, input, sources: sources),
    ];
    final firstInput = track.inputMask == 0
        ? -1
        : (math.log(track.inputMask & -track.inputMask) / math.ln2).round();
    void recordFrom(int input) {
      for (var i = 0; i < inputs; i++) {
        final on = track.inputMask & (1 << i) != 0;
        if (on != (i == input)) {
          bloc.add(
            LooperRecordingInputChanged(channel, i, selected: i == input),
          );
        }
      }
    }

    return EditControlsView(
      key: const Key('edit_panel_mix'),
      hint: l10n.editPanelTurnMute,
      onPush: () => bloc.add(LooperMuteToggled(channel)),
      controls: [
        EditControl(
          tile: EditTileData(
            name: l10n.mixerLevel,
            value: editLevelText(l10n, track.volume),
            fraction: track.volume / 2,
            off: track.muted,
          ),
          onStep: (delta) => bloc.add(
            LooperVolumeChanged(
              channel,
              (track.volume + delta * 0.02).clamp(0.0, 2.0),
            ),
          ),
          onSet: (fraction) =>
              bloc.add(LooperVolumeChanged(channel, fraction * 2)),
        ),
        EditControl(
          tile: EditTileData(
            name: l10n.editPanelPan,
            value: editPanText(l10n, track.pan),
            fraction: (track.pan + 1) / 2,
          ),
          onStep: (delta) => bloc.add(
            LooperTrackPanChanged(
              channel,
              pan: (track.pan + delta * 0.05).clamp(-1.0, 1.0),
            ),
          ),
          onSet: (fraction) =>
              bloc.add(LooperTrackPanChanged(channel, pan: fraction * 2 - 1)),
        ),
        EditControl(
          tile: EditTileData(
            name: l10n.editPanelSendsTo,
            value: editOutputsText(
              l10n,
              mask: track.outputMask,
              buses: buses,
              channels: channels,
              names: outputNames,
            ),
            fraction: masks.isEmpty
                ? 0
                : (masks.indexOf(track.outputMask) + 1) / masks.length,
            off: track.outputMask == 0,
          ),
          onStep: (delta) => bloc.add(
            LooperTrackOutputChanged(
              channel,
              _stepMask(masks, track.outputMask, delta),
            ),
          ),
        ),
        EditControl(
          tile: EditTileData(
            name: l10n.editPanelRecordsFrom,
            value: recordsFrom.isEmpty
                ? l10n.editPanelNothing
                : recordsFrom.join(' + '),
            fraction: inputs == 0 ? 0 : (firstInput + 1) / inputs,
            off: recordsFrom.isEmpty,
          ),
          onStep: (delta) {
            if (inputs == 0) return;
            recordFrom(((firstInput < 0 ? 0 : firstInput) + delta) % inputs);
          },
        ),
        EditControl(
          tile: EditTileData(
            name: l10n.editPanelReverse,
            value: track.reversed ? l10n.editPanelOn : l10n.editPanelOff,
            fraction: track.reversed ? 1 : 0,
            off: !track.reversed,
          ),
          onStep: (_) => unawaited(
            context.read<ControlCubit>().toggleTrackReverse(channel),
          ),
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
      ],
    );
  }

  /// [ms] in seconds: `2`, or `2.5`.
  static String _seconds(int ms) =>
      ms % 1000 == 0 ? '${ms ~/ 1000}' : (ms / 1000).toStringAsFixed(1);
}

/// An input's Input tab (SEG-233, `FxInput`): Hear live, Records into,
/// Sends to and Pan.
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
    final monitor = context.select<MonitorCubit, InputMonitor>(
      (c) => c.state.forInput(input),
    );
    final (buses, channels, pan) = context
        .select<LooperBloc, (int, int, double)>(
          (b) => (
            b.state.outputBusCount,
            b.state.status.outputChannels,
            b.state.inputSetup.panOf(input),
          ),
        );
    final recordsInto = context.select<LooperBloc, List<int>>(
      (b) => [
        for (final track in b.state.tracks)
          if (track.inputMask & (1 << input) != 0) track.channel + 1,
      ],
    );
    final outputNames = context.select<OutputsCubit, Map<int, String>>(
      (c) => c.state.names,
    );
    final masks = editOutputMasks(buses: buses, channels: channels);
    const modes = [MonitorMode.off, MonitorMode.auto, MonitorMode.on];
    final mode = modes.indexOf(monitor.mode);
    return EditControlsView(
      key: const Key('edit_panel_input'),
      hint: l10n.editPanelTurnChange,
      controls: [
        EditControl(
          tile: EditTileData(
            name: l10n.soundHearLive,
            value: switch (monitor.mode) {
              MonitorMode.off => l10n.soundHearNever,
              MonitorMode.auto => l10n.soundHearRecording,
              MonitorMode.on => l10n.soundHearAlways,
            },
            fraction: mode / (modes.length - 1),
            off: monitor.mode == MonitorMode.off,
          ),
          onStep: (delta) => unawaited(
            monitors.setMode(input, modes[(mode + delta) % modes.length]),
          ),
        ),
        EditControl(
          tile: EditTileData(
            name: l10n.soundRecordsInto,
            value: recordsInto.isEmpty
                ? l10n.editPanelNothing
                : recordsInto.join(' + '),
            fraction: recordsInto.isEmpty ? 0 : 1,
            off: recordsInto.isEmpty,
          ),
          // Which tracks record an input is set out in Sound, one check per
          // track.
          onStep: (_) => unawaited(openSound()),
        ),
        EditControl(
          tile: EditTileData(
            name: l10n.editPanelSendsTo,
            value: editOutputsText(
              l10n,
              mask: monitor.outputMask,
              buses: buses,
              channels: channels,
              names: outputNames,
            ),
            fraction: masks.isEmpty
                ? 0
                : (masks.indexOf(monitor.outputMask) + 1) / masks.length,
            off: monitor.outputMask == 0,
          ),
          onStep: (delta) => unawaited(
            monitors.setOutputMask(
              input,
              _stepMask(masks, monitor.outputMask, delta),
            ),
          ),
        ),
        EditControl(
          tile: EditTileData(
            name: l10n.editPanelPan,
            value: editPanText(l10n, pan),
            fraction: (pan + 1) / 2,
          ),
          onStep: (delta) => bloc.add(
            LooperInputPanChanged(
              input,
              pan: (pan + delta * 0.05).clamp(-1.0, 1.0),
            ),
          ),
          onSet: (fraction) =>
              bloc.add(LooperInputPanChanged(input, pan: fraction * 2 - 1)),
        ),
      ],
    );
  }
}
