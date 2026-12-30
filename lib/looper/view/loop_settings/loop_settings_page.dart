import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/loop_settings_feedback_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/record_options_cubit.dart';
import 'package:segno/looper/cubit/timing_track_cubit.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/record_options_view_state.dart';
import 'package:segno/looper/model/tempo_lock.dart';
import 'package:segno/looper/model/tempo_step.dart';
import 'package:segno/looper/view/loop_settings/loop_block_layout.dart';
import 'package:segno/looper/view/loop_settings/loop_mode_block.dart';
import 'package:segno/looper/view/loop_settings/loop_playback_blocks.dart';
import 'package:segno/looper/view/loop_settings/loop_recording_blocks.dart';
import 'package:segno/looper/view/loop_settings/loop_tempo_blocks.dart';
import 'package:segno/looper/view/loop_settings/loop_timing_blocks.dart';
import 'package:segno/looper/view/loop_settings/loop_track_names.dart';
import 'package:segno/looper/view/loop_settings/loop_transport_blocks.dart';
import 'package:segno/looper/view/looper_mode_change.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// Where on the Loop page the encoder starts. The stage asks for the mode
/// or the tempo; every part is on the page's first screen.
enum LoopSettingsTab {
  /// The current mode's card.
  mode,

  /// Tap tempo, or the current mode's card while the tempo is locked.
  tempo,

  /// How takes start and end (the page's first stop).
  recording,

  /// How loops play (the page's first stop).
  playback,
}

/// Setup > Loop, the SetupLoop board: one page of blocks, Loop mode across
/// the top and three rows of three under it. The settings the board does not
/// draw follow it in the same blocks, a scroll down: the tempo slider, ÷2,
/// ×2 and Clear tempo, the record timings shorter than a bar, Follow tempo
/// and Pitch, Quantize, Each track, which opens one track's own settings on
/// this route, and Auto loop detection (the SetupLoopDetect board).
///
/// Every choice applies as it is made; nothing waits for a Save. A mode
/// that cannot switch at once asks in the Loop mode sheet.
class LoopSettingsPage extends StatefulWidget {
  /// Creates a [LoopSettingsPage] with the encoder on [initial].
  const new({this.initial = LoopSettingsTab.mode, super.key});

  /// Where the encoder starts.
  final LoopSettingsTab initial;

  @override
  State<LoopSettingsPage> createState() => _LoopSettingsPageState();
}

class _LoopSettingsPageState extends State<LoopSettingsPage> {
  /// The tempo steps, shared by the blocks that change the tempo.
  final _tempoSteps = TempoSteps();

  /// Kept so [dispose] can drop a held switch after `context` is unsafe.
  late final RecordOptionsCubit _record = context.read<RecordOptionsCubit>();

  /// The track whose own settings are shown, or null for the page itself.
  int? _track;

  /// The last Set length for each scope, kept for the visit.
  final Map<int?, int> _lastBars = {null: 4};

  /// Whether the Loop mode sheet is up.
  bool _modeSheet = false;

  @override
  void initState() {
    super.initState();
    _record
      ..dismissLooperModeChoice()
      ..measureLooperModes();
  }

  @override
  void dispose() {
    // A switch waiting for a take to end is the page's question: it does
    // not land after the player has left.
    _record.dismissLooperModeChoice();
    super.dispose();
  }

  void _back() {
    if (_track != null) {
      setState(() => _track = null);
    } else {
      Navigator.of(context).maybePop();
    }
  }

  /// Opens the Loop mode sheet while a picked mode waits for an answer, and
  /// closes it once the question is gone (answered, or the mode switched).
  void _followModeChoice(BuildContext context, RecordOptionsViewState state) {
    final choice = state.modeChoice;
    final current = context.read<LooperBloc>().state.transport.looperMode;
    final asking = choice != null && choice.mode != current;
    if (asking && !_modeSheet) {
      unawaited(_askMode(context));
    } else if (!asking && _modeSheet) {
      _modeSheet = false;
      Navigator.of(context).pop();
    }
  }

  Future<void> _askMode(BuildContext context) async {
    _modeSheet = true;
    final looper = context.read<LooperBloc>();
    final tracks = context.read<TracksCubit>();
    await showSetupSheet<void>(
      context,
      builder: (_) => MultiBlocProvider(
        providers: [
          BlocProvider.value(value: _record),
          BlocProvider.value(value: looper),
          BlocProvider.value(value: tracks),
        ],
        child: const LoopModeSheet(),
      ),
    );
    if (!_modeSheet) return;
    // Closed by a tap outside or Escape: the current mode stays.
    _modeSheet = false;
    if (_record.state.modeChoice != null) _record.dismissLooperModeChoice();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final track = _track;
    final count = context.select<LooperBloc, int>(
      (bloc) => bloc.state.tracks.length,
    );
    final title = track == null
        ? l10n.setupLoopTitle
        : trackDisplayNames(context, count)[track];
    return MultiBlocProvider(
      providers: [
        BlocProvider(
          create: (context) => LoopSettingsFeedbackCubit(
            repository: context.read<LooperRepository>(),
          ),
        ),
        BlocProvider(
          create: (context) =>
              TimingTrackCubit(repository: context.read<LooperRepository>())
                ..measure(context.read<LooperBloc>().state),
        ),
      ],
      child: MultiBlocListener(
        listeners: [
          BlocListener<LoopSettingsFeedbackCubit, LoopSettingsFeedback>(
            listenWhen: (previous, current) =>
                previous.refused != current.refused,
            listener: (context, _) => context.read<NoticesCubit>().show(
              Notice(
                id: AppNoticeId.loopSettings,
                tone: NoticeTone.warning,
                title: (l10n) => l10n.loopSettingsRefused,
                body: (l10n) => l10n.loopSettingsRefusedBody,
              ),
            ),
          ),
          // The reasons change when a take starts or ends, a queued action
          // lands, a length moves or the mode or the primary track changes,
          // so the gates are measured again on the state the gate reads. A
          // switch the sheet holds for a take's end goes through on the
          // same measure.
          BlocListener<LooperBloc, LooperState>(
            listenWhen: (before, after) =>
                loopModeGateSignature(before) != loopModeGateSignature(after),
            listener: (context, state) {
              context.read<RecordOptionsCubit>().measureLooperModes();
              context.read<TimingTrackCubit>().measure(state);
            },
          ),
          // The gate also reads queued while a command waits for the audio
          // thread, which no part of the signature shows when it lands.
          BlocListener<LooperBloc, LooperState>(
            listener: (context, state) {
              final timing = context.read<TimingTrackCubit>();
              if (timing.state.gates.containsValue(LooperModeGate.queued)) {
                timing.measure(state);
              }
            },
          ),
          BlocListener<TimingTrackCubit, TimingTrackState>(
            listenWhen: (before, after) => before.refused != after.refused,
            listener: (context, _) => context.read<NoticesCubit>().show(
              Notice(
                id: AppNoticeId.loopSettings,
                tone: NoticeTone.warning,
                title: (l10n) => l10n.loopSettingsRefused,
              ),
            ),
          ),
          BlocListener<RecordOptionsCubit, RecordOptionsViewState>(
            listenWhen: (before, after) =>
                before.modeChoice != after.modeChoice,
            listener: _followModeChoice,
          ),
        ],
        child: LooperModeRequests(
          child: SetupFrame(
            title: title,
            onLeading: _back,
            trailing: const _LockLine(),
            body: track == null
                ? _LoopBoard(
                    initial: widget.initial,
                    tempoSteps: _tempoSteps,
                    lastBars: _lastBars,
                    onTrack: (track) => setState(() => _track = track),
                  )
                : _TrackBoard(
                    key: ValueKey(track),
                    track: track,
                    lastBars: _lastBars,
                    onTrack: (track) => setState(() => _track = track),
                  ),
          ),
        ),
      ),
    );
  }
}

/// The band's line while a take locks how takes start and end.
class _LockLine extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    if (!watchLoopRecordingLocked(context)) return const SizedBox.shrink();
    return Text(
      context.l10n.loopRecordingLocked,
      key: const Key('loop_recording_locked'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: SetupText.rowValue(context)
          .copyWith(color: context.setupPalette.amber),
    );
  }
}

/// The page's blocks: the board's grid on the first screen, then the rows
/// the board does not draw.
class _LoopBoard extends StatelessWidget {
  const new({
    required this.initial,
    required this.tempoSteps,
    required this.lastBars,
    required this.onTrack,
  });

  final LoopSettingsTab initial;
  final TempoSteps tempoSteps;
  final Map<int?, int> lastBars;
  final ValueChanged<int> onTrack;

  @override
  Widget build(BuildContext context) {
    final followsTiming = context.select<LooperBloc, bool>(
      (bloc) => offersTimingSource(bloc.state.transport),
    );
    final band = context.select<LooperBloc, bool>(
      (bloc) => bloc.state.transport.looperMode == LooperMode.band,
    );
    // Tap tempo takes no focus while the tempo is locked: the encoder starts
    // on the loop mode above it.
    final locked = context.select<LooperBloc, bool>(
      (bloc) => tempoLocked(bloc.state),
    );
    final onTempo = initial == LoopSettingsTab.tempo && !locked;
    final onMode =
        initial == LoopSettingsTab.mode ||
        (initial == LoopSettingsTab.tempo && locked);
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // The board: Loop mode, then three rows of three sharing the
            // screen's height.
            SizedBox(
              height: constraints.maxHeight,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  LoopModeBlock(autofocus: onMode),
                  const SizedBox(height: kLoopBlockGap),
                  Expanded(
                    child: LoopBlockRow(
                      children: [
                        LoopBlockSpan(
                          child: LoopTempoBlock(
                            steps: tempoSteps,
                            autofocus: onTempo,
                          ),
                        ),
                        const LoopBlockSpan(child: LoopClickBlock()),
                        const LoopBlockSpan(child: LoopCountInBlock()),
                      ],
                    ),
                  ),
                  const SizedBox(height: kLoopBlockGap),
                  const Expanded(
                    child: LoopBlockRow(
                      children: [
                        LoopBlockSpan(child: LoopTakesBlock()),
                        LoopBlockSpan(child: LoopStartsBlock()),
                        LoopBlockSpan(child: LoopSecondPressBlock()),
                      ],
                    ),
                  ),
                  const SizedBox(height: kLoopBlockGap),
                  Expanded(
                    child: LoopBlockRow(
                      children: [
                        LoopBlockSpan(
                          child: LoopLengthBlock(lastBars: lastBars),
                        ),
                        const LoopBlockSpan(child: LoopPlaysBlock()),
                        const LoopBlockSpan(child: LoopLayersBlock()),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            // What the board does not draw, in the same blocks.
            const SizedBox(height: kLoopBlockGap),
            const SizedBox(
              height: kLoopBlockRowHeight,
              child: LoopBlockRow(
                children: [
                  LoopBlockSpan(child: LoopTrackStartBlock()),
                  LoopBlockSpan(child: LoopTrackStopBlock()),
                  LoopBlockSpan(child: LoopStopInTracksBlock()),
                ],
              ),
            ),
            if (band) ...[
              const SizedBox(height: kLoopBlockGap),
              const SizedBox(
                height: kLoopBlockRowHeight,
                child: LoopBlockRow(
                  children: [
                    LoopBlockSpan(span: 3, child: LoopRhythmTracksBlock()),
                  ],
                ),
              ),
            ],
            if (followsTiming) ...[
              const SizedBox(height: kLoopBlockGap),
              const SizedBox(
                height: kLoopBlockRowHeight,
                child: LoopBlockRow(
                  children: [
                    LoopBlockSpan(span: 3, child: LoopTimingSourceBlock()),
                  ],
                ),
              ),
            ],
            const SizedBox(height: kLoopBlockGap),
            SizedBox(
              height: kLoopBlockRowHeight,
              child: LoopBlockRow(
                children: [
                  LoopBlockSpan(
                    span: 2,
                    child: LoopTempoMoveBlock(steps: tempoSteps),
                  ),
                  LoopBlockSpan(child: LoopTempoToolsBlock(steps: tempoSteps)),
                ],
              ),
            ),
            const SizedBox(height: kLoopBlockGap),
            const SizedBox(
              height: kLoopBlockRowHeight,
              child: LoopBlockRow(
                children: [
                  LoopBlockSpan(child: LoopTakesNoteBlock()),
                  LoopBlockSpan(child: LoopFollowBlock()),
                  LoopBlockSpan(child: LoopPitchBlock()),
                ],
              ),
            ),
            const SizedBox(height: kLoopBlockGap),
            const SizedBox(
              height: kLoopBlockRowHeight,
              child: LoopBlockRow(
                children: [LoopBlockSpan(span: 3, child: LoopQuantizeBlock())],
              ),
            ),
            const SizedBox(height: kLoopBlockGap),
            // Two lines of help and two in a track's button: the row grows
            // with them at the Large text size, and is the board's at the
            // normal one.
            SizedBox(
              height:
                  kLoopBlockRowHeight +
                  4 *
                      (MediaQuery.textScalerOf(context)
                              .scale(SetupText.help(context).fontSize!) -
                          SetupText.help(context).fontSize!),
              child: LoopBlockRow(
                children: [
                  LoopBlockSpan(
                    span: 2,
                    child: LoopTracksBlock(onOpen: onTrack),
                  ),
                  const LoopBlockSpan(child: LoopDetectionBlock()),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One track's own settings: the scoped blocks, each saying whether it is
/// the default or the track's own with Use default, and the track choice to
/// move to another track.
class _TrackBoard extends StatelessWidget {
  const new({
    required this.track,
    required this.lastBars,
    required this.onTrack,
    super.key,
  });

  final int track;
  final Map<int?, int> lastBars;
  final ValueChanged<int> onTrack;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(
        child: LoopBlockRow(
          children: [
            LoopBlockSpan(
              child: LoopLengthBlock(track: track, lastBars: lastBars),
            ),
            LoopBlockSpan(child: LoopTakesBlock(track: track)),
            LoopBlockSpan(child: LoopTakesNoteBlock(track: track)),
          ],
        ),
      ),
      const SizedBox(height: kLoopBlockGap),
      Expanded(
        child: LoopBlockRow(
          children: [
            LoopBlockSpan(child: LoopPlaysBlock(track: track)),
            LoopBlockSpan(child: LoopLayersBlock(track: track)),
            LoopBlockSpan(child: LoopFollowBlock(track: track)),
          ],
        ),
      ),
      const SizedBox(height: kLoopBlockGap),
      Expanded(
        child: LoopBlockRow(
          children: [
            LoopBlockSpan(child: LoopPitchBlock(track: track)),
            LoopBlockSpan(span: 2, child: LoopQuantizeBlock(track: track)),
          ],
        ),
      ),
      const SizedBox(height: kLoopBlockGap),
      SizedBox(
        height: 160,
        child: LoopBlockRow(
          children: [
            LoopBlockSpan(
              span: 3,
              child: LoopTrackPickBlock(track: track, onTrack: onTrack),
            ),
          ],
        ),
      ),
    ],
  );
}
