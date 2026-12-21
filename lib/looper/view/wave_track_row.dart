import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/track_waveform_cubit.dart';
import 'package:segno/looper/model/capture_count.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/live_playhead.dart';
import 'package:segno/looper/view/loop_count_words.dart';
import 'package:segno/looper/view/looper_meter_state.dart';
import 'package:segno/looper/view/slot_row.dart';
import 'package:segno/looper/view/track_capture_count.dart';
import 'package:segno/looper/view/track_column.dart'
    show PrimaryCrown, SlotFigure;
import 'package:segno/notices/notices.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/visualizer/widgets/waveform_view.dart';

/// One row of the Wave view: the track's number, crown and name with its
/// bar/layer/FX facts at the leading edge, and the track's own recorded
/// waveform — a continuous sample-derived shape with the bar ruler under it
/// and the playhead over it — filling the rest. An empty track shows the
/// bare baseline, never a borrowed shape.
///
/// The row is a tap target with the same by-mode action as a Track column's
/// meter, and the selection outline is the same white ring.
class WaveTrackRow extends StatelessWidget {
  /// Creates a [WaveTrackRow].
  const new({
    required this.track,
    required this.name,
    required this.selected,
    required this.mode,
    this.isPrimary = false,
    this.bars,
    this.beats,
    super.key,
  });

  /// The track this row renders. A live view, like `TrackColumn.track`.
  final Track track;

  /// The track's resolved display name.
  final String name;

  /// Whether this row is selected.
  final bool selected;

  /// The active system mode.
  final InteractionMode mode;

  /// Whether [track] wears the primary crown.
  final bool isPrimary;

  /// The track's length in bars, or `null` when nothing counts them.
  final int? bars;

  /// The track's length in whole beats when its bars are not whole (a Divide
  /// of a sole loop, #1168), else null.
  final int? beats;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final looper = Theme.of(context).extension<LooperTheme>()!;
    final surface = context.surface;
    final bloc = context.read<LooperBloc>();
    final meterState = looperMeterStateOf(track.state, muted: track.muted);
    final stateWord = switch (meterState) {
      LooperMeterState.empty => l10n.trackStateEmpty,
      LooperMeterState.recording => l10n.trackStateRecording,
      LooperMeterState.overdubbing => l10n.trackStateOverdubbing,
      LooperMeterState.playing => l10n.trackStatePlaying,
      LooperMeterState.stopped => l10n.trackStateStopped,
      LooperMeterState.muted => l10n.trackStateMuted,
    };
    final layers = track.layers;
    final barsCount = bars;
    final count = loopCountWords(l10n, bars: bars, beats: beats);
    final hasFx = track.effects.isNotEmpty;
    final meta = TextStyle(
      fontFamily: SurfaceTheme.displayFont,
      color: surface.textPrimary,
      fontSize: 22,
      height: 1,
    );
    final unit = TextStyle(
      fontFamily: SurfaceTheme.displayFont,
      color: surface.textTertiary,
      fontSize: 16,
      height: 1,
    );
    return FocusableTapTarget(
      key: Key('wave_row_${track.channel}'),
      semanticLabel: switch (mode) {
        InteractionMode.record => l10n.a11yTrackTile(name, stateWord),
        InteractionMode.mute => l10n.a11yTrackTileMute(name, stateWord),
        InteractionMode.fx ||
        InteractionMode.custom ||
        InteractionMode.mixer ||
        InteractionMode.fade ||
        InteractionMode.reverse ||
        InteractionMode.speed ||
        InteractionMode.peel ||
        InteractionMode.tuner => l10n.a11yTrackTileCustom(name, stateWord),
        InteractionMode.multiply ||
        InteractionMode.divide ||
        InteractionMode.sessions => l10n.a11yTrackTileCustom(name, stateWord),
      },
      selected: selected,
      borderRadius: 17,
      onTap: () {
        context.read<ControlCubit>().selectTrack(track.channel);
        switch (mode) {
          case InteractionMode.mute:
            bloc.add(LooperMuteToggled(track.channel));
          case InteractionMode.fx:
          case InteractionMode.record:
          case InteractionMode.mixer:
          case InteractionMode.fade:
          case InteractionMode.reverse:
          case InteractionMode.speed:
          case InteractionMode.peel:
          case InteractionMode.tuner:
          case InteractionMode.multiply:
          case InteractionMode.divide:
          case InteractionMode.sessions:
          case InteractionMode.custom:
            // Selection only — see the track column's own arm.
            break;
        }
      },
      onLongPress: () => bloc.add(LooperStopPressed(track.channel)),
      child: Container(
        decoration: BoxDecoration(
          color: looper.tileBackground,
          borderRadius: BorderRadius.circular(17),
          border: Border.all(
            color:
                trackNoticeRing(context, track.channel) ??
                (selected ? surface.onAccent : looper.tileBorder),
            width: 2,
          ),
        ),
        padding: const EdgeInsets.all(24),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final infoWidth = constraints.maxWidth.isFinite
                ? (constraints.maxWidth * 0.3).clamp(0.0, 360.0)
                : 360.0;
            return Row(
              children: [
                SizedBox(
                  // The pen's 360 info block; narrower desktop windows
                  // give it a third of the row instead.
                  width: infoWidth,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: SizedBox(
                      width: infoWidth,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 40,
                            child: AppText(
                              '${track.channel + 1}',
                              style: TextStyle(
                                fontFamily: SurfaceTheme.displayFont,
                                color: surface.textTertiary,
                                fontSize: 30,
                                fontWeight: FontWeight.w700,
                                height: 1.2,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    if (isPrimary) ...[
                                      Padding(
                                        padding: const EdgeInsets.only(top: 4),
                                        child: PrimaryCrown(
                                          key: Key(
                                            'wave_crown_${track.channel}',
                                          ),
                                          size: 26,
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                    ],
                                    Flexible(
                                      child: AppText(
                                        name,
                                        key: Key('wave_name_${track.channel}'),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontFamily: SurfaceTheme.displayFont,
                                          color: surface.textPrimary,
                                          fontSize: 28,
                                          fontWeight: FontWeight.w700,
                                          height: 1.2,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                Semantics(
                                  label: l10n.a11yStageTrackMeta(
                                    track.channel + 1,
                                    count.spoken,
                                    l10n.stageLayersFigure(layers),
                                  ),
                                  child: ExcludeSemantics(
                                    // Fixed slots (#1308): counts and the
                                    // FX marker never move each other.
                                    child: SlotRow(
                                      key: Key('wave_meta_${track.channel}'),
                                      minWidth: 260,
                                      spacing: 12,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.baseline,
                                      slots: [
                                        RowSlot(
                                          // A recording take counts as it
                                          // records (#1936).
                                          child:
                                              track.state ==
                                                  TrackState.recording
                                              ? TrackCaptureCount(
                                                  channel: track.channel,
                                                  figureStyle: meta,
                                                  unitStyle: unit,
                                                )
                                              : SlotFigure(
                                                  figure: count.figure,
                                                  unit: count.unit,
                                                  figureStyle: meta,
                                                  unitStyle: unit,
                                                ),
                                        ),
                                        RowSlot(
                                          child: SlotFigure(
                                            figure: '$layers',
                                            unit: l10n.stageLayersUnit(layers),
                                            figureStyle: meta,
                                            unitStyle: unit,
                                          ),
                                        ),
                                        RowSlot(
                                          width: 36,
                                          alignment:
                                              AlignmentDirectional.centerEnd,
                                          child: Opacity(
                                            opacity: hasFx ? 1 : 0,
                                            child: AppText(
                                              l10n.stageFxMarker,
                                              key: hasFx
                                                  ? Key(
                                                      'wave_fx_'
                                                      '${track.channel}',
                                                    )
                                                  : null,
                                              maxLines: 1,
                                              overflow: TextOverflow.clip,
                                              style: TextStyle(
                                                fontFamily:
                                                    SurfaceTheme.displayFont,
                                                color: track.chainEnabled
                                                    ? surface.textPrimary
                                                    : surface.textMuted,
                                                fontSize: 17,
                                                fontWeight: FontWeight.w700,
                                                letterSpacing: 1,
                                                height: 1,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                Container(
                  width: 1,
                  margin: const EdgeInsets.symmetric(horizontal: 24),
                  color: surface.line,
                ),
                Expanded(
                  // A message this track caused takes the waveform's place
                  // for as long as it is up (#1562).
                  child: TrackNotice(
                    channel: track.channel,
                    child: TrackWaveform(
                      channel: track.channel,
                      state: meterState,
                      hasContent: track.hasContent,
                      bars: barsCount ?? 0,
                      semanticLabel: l10n.a11ySelectedTrackWaveform(name),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// One track's own recorded waveform with its playhead — the leaf that
/// follows the moving position, like `TrackPeakMeter` follows the level.
///
/// The peaks come from [TrackWaveformCubit] on each rebuild; the repository
/// keeps one copy per track and re-reads the engine only while the shape can
/// still be changing (`LooperRepository.readTrackWaveform`), so a playhead
/// tick costs a lookup, not a copy across the engine boundary.
class TrackWaveform extends StatelessWidget {
  /// Creates a [TrackWaveform].
  const new({
    required this.channel,
    required this.state,
    required this.hasContent,
    this.bars = 0,
    this.semanticLabel,
    super.key,
  });

  /// The channel whose waveform and playhead this follows.
  final int channel;

  /// The state the stroke colour speaks for.
  final LooperMeterState state;

  /// Whether the track holds recorded audio; an empty track draws only the
  /// baseline.
  final bool hasContent;

  /// Whole bars across the loop, for the ruler.
  final int bars;

  /// Accessible name, see [WaveformView.semanticLabel].
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final recording = state == LooperMeterState.recording;
    // A recording take toward a target draws the target's bar ruler; its
    // own bars are not counted yet (#1936).
    final framesPerBar = recording
        ? context.select<LooperBloc, double?>(
            (bloc) =>
                bloc.state.transport.framesPerBar(bloc.state.status.sampleRate),
          )
        : null;
    return BlocProvider(
      create: (context) =>
          TrackWaveformCubit(repository: context.read<LooperRepository>()),
      child: LivePlayhead<(double, TakeCapture)>(
        key: ValueKey((channel, framesPerBar)),
        // The take's capture is part of the value: a recording take's shape
        // grows on every poll while its progress may stay 0 (a free take).
        select: (playhead) =>
            (playhead.track(channel), playhead.capture(channel)),
        builder: (context, value) {
          final (progress, capture) = value;
          final waveforms = context.read<TrackWaveformCubit>()
            ..read(channel, hasContent: hasContent);
          final ruler = recording
              ? captureCountOf(
                  capture,
                  framesPerBar: framesPerBar,
                  sampleRate: 1,
                ).ofBars
              : bars;
          return WaveformView(
            key: Key('wave_waveform_$channel'),
            samples: waveforms.samples,
            state: state,
            // A recording take is drawn as it arrives, with no playhead: its
            // progress shows on the count and the progress bar (#1936).
            progress: hasContent && !recording ? progress : 0,
            bars: hasContent ? ruler : 0,
            semanticLabel: semanticLabel,
          );
        },
      ),
    );
  }
}
