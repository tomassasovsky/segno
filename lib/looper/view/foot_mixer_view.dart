import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/foot_mixer_monitors_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/foot_pedal_rows.dart';
import 'package:segno/looper/view/foot_top_bar.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/looper/view/performance_pedal.dart';
import 'package:segno/theme/theme.dart';

/// The accepted ten-pedal performance Mixer, driven by the shared
/// Control owner.
/// Bars show gain settings; they never pretend to meter live audio.
class FootMixerView extends StatelessWidget {
  /// Creates the performance surface within the real Tracks hierarchy.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) =>
          FootMixerMonitorsCubit(repository: context.read<LooperRepository>()),
      child: const _FootMixerLive(),
    );
  }
}

class _FootMixerLive extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final monitors = context.watch<FootMixerMonitorsCubit>().state;
    return _FootMixerContent(monitors: monitors);
  }
}

class _FootMixerContent extends StatelessWidget {
  const new({required this.monitors});

  final Map<int, InputMonitor> monitors;

  @override
  Widget build(BuildContext context) {
    final control = context.read<ControlCubit>();
    final selection = context.select<ControlCubit, FootMixerSelection>(
      (cubit) => cubit.state.footMixer,
    );
    final projection = context.select<LooperBloc, FootMixerProjection>(
      (bloc) => projectFootMixer(bloc.state, selection, monitors: monitors),
    );
    final tracks = context.watch<TracksCubit>().state;
    final inputs = context.watch<InputsCubit>().state;
    final sources = context.select<LooperBloc, List<LiveSource>>(
      (bloc) => bloc.state.liveSources,
    );
    final l10n = context.l10n;
    final surface = context.surface;
    final isInput = projection.selection.domain == FootMixerDomain.inputs;
    final selected = projection.selected;
    String name(FootMixerChannel channel) => isInput
        ? l10n.inputName(inputs.names, channel.channel, sources: sources)
        : l10n.displayTrackName(
            tracks.nameOf(channel.channel),
            channel.channel,
          );
    String status(FootMixerChannel channel) {
      if (channel.muted) return l10n.readoutStateMuted;
      if (channel.monitorMode == MonitorMode.off) return l10n.footMixerHearOff;
      if (channel.monitorMode == MonitorMode.auto && !channel.live) {
        return l10n.footMixerAutoOff;
      }
      return '';
    }

    return DefaultTextStyle.merge(
      style: TextStyle(
        fontWeight: FontWeight.w400,
        fontFamily: SurfaceTheme.displayFont,
        color: surface.textPrimary,
      ),
      child: Column(
        key: const Key('foot_mixer_view'),
        children: [
          FootTopBar(
            exitKey: const Key('foot_mixer_exit'),
            onExit: () => control.setMode(InteractionMode.record),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(60, 24, 60, 24),
              child: FittedBox(
                child: SizedBox(
                  width: 1800,
                  height: 880,
                  child: Stack(
                    children: [
                      PositionedDirectional(
                        start: 40,
                        top: 16,
                        child: AppText(
                          l10n.footMixerTitle,
                          style: const TextStyle(fontSize: 40),
                        ),
                      ),
                      PositionedDirectional(
                        start: 940,
                        top: 140,
                        width: 540,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                for (final domain in FootMixerDomain.values)
                                  LoopChoiceButton(
                                    label: domain == FootMixerDomain.tracks
                                        ? l10n.signalSectionTracks
                                        : l10n.signalSectionInputs,
                                    selected:
                                        projection.selection.domain == domain,
                                    onTap: () =>
                                        control.selectFootMixerDomain(domain),
                                    width: 156,
                                    height: 72,
                                  ),
                              ],
                            ),
                            const SizedBox(height: 24),
                            AppText(
                              selected == null
                                  ? isInput
                                        ? l10n.footMixerEmptyInputs
                                        : l10n.footMixerEmptyTracks
                                  : name(selected),
                              style: const TextStyle(fontSize: 30),
                            ),
                            if (selected != null) ...[
                              const SizedBox(height: 12),
                              AppText(
                                isInput
                                    ? l10n.footMixerLiveVolume
                                    : l10n.footMixerPlaybackVolume,
                                style: TextStyle(
                                  fontSize: 20,
                                  color: surface.textSecondary,
                                ),
                              ),
                              const SizedBox(height: 18),
                              Row(
                                children: [
                                  AppText(
                                    l10n.footMixerPercent(
                                      (selected.gain * 100).round(),
                                    ),
                                    key: const Key('foot_mixer_selected_gain'),
                                    style: const TextStyle(
                                      fontSize: 48,
                                      fontFamily: SurfaceTheme.monoFont,
                                    ),
                                  ),
                                  const SizedBox(width: 24),
                                  Expanded(
                                    child: AppText(
                                      status(selected),
                                      style: TextStyle(
                                        fontSize: 20,
                                        color: surface.warning,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 18),
                              LinearProgressIndicator(
                                key: const Key('foot_mixer_gain_bar'),
                                value: (selected.gain / projection.maximumGain)
                                    .clamp(0, 1),
                                minHeight: 10,
                                color: selected.muted
                                    ? surface.textMuted
                                    : surface.textPrimary,
                                backgroundColor: surface.controlStrong,
                              ),
                              const SizedBox(height: 8),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  AppText(l10n.footMixerPercent(0)),
                                  AppText(
                                    l10n.footMixerPercent(
                                      (projection.maximumGain * 100).round(),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                      Positioned.fill(
                        child: FootPedalRows(
                          pedal: (button) => _FootMixerPedal(
                            button: button,
                            projection: projection,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FootMixerPedal extends StatelessWidget {
  const new({required this.button, required this.projection});

  final PedalButton button;
  final FootMixerProjection projection;

  @override
  Widget build(BuildContext context) {
    final control = context.read<ControlCubit>();
    final tracks = context.watch<TracksCubit>().state;
    final inputs = context.watch<InputsCubit>().state;
    final cursor = context.select<ControlCubit, int>(
      (cubit) => cubit.state.cursor,
    );
    final sources = context.select<LooperBloc, List<LiveSource>>(
      (bloc) => bloc.state.liveSources,
    );
    final l10n = context.l10n;
    final isInput = projection.selection.domain == FootMixerDomain.inputs;
    final selected = projection.selected;
    String name(FootMixerChannel channel) => isInput
        ? l10n.inputName(inputs.names, channel.channel, sources: sources)
        : l10n.displayTrackName(
            tracks.nameOf(channel.channel),
            channel.channel,
          );
    final first = projection.selection.page * 4 + 1;
    final last = (first + 3).clamp(0, projection.channelCount);
    // Inputs pages name what they hold: the jacks by number, the instruments
    // that follow them by kind (#1197).
    final lastJack = last.clamp(0, projection.jackCount);
    final pageLabel = projection.channelCount == 0
        ? l10n.footMixerEmptyInputs
        : !isInput
        ? l10n.footMixerTracksPage(first, last)
        : first > projection.jackCount
        ? l10n.footMixerInstrumentsPage
        : last > projection.jackCount
        ? first == lastJack
              ? l10n.footMixerInputInstrumentsPage(first)
              : l10n.footMixerInputsInstrumentsPage(first, lastJack)
        : first == last
        ? l10n.footMixerInputPage(first)
        : l10n.footMixerInputsPage(first, last);
    final role = FootMixerProjection.pedalRoles[button]!;
    final channel = role.slot == null ? null : projection.channels[role.slot!];
    // Whether this pedal's slot holds a channel of the inventory: positions,
    // not channel numbers, since an instrument's channel is its source.
    final inInventory =
        role.slot != null &&
        projection.selection.page * 4 + role.slot! < projection.channelCount;
    final title = switch (role.press) {
      FootMixerAction.recordPlay => l10n.actionRecordPlay,
      FootMixerAction.stop => l10n.actionStop,
      FootMixerAction.exit => l10n.actionModeExit,
      FootMixerAction.decrease => l10n.footMixerVolumeDown,
      FootMixerAction.increase => l10n.footMixerVolumeUp,
      FootMixerAction.nextPage => pageLabel,
      FootMixerAction.selectChannel => inInventory ? name(channel!) : '—',
      FootMixerAction.toggleMute ||
      FootMixerAction.reset ||
      FootMixerAction.switchDomain => '',
    };
    final hint = switch (role.hold) {
      FootMixerAction.reset =>
        selected != null &&
                (role.press == FootMixerAction.increase
                    ? !projection.canIncrease
                    : !projection.canDecrease)
            ? l10n.footMixerLimitReset
            : l10n.footMixerHoldReset,
      FootMixerAction.switchDomain =>
        isInput ? l10n.footMixerHoldTracks : l10n.footMixerHoldInputs,
      FootMixerAction.toggleMute when channel!.available =>
        channel.muted ? l10n.footMixerHoldUnmute : l10n.footMixerHoldMute,
      _ => '',
    };
    final detail = channel != null
        ? channel.available
              ? channel.muted
                    ? l10n.footMixerMutedLevel((channel.gain * 100).round())
                    : l10n.footMixerPercent((channel.gain * 100).round())
              : inInventory
              ? l10n.readoutStateEmpty
              : ''
        : switch (role.press) {
            FootMixerAction.recordPlay => l10n.displayTrackName(
              tracks.nameOf(cursor),
              cursor,
            ),
            FootMixerAction.stop => l10n.actionScopeAllTracks,
            _ => '',
          };
    final hold = context.select<ControlCubit, ({bool pending, Duration after})>(
      (cubit) => (
        pending: cubit.state.pendingHolds.contains(button),
        after: cubit.state.holdThreshold,
      ),
    );
    return PerformancePedal(
      keyPrefix: 'foot_mixer_pedal',
      button: button,
      holdPending: hold.pending,
      holdThreshold: hold.after,
      label: switch (button) {
        PedalButton.recPlay => '●+▶',
        PedalButton.stop => '■',
        PedalButton.undo => l10n.footMixerUndo,
        PedalButton.clear => l10n.footMixerClear,
        PedalButton.bank => l10n.footMixerBank,
        PedalButton.mode => l10n.footMixerMode,
        _ => '${role.slot! + 1}',
      },
      title: title,
      detail: detail,
      hint: hint,
      enabled:
          channel?.available ??
          (role.hold != FootMixerAction.reset || selected != null),
      selected:
          role.press == FootMixerAction.exit ||
          (channel != null && selected?.channel == channel.channel),
      onPressed: control.footMixerPressed,
      onReleased: control.footMixerReleased,
      onCancelled: control.footMixerCancelled,
      onActivate: () => control.activateFootMixerPedal(button),
      onHold: role.hold == null
          ? null
          : () => control.activateFootMixerPedal(button, hold: true),
    );
  }
}
