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
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/theme/theme.dart';

/// The Mixer foot mode on the stage (`STAGE / Mixer foot mode`): each column
/// shows its channel's gain, its track pedal selects it and a hold mutes it;
/// Undo and Clear move the selected channel's volume, and Bank pages and
/// switches between Tracks and Inputs. The bars show gain settings; they
/// never pretend to meter live audio.
class FootMixerView extends StatelessWidget {
  /// Creates a [FootMixerView].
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
    final control = context.read<ControlCubit>();
    final isInput = projection.selection.domain == FootMixerDomain.inputs;
    final selected = projection.selected;
    String name(int channel) => isInput
        ? l10n.inputName(inputs.names, channel, sources: sources)
        : l10n.displayTrackName(tracks.nameOf(channel), channel);
    final contacts = FootContacts(
      pressed: control.footMixerPressed,
      released: control.footMixerReleased,
      cancelled: control.footMixerCancelled,
      activate: control.activateFootMixerPedal,
    );
    const mode = InteractionMode.mixer;

    // Bank goes to the next page, and its hold to the other domain.
    final next = (projection.selection.page + 1) % projection.pageCount;
    final first = next * 4 + 1;
    final last = (first + 3).clamp(0, projection.channelCount);
    // Inputs pages name what they hold: the jacks by number, the instruments
    // that follow them by kind (#1197).
    final lastJack = last.clamp(0, projection.jackCount);
    final nextPage = !isInput
        ? l10n.footMixerTracksPage(first, last)
        : projection.channelCount == 0
        ? l10n.footMixerEmptyInputs
        : first > projection.jackCount
        ? l10n.footMixerInstrumentsPage
        : last > projection.jackCount
        ? first == lastJack
              ? l10n.footMixerInputInstrumentsPage(first)
              : l10n.footMixerInputsInstrumentsPage(first, lastJack)
        : first == last
        ? l10n.footMixerInputPage(first)
        : l10n.footMixerInputsPage(first, last);
    final reset = l10n.footMixerPercent(100);
    final selectedName = selected == null ? null : name(selected.channel);
    final strip = {
      PedalButton.undo: FootPedal(
        button: PedalButton.undo,
        press: selectedName == null
            ? l10n.footMixerVolumeDown
            : l10n.footVolumeDownOf(selectedName),
        hold: reset,
        enabled: selected != null,
      ),
      PedalButton.mode: FootPedal(
        button: PedalButton.mode,
        press: l10n.actionModeExit,
      ),
      PedalButton.clear: FootPedal(
        button: PedalButton.clear,
        press: selectedName == null
            ? l10n.footMixerVolumeUp
            : l10n.footVolumeUpOf(selectedName),
        hold: reset,
        enabled: selected != null,
      ),
      PedalButton.bank: FootPedal(
        button: PedalButton.bank,
        press: nextPage,
        hold: isInput ? l10n.signalSectionTracks : l10n.signalSectionInputs,
      ),
    };

    return FootStage(
      key: const Key('foot_mixer_view'),
      body: FootColumns(
        children: [
          for (final (slot, channel) in projection.channels.indexed)
            _MixerColumn(
              key: ValueKey((projection.selection.domain, slot)),
              slot: slot,
              channel: channel,
              projection: projection,
              name: channel.available || isInput && channel.channel >= 0
                  ? name(channel.channel)
                  : '',
              contacts: contacts,
            ),
        ],
      ),
      strip: FootStrip(pedals: strip, mode: mode, contacts: contacts),
    );
  }
}

/// One Mixer column: the channel's gain over a bar to the domain's ceiling,
/// with the 100% line.
class _MixerColumn extends StatelessWidget {
  const new({
    required this.slot,
    required this.channel,
    required this.projection,
    required this.name,
    required this.contacts,
    super.key,
  });

  final int slot;
  final FootMixerChannel channel;
  final FootMixerProjection projection;
  final String name;
  final FootContacts contacts;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final isInput = projection.selection.domain == FootMixerDomain.inputs;
    final selected =
        channel.available && projection.selected?.channel == channel.channel;
    final button = PedalButton.values[PedalButton.track1.index + slot];
    final pedal = channel.available
        ? FootPedal(
            button: button,
            press: selected ? l10n.footSelected : l10n.footSelect,
            hold: channel.muted
                ? l10n.footUnmuteTrack(name)
                : l10n.footMuteTrack(name),
          )
        : FootPedal(
            button: button,
            press: '',
            kind: FootPedalKind.inert,
            enabled: false,
          );
    final sub = [
      if (channel.muted) l10n.readoutStateMuted,
      if (!channel.muted && channel.monitorMode == MonitorMode.off)
        l10n.footMixerHearOff,
      if (!channel.muted &&
          channel.monitorMode == MonitorMode.auto &&
          !channel.live)
        l10n.footMixerAutoOff,
      if (selected && isInput) l10n.footMixerLiveVolume,
      if (selected && !isInput) l10n.footMixerPlaybackVolume,
    ].join(' · ');
    final channelNumber = channel.channel < 0 ? slot : channel.channel;
    return FootColumn(
      channel: isInput ? slot : channelNumber,
      inputName: isInput ? name : null,
      mode: InteractionMode.mixer,
      pedal: pedal,
      contacts: contacts,
      selected: selected,
      body: channel.available
          ? _GainBody(
              percent: (channel.gain * 100).round(),
              fill: (channel.gain / projection.maximumGain).clamp(0.0, 1.0),
              unity: 1 / projection.maximumGain,
              muted: channel.muted,
              selected: selected,
              sub: sub,
            )
          : const SizedBox.shrink(),
    );
  }
}

class _GainBody extends StatelessWidget {
  const new({
    required this.percent,
    required this.fill,
    required this.unity,
    required this.muted,
    required this.selected,
    required this.sub,
  });

  final int percent;
  final double fill;
  final double unity;
  final bool muted;
  final bool selected;
  final String sub;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final barColour = selected
        ? StagePalette.ink.withValues(alpha: 0.9)
        : muted
        ? StagePalette.segmentMuted
        : StagePalette.segmentGrey;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            AppText(
              l10n.footMixerPercent(percent),
              key: const Key('foot_mixer_gain'),
              style: TextStyle(
                fontSize: 48,
                height: 1,
                fontWeight: FontWeight.w600,
                letterSpacing: -1,
                color: muted ? StagePalette.dim : StagePalette.ink,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            if (sub.isNotEmpty)
              AppText(
                sub,
                style: const TextStyle(
                  fontSize: 22,
                  height: 1.35,
                  color: StagePalette.dim,
                ),
              ),
          ],
        ),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: ColoredBox(
              color: StagePalette.well,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final h = constraints.maxHeight;
                  return Stack(
                    children: [
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: h * fill,
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 120),
                          color: barColour,
                        ),
                      ),
                      if (unity < 1) ...[
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: h * unity,
                          height: 2,
                          child: const ColoredBox(color: StagePalette.faint),
                        ),
                        Positioned(
                          right: 12,
                          bottom: h * unity + 6,
                          child: AppText(
                            l10n.footMixerPercent(100),
                            style: const TextStyle(
                              fontSize: 16,
                              color: StagePalette.dim,
                            ),
                          ),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }
}
