import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/hold_to_repeat.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/loop_settings_feedback_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/record_options_cubit.dart';
import 'package:segno/looper/cubit/record_timing_cubit.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/model/record_options_view_state.dart';
import 'package:segno/looper/view/loop_settings/loop_block_layout.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_labels.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// The most bars a set length can hold (the engine's 1..64).
const int kMaxLengthPresetBars = 64;

/// Whether a take in progress locks how takes start and end: whichever
/// owner reports the capture first.
bool watchLoopRecordingLocked(BuildContext context) {
  final capturing = context.select<LooperBloc, bool>(
    (bloc) => bloc.state.tracks.any((track) => track.isCapturing),
  );
  final length = context.select<RecordOptionsCubit, bool>(
    (cubit) => cubit.state.options.recordLengthCaptureLocked,
  );
  final timing = context.select<RecordTimingCubit, bool>(
    (cubit) => cubit.state.captureLocked,
  );
  return capturing || length || timing;
}

/// The record timings the board draws in New takes start.
const List<RecordTiming> _boardTimings = [
  RecordTiming.immediately,
  RecordTiming.bar,
  RecordTiming.loopStart,
];

/// The shorter steps a new take can wait for, under the board's three.
const List<RecordTiming> _noteTimings = [
  RecordTiming.half,
  RecordTiming.quarter,
  RecordTiming.eighth,
  RecordTiming.sixteenth,
];

/// The record timing shown for a track (null for the defaults), whether the
/// track keeps its own, and what writes one.
typedef _Timing = ({RecordTiming? timing, bool custom, bool enabled});

_Timing _watchTiming(BuildContext context, int? track) {
  final state = context.watch<RecordTimingCubit>().state;
  final locked = watchLoopRecordingLocked(context);
  return (
    timing: state.recordTimingReady
        ? state.trackOverrides[track] ?? state.defaultTiming
        : null,
    custom: track != null && state.trackOverrides.containsKey(track),
    enabled: state.recordTimingReady && !locked,
  );
}

void _setTiming(BuildContext context, int? track, RecordTiming? timing) {
  final owner = context.read<RecordTimingCubit>();
  if (!owner.state.recordTimingReady || owner.state.captureLocked) return;
  if (track == null) {
    unawaited(owner.setTiming(timing!));
  } else {
    unawaited(owner.setTrackTiming(channel: track, timing: timing));
  }
}

/// New takes start: At once, Next bar or Loop end, each with the board's
/// picture of where the take starts. For a [track] the head says whether it
/// is the default and offers Use default.
class LoopTakesBlock extends StatelessWidget {
  /// Creates a [LoopTakesBlock] for [track], or the defaults.
  const new({this.track, super.key});

  /// The track's channel, or null for the defaults.
  final int? track;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final timing = _watchTiming(context, track);
    return SetupBlock(
      title: l10n.setupLoopTakesTitle,
      explain: l10n.explainTakes,
      help: timing.timing == null
          ? l10n.recordTimingUnavailable
          : loopScopeHelp(l10n, track: track, custom: timing.custom),
      headRight: timing.custom && timing.enabled
          ? LoopUseDefaultButton(
              key: const Key('loop_timing_use_default'),
              onTap: () => _setTiming(context, track, null),
            )
          : null,
      children: [
        LoopBlockFoot(
          child: SetupChoice<RecordTiming>(
            values: _boardTimings,
            selected: timing.timing,
            label: (value) => switch (value) {
              RecordTiming.immediately => l10n.setupLoopTakesAtOnce,
              RecordTiming.bar => l10n.setupLoopTakesNextBar,
              _ => l10n.setupLoopTakesLoopEnd,
            },
            picture: (value, {required selected}) => _TakeStartPicture(
              at: switch (value) {
                RecordTiming.immediately => 45,
                RecordTiming.bar => 67,
                _ => 98,
              },
            ),
            keyOf: (value) => Key('loop_timing_${value.name}'),
            onChanged: timing.enabled
                ? (value) => _setTiming(context, track, value)
                : null,
          ),
        ),
      ],
    );
  }
}

/// Or on the next note (no place on the board): the record timings shorter
/// than a bar, under New takes start. Choosing one leaves none of the
/// board's three chosen.
class LoopTakesNoteBlock extends StatelessWidget {
  /// Creates a [LoopTakesNoteBlock] for [track], or the defaults.
  const new({this.track, super.key});

  /// The track's channel, or null for the defaults.
  final int? track;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final timing = _watchTiming(context, track);
    final labels = recordTimingLabels(l10n);
    return SetupBlock(
      title: l10n.setupLoopTakesNoteTitle,
      children: [
        LoopBlockFoot(
          child: SetupChoice<RecordTiming>(
            values: _noteTimings,
            selected: timing.timing,
            size: 19,
            underTick: true,
            label: (value) => labels[value]!,
            keyOf: (value) => Key('loop_timing_${value.name}'),
            onChanged: timing.enabled
                ? (value) => _setTiming(context, track, value)
                : null,
          ),
        ),
      ],
    );
  }
}

/// The board's picture of where a take starts: a bar's ticks, the play
/// line, and the take in red from [at] to the end, 100 by 32.
class _TakeStartPicture extends StatelessWidget {
  const new({required this.at});

  /// Where the take starts, 0 to 100.
  final double at;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 100,
    height: 32,
    child: CustomPaint(
      painter: _TakeStartPainter(at: at, setupPalette: context.setupPalette),
    ),
  );
}

class _TakeStartPainter extends CustomPainter {
  const new({required this.at, required this.setupPalette});

  final SetupPalette setupPalette;

  final double at;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(0, 22, 100, 3),
        const Radius.circular(1.5),
      ),
      Paint()..color = setupPalette.trackFill,
    );
    final tick = Paint()..color = setupPalette.muted;
    for (final x in const [1.0, 34.0, 67.0, 98.0]) {
      canvas.drawRect(Rect.fromLTWH(x - 1, 14, 2, 16), tick);
    }
    canvas
      ..drawRect(
        const Rect.fromLTWH(44, 4, 3, 26),
        Paint()..color = setupPalette.ink,
      )
      ..drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(at, 18, 100 - at, 11),
          const Radius.circular(3),
        ),
        Paint()..color = setupPalette.red.withValues(alpha: 0.85),
      );
  }

  @override
  bool shouldRepaint(_TakeStartPainter oldDelegate) =>
      oldDelegate.at != at || oldDelegate.setupPalette != setupPalette;
}

/// Recording starts on: the pedal press, or the first sound after the track
/// is armed.
class LoopStartsBlock extends StatelessWidget {
  /// Creates a [LoopStartsBlock].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tempo = context.watch<TempoCubit>().state;
    final snapshot = tempo.recordStartSnapshot;
    final confirmed = tempo.confirmedRecordStart;
    final locked = watchLoopRecordingLocked(context);
    final enabled = (snapshot?.canEdit ?? false) && !locked;
    return SetupBlock(
      title: l10n.setupLoopStartsTitle,
      explain: l10n.explainStarts,
      help: snapshot == null || confirmed == null
          ? l10n.recordStartUnavailable
          : null,
      children: [
        LoopBlockFoot(
          child: SetupChoice<bool>(
            values: const [false, true],
            selected: confirmed?.soundStart,
            label: (sound) =>
                sound ? l10n.setupLoopStartsSound : l10n.setupLoopStartsPedal,
            keyOf: (sound) =>
                Key(sound ? 'loop_recording_sound' : 'loop_recording_pedal'),
            onChanged: enabled
                ? (sound) => unawaited(
                    context.read<TempoCubit>().setSoundStart(enabled: sound),
                  )
                : null,
          ),
        ),
      ],
    );
  }
}

/// Second Rec/Play press: during the first recording it plays the loop, or
/// goes straight on to overdub.
class LoopSecondPressBlock extends StatelessWidget {
  /// Creates a [LoopSecondPressBlock].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final overdub = context.select<RecordOptionsCubit, bool>(
      (cubit) => cubit.state.options.recDub,
    );
    final locked = watchLoopRecordingLocked(context);
    return SetupBlock(
      title: l10n.setupLoopSecondTitle,
      explain: l10n.explainSecondPress,
      children: [
        LoopBlockFoot(
          child: SetupChoice<bool>(
            values: const [false, true],
            selected: overdub,
            label: (overdub) => overdub
                ? l10n.setupLoopSecondOverdubs
                : l10n.setupLoopSecondPlays,
            keyOf: (overdub) =>
                Key(overdub ? 'loop_recording_overdub' : 'loop_recording_play'),
            onChanged: locked
                ? null
                : (overdub) => unawaited(
                    context.read<RecordOptionsCubit>().setRecDub(
                      value: overdub,
                    ),
                  ),
          ),
        ),
      ],
    );
  }
}

/// Auto loop detection (the SetupLoopDetect board): whether a first loop
/// stopped early or late is trimmed to its beat. A set First loop
/// length ends the recording by itself, so there is nothing to choose while
/// every track has one.
class LoopDetectionBlock extends StatelessWidget {
  /// Creates a [LoopDetectionBlock].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (on, set) = context.select<RecordOptionsCubit, (bool, bool)>((cubit) {
      final options = cubit.state.options;
      return (options.autoLoopDetection, !options.firstLoopCanBeAuto);
    });
    final locked = watchLoopRecordingLocked(context);
    return SetupBlock(
      title: l10n.setupLoopDetectionTitle,
      help: set ? l10n.setupLoopDetectionHelpSet : l10n.setupLoopDetectionHelp,
      children: [
        LoopBlockFoot(
          child: SetupChoice<bool>(
            values: const [true, false],
            selected: on,
            label: (on) => on ? l10n.toggleOn : l10n.toggleOff,
            keyOf: (on) => Key(on ? 'loop_detection_on' : 'loop_detection_off'),
            onChanged: set || locked
                ? null
                : (on) => unawaited(
                    context.read<RecordOptionsCubit>().setAutoLoopDetection(
                      value: on,
                    ),
                  ),
          ),
        ),
      ],
    );
  }
}

/// How a first loop with a set length ends.
enum _SetLengthEnds {
  /// After its bars.
  byItself,

  /// By a press, for want of a tempo.
  needsTempo,

  /// By a press, for want of the click.
  needsClick,

  /// By a press: loops do not follow the tempo in this session.
  byPress,
}

/// Watches what the engine asks before it ends a first loop at its set
/// length: loops that follow the tempo, a tempo, and the click not Off.
_SetLengthEnds _watchSetLengthEnds(BuildContext context) {
  final (follows, timed) = context.select<LooperBloc, (bool, bool)>((bloc) {
    final transport = bloc.state.transport;
    return (transport.syncTempo, transport.tempoSource != TempoSource.none);
  });
  final click = context.select<TempoCubit, ClickMode?>(
    (cubit) => cubit.state.confirmedClickMode,
  );
  if (!follows) return _SetLengthEnds.byPress;
  if (!timed) return _SetLengthEnds.needsTempo;
  return click == null || click == ClickMode.off
      ? _SetLengthEnds.needsClick
      : _SetLengthEnds.byItself;
}

/// First loop length: Auto, or Set with the bars stepper. The help says what
/// the choice does, or that the engine refused the last one. For a [track]
/// in Multi the length is the shared default, shown and not editable.
///
/// A bar count the player asks for shows at once and stays until the
/// engine's answer arrives: kept when applied, back to the saved count with
/// the reason when refused.
class LoopLengthBlock extends StatefulWidget {
  /// Creates a [LoopLengthBlock] for [track], or the defaults.
  const new({required this.lastBars, this.track, super.key});

  /// The track's channel, or null for the defaults.
  final int? track;

  /// The last Set count for each scope (null for the defaults), so Set after
  /// Auto comes back to it. The page keeps it for the visit.
  final Map<int?, int> lastBars;

  @override
  State<LoopLengthBlock> createState() => _LoopLengthBlockState();
}

class _LoopLengthBlockState extends State<LoopLengthBlock> {
  /// A requested count stays shown until the confirmed value catches up.
  int? _candidateBars;
  int? _lengthAttemptId;
  int? _confirmedBarsAtAttempt;
  bool _candidateRefused = false;
  bool _candidateCapacityFailure = false;
  int? _sessionRevision;

  void _discardCandidate() {
    _candidateBars = null;
    _lengthAttemptId = null;
    _confirmedBarsAtAttempt = null;
    _candidateRefused = false;
    _candidateCapacityFailure = false;
  }

  int _confirmedBars() {
    final record = context.read<RecordOptionsCubit>().state.options;
    final scope = widget.track;
    if (scope == null || record.recordLengthMode == LooperMode.multi) {
      return record.defaultLengthBars;
    }
    return record.trackLengthPresetOverrides[scope] ?? record.defaultLengthBars;
  }

  void _setBars(int? bars) {
    final scope = widget.track;
    final record = context.read<RecordOptionsCubit>();
    if (!record.state.options.recordLengthReady ||
        record.state.options.recordLengthCaptureLocked ||
        (scope != null &&
            record.state.options.recordLengthMode == LooperMode.multi)) {
      return;
    }
    if (bars == null || bars == 0) {
      setState(_discardCandidate);
    } else {
      setState(() {
        _candidateBars = bars;
        _confirmedBarsAtAttempt = _confirmedBars();
        _candidateRefused = false;
        _candidateCapacityFailure = false;
      });
    }
    final command = scope == null
        ? record.setDefaultLengthBars(bars ?? 0)
        : record.setTrackRecordLength(channel: scope, bars: bars);
    _lengthAttemptId = record.state.lengthAttempt?.id;
    unawaited(command);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final capturing = context.select<LooperBloc, bool>(
      (bloc) => bloc.state.tracks.any((track) => track.isCapturing),
    );
    final view = context.watch<RecordOptionsCubit>().state;
    final record = view.options;
    final sessionRevision = context.select<LoopSettingsFeedbackCubit, int>(
      (cubit) => cubit.state.sessionRevision,
    );
    final locked = watchLoopRecordingLocked(context);
    final scope = widget.track;
    final defaultBars = record.defaultLengthBars;
    final shared = scope != null && record.recordLengthMode == LooperMode.multi;
    final custom =
        scope != null &&
        !shared &&
        record.trackLengthPresetOverrides[scope] != null;
    final bars = shared || scope == null
        ? defaultBars
        : record.trackLengthPresetOverrides[scope] ?? defaultBars;
    if (_sessionRevision != null && _sessionRevision != sessionRevision) {
      _discardCandidate();
    }
    _sessionRevision = sessionRevision;
    // While the last request waits for its answer, a change of the saved
    // count is an earlier step of the same hold landing.
    final pending =
        view.lengthAttempt?.id == _lengthAttemptId &&
        view.lengthAttempt?.phase == LengthEditPhase.pending;
    if (capturing ||
        shared ||
        (_candidateBars != null &&
            (bars == _candidateBars ||
                (!pending && bars != _confirmedBarsAtAttempt)))) {
      _discardCandidate();
    }
    if (bars > 0 && !shared) widget.lastBars[scope] = bars;
    final shownBars = _candidateBars ?? bars;
    final enabled = record.recordLengthReady && !locked && !shared;
    final setBars = shownBars > 0 ? shownBars : widget.lastBars[scope] ?? 4;
    final help = _candidateRefused
        ? _candidateCapacityFailure
              ? l10n.loopLengthCapacityNotApplied(lengthPresetLabel(l10n, bars))
              : l10n.loopLengthNotApplied(lengthPresetLabel(l10n, bars))
        : shared
        ? l10n.loopSharedInMulti
        : shownBars > 0
        ? switch (_watchSetLengthEnds(context)) {
            _SetLengthEnds.byItself => l10n.setupLoopLengthHelpSet(shownBars),
            _SetLengthEnds.needsTempo => l10n.setupLoopLengthHelpNoTempo,
            _SetLengthEnds.needsClick => l10n.setupLoopLengthHelpNoClick,
            _SetLengthEnds.byPress => l10n.setupLoopLengthHelpPress,
          }
        : l10n.setupLoopLengthHelpAuto;
    return MultiBlocListener(
      listeners: [
        BlocListener<RecordOptionsCubit, RecordOptionsViewState>(
          listenWhen: (before, after) =>
              before.lengthAttempt != after.lengthAttempt,
          listener: (context, state) {
            final attempt = state.lengthAttempt;
            if (attempt == null ||
                attempt.id != _lengthAttemptId ||
                attempt.phase == LengthEditPhase.pending ||
                attempt.channel != widget.track ||
                attempt.bars != _candidateBars) {
              return;
            }
            setState(() {
              _candidateRefused = attempt.phase == LengthEditPhase.refused;
              // Earlier steps may have been applied since it was asked for.
              _confirmedBarsAtAttempt = _confirmedBars();
              _candidateCapacityFailure =
                  _candidateRefused && attempt.capacityFailure;
            });
          },
        ),
        BlocListener<LoopSettingsFeedbackCubit, LoopSettingsFeedback>(
          listenWhen: (before, after) => before.refused != after.refused,
          listener: (context, _) {
            if (_candidateBars != null) {
              setState(() => _candidateRefused = true);
            }
          },
        ),
      ],
      child: SetupBlock(
        title: l10n.setupLoopLengthTitle,
        explain: l10n.explainLength,
        help: help,
        helpColor: _candidateRefused
            ? context.setupPalette.amber
            : context.setupPalette.muted,
        headRight: custom && !locked
            ? LoopUseDefaultButton(
                key: const Key('loop_length_use_default'),
                onTap: () => _setBars(null),
              )
            : null,
        children: [
          LoopBlockFoot(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  flex: 16,
                  child: SetupOption(
                    key: const Key('loop_length_auto'),
                    label: l10n.loopLengthAuto,
                    selected: bars <= 0,
                    onTap: enabled ? () => _setBars(0) : null,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 16,
                  child: SetupOption(
                    key: const Key('loop_length_bars'),
                    label: l10n.setupLoopLengthSet,
                    selected: bars > 0,
                    onTap: enabled ? () => _setBars(setBars) : null,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 25,
                  child: _BarsStepper(
                    bars: setBars,
                    enabled: enabled && shownBars > 0,
                    refusal: _candidateRefused ? _lengthAttemptId : null,
                    onStep: _setBars,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The board's bars stepper: minus, the count in words, plus, in one
/// outlined box. It moves a set length; with Auto chosen it is dimmed.
class _BarsStepper extends StatelessWidget {
  const new({
    required this.bars,
    required this.enabled,
    required this.refusal,
    required this.onStep,
  });

  final int bars;
  final bool enabled;

  /// The refused request, or null: a held button stops on it.
  final Object? refusal;
  final ValueChanged<int> onStep;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Opacity(
      opacity: enabled ? 1 : 0.4,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: context.setupPalette.line, width: 2),
        ),
        child: Row(
          children: [
            _StepButton(
              key: const Key('loop_stepper_minus'),
              glyph: SetupGlyph.minus,
              label: l10n.loopLengthShorter,
              refusal: refusal,
              onStep: enabled && bars > 1 ? () => onStep(bars - 1) : null,
            ),
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  l10n.stageBarsFigure(bars),
                  key: const Key('loop_stepper_value'),
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w700,
                    color: context.setupPalette.ink,
                    height: 1.2,
                  ),
                ),
              ),
            ),
            _StepButton(
              key: const Key('loop_stepper_plus'),
              glyph: SetupGlyph.plus,
              label: l10n.loopLengthLonger,
              refusal: refusal,
              onStep: enabled && bars < kMaxLengthPresetBars
                  ? () => onStep(bars + 1)
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}

/// One of the stepper's 52 px squares, which repeats while held.
class _StepButton extends StatelessWidget {
  const new({
    required this.glyph,
    required this.label,
    required this.refusal,
    required this.onStep,
    super.key,
  });

  final SetupGlyph glyph;
  final String label;
  final Object? refusal;
  final VoidCallback? onStep;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    enabled: onStep != null,
    label: label,
    excludeSemantics: true,
    child: HoldToRepeat(
      onStep: onStep,
      refusal: refusal,
      builder: (context, onTap) => SetupFocusable(
        onActivate: onTap,
        child: Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(
            color: context.setupPalette.track,
            borderRadius: BorderRadius.circular(10),
          ),
          alignment: Alignment.center,
          child: SetupGlyphIcon(glyph, size: 26, stroke: 2.6),
        ),
      ),
    ),
  );
}
