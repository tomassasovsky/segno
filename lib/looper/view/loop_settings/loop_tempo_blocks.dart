import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/model/loop_bars_scaling.dart';
import 'package:segno/looper/model/record_start.dart';
import 'package:segno/looper/model/tempo_lock.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:segno/looper/model/tempo_step.dart' hide tempoFigure;
import 'package:segno/looper/view/loop_settings/loop_block_layout.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_labels.dart';
import 'package:segno/looper/view/loop_settings/tempo_entry_sheet.dart';
import 'package:segno/looper/view/tempo_labels.dart';
import 'package:segno/looper/view/tempo_step_button.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// The tempo the page shows: the engine's when it has one (a tap or a
/// derived tempo moves it without this page), else the tempo owner's.
double liveTempoBpm(BuildContext context) {
  final engine = context.select<LooperBloc, double>(
    (bloc) => bloc.state.transport.tempoBpm,
  );
  final owner = context.select<TempoCubit, double>((cubit) => cubit.state.bpm);
  return engine > 0 ? engine : owner;
}

/// A tempo as the page writes it: whole, or with the hundredths it has.
String tempoFigure(double bpm) {
  final whole = bpm.roundToDouble();
  return (bpm - whole).abs() < 0.005
      ? whole.toStringAsFixed(0)
      : bpm.toStringAsFixed(2);
}

/// What the Tempo block reads of the engine's tempo lock.
typedef _TempoLock = ({bool tempo, bool signature, bool hasLoops});

/// Sets [bpm], or raises the notice saying why the tempo stays.
Future<EngineResult> _setTempo(
  TempoCubit tempo,
  NoticesCubit notices,
  double bpm,
) async {
  final result = await tempo.setTempo(bpm);
  if (!result.isOk) {
    notices.show(
      Notice(
        id: AppNoticeId.tempoRefused,
        tone: NoticeTone.warning,
        title: tempoRefusalReason(result),
      ),
    );
  }
  return result;
}

/// Why the tempo stays, or what changing it does to the loops, and whether
/// that is a warning (amber); null with nothing to say. A lock is a plain
/// statement.
({String text, bool warns})? _tempoNote(BuildContext context) {
  final l10n = context.l10n;
  // Setup has no band for notices, so a refused tempo is said here, for as
  // long as its notice stands.
  final refused = context.selectNotices<NoticeText?>((state) {
    final notice = state.message?.notice;
    return notice?.id == AppNoticeId.tempoRefused ? notice?.title : null;
  });
  final (:locked, :clockOwns, :follow) = context
      .select<
        LooperBloc,
        ({bool locked, bool clockOwns, TempoFollowState follow})
      >(
        (bloc) => (
          locked: tempoLocked(bloc.state),
          clockOwns: clockOwnsTempo(bloc.state),
          follow: bloc.state.tempoFollow,
        ),
      );
  if (refused != null) return (text: refused(l10n), warns: true);
  if (clockOwns) return (text: l10n.setupLoopTempoClockHelp, warns: false);
  final line = tempoLockLine(l10n, clockOwns: false, follow: follow);
  return line == null
      ? null
      : (text: line, warns: !locked && follow == TempoFollowState.retimes);
}

/// The Tempo block: the tempo in large figures (a tap types an exact tempo
/// on the keypad), Tap tempo, and the time signature, which asks in a
/// sheet.
///
/// The help says that a tap on the number types one, as the tempo panel does.
/// What the engine would refuse now can't be used, and the help then says why
/// the tempo is locked, or that a new tempo retimes the loops, and how to free
/// the signature the loops hold. The lock is read again when a sheet answers: a
/// take can start while it is open.
class LoopTempoBlock extends StatelessWidget {
  /// Creates a [LoopTempoBlock].
  const new({required this.steps, this.autofocus = false, super.key});

  /// The page's tempo steps, forgotten when this block changes the tempo.
  final TempoSteps steps;

  /// Whether the encoder starts on Tap tempo.
  final bool autofocus;

  Future<void> _enterTempo(BuildContext context, double current) async {
    final tempo = context.read<TempoCubit>();
    final notices = context.read<NoticesCubit>();
    final looper = context.read<LooperBloc>();
    final bpm = await showTempoEntrySheet(context, current: current);
    if (bpm == null || tempoLocked(looper.state)) return;
    steps.reset();
    await _setTempo(tempo, notices, bpm);
  }

  Future<void> _chooseSignature(BuildContext context) async {
    final tempo = context.read<TempoCubit>();
    final looper = context.read<LooperBloc>();
    final transport = looper.state.transport;
    final chosen = await showSetupSheet<(int, int)>(
      context,
      builder: (_) =>
          _SignatureSheet(current: (transport.tsNum, transport.tsDen)),
    );
    if (chosen == null || signatureLocked(looper.state)) return;
    await tempo.setTimeSignature(chosen.$1, chosen.$2);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final bpm = liveTempoBpm(context);
    final signature = context.select<LooperBloc, (int, int)>(
      (bloc) => (bloc.state.transport.tsNum, bloc.state.transport.tsDen),
    );
    final signatureText = timeSignatureLabel(signature.$1, signature.$2);
    final lock = context.select<LooperBloc, _TempoLock>((bloc) {
      final state = bloc.state;
      return (
        tempo: tempoLocked(state),
        signature: signatureLocked(state),
        hasLoops: state.hasContent,
      );
    });
    final note = _tempoNote(context);
    final (min, max) = kTempoRange;
    return SetupBlock(
      title: l10n.loopTempoEntryTitle,
      help: [
        note?.text ?? l10n.stageTempoTypeHint(min.round(), max.round()),
        // A count-in over empty tracks holds the signature too, with nothing
        // to clear.
        if (lock.signature && lock.hasLoops) l10n.setupLoopSignatureLocked,
      ].join(' '),
      helpColor: (note?.warns ?? false) ? context.setupPalette.amber : null,
      children: [
        LoopBlockFoot(
          ownHeight: true,
          child: Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Semantics(
                    button: true,
                    enabled: !lock.tempo,
                    label: l10n.loopTempoEdit,
                    value: bpm > 0
                        ? '${tempoFigure(bpm)} ${l10n.loopTempoBpmUnit}'
                        : l10n.loopTempoUnset,
                    excludeSemantics: true,
                    child: SetupFocusable(
                      key: const Key('loop_tempo_entry'),
                      onActivate: lock.tempo
                          ? null
                          : () => unawaited(_enterTempo(context, bpm)),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: LoopTempoReadout(bpm: bpm),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 18),
              SetupButton(
                key: const Key('loop_tempo_tap'),
                label: l10n.loopTempoTap,
                autofocus: autofocus,
                onTap: lock.tempo
                    ? null
                    : () {
                        steps.reset();
                        context.read<TempoCubit>().tapTempo();
                      },
              ),
              const SizedBox(width: 10),
              Semantics(
                label: l10n.loopTempoSignature,
                child: SetupButton(
                  key: const Key('loop_tempo_signature'),
                  label: l10n.setupLoopSignature(signatureText),
                  onTap: lock.signature
                      ? null
                      : () => unawaited(_chooseSignature(context)),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The tempo in 76 px figures with BPM after it, or "not set".
class LoopTempoReadout extends StatelessWidget {
  /// Creates a [LoopTempoReadout].
  const new({required this.bpm, super.key});

  /// The tempo, or 0 for none.
  final double bpm;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (bpm <= 0) {
      return Text(
        l10n.loopTempoUnset,
        key: const Key('loop_tempo_readout'),
        style: TextStyle(
          fontSize: 40,
          fontWeight: FontWeight.w700,
          color: context.setupPalette.muted,
          height: 1,
        ),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(
          tempoFigure(bpm),
          key: const Key('loop_tempo_readout'),
          style: TextStyle(
            fontSize: 76,
            fontWeight: FontWeight.w700,
            color: context.setupPalette.ink,
            height: 1,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(width: 8),
        Text(
          l10n.loopTempoBpmUnit,
          style: TextStyle(
            fontSize: 22,
            color: context.setupPalette.muted,
            height: 1.2,
          ),
        ),
      ],
    );
  }
}

/// The time signature question: the valid signatures, five to a row, the
/// current one ticked. A pick answers it.
class _SignatureSheet extends StatelessWidget {
  const new({required this.current});

  final (int, int) current;

  static const int _perRow = 5;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final rows = [
      for (var i = 0; i < kValidTimeSignatures.length; i += _perRow)
        kValidTimeSignatures.skip(i).take(_perRow).toList(),
    ];
    return SetupSheet(
      title: l10n.loopTempoSignature,
      actions: [
        SetupButton(
          key: const Key('loop_signature_cancel'),
          label: l10n.cancel,
          onTap: () => Navigator.of(context).pop(),
        ),
      ],
      children: [
        Column(
          children: [
            for (final (r, row) in rows.indexed) ...[
              if (r > 0) const SizedBox(height: 10),
              Row(
                children: [
                  for (var i = 0; i < _perRow; i++) ...[
                    if (i > 0) const SizedBox(width: 10),
                    Expanded(
                      child: i < row.length
                          ? SetupOption(
                              key: Key(
                                'loop_signature_${row[i].$1}_${row[i].$2}',
                              ),
                              label: timeSignatureLabel(row[i].$1, row[i].$2),
                              selected: row[i] == current,
                              autofocus: row[i] == current,
                              onTap: () => Navigator.of(context).pop(row[i]),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            ],
          ],
        ),
      ],
    );
  }
}

/// The Hear the click block: Off, First loop, Recording, Always. While the
/// click cannot change, its options are dimmed and the help says why.
class LoopClickBlock extends StatelessWidget {
  /// Creates a [LoopClickBlock].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tempo = context.watch<TempoCubit>();
    final snapshot = tempo.state.clickModeSnapshot;
    final canEdit = snapshot?.canEdit ?? false;
    return SetupBlock(
      title: l10n.setupLoopClickTitle,
      explain: l10n.explainClick,
      help: canEdit
          ? null
          : snapshot == null
          ? l10n.clickModeUnavailable
          : l10n.clickModeCaptureLocked,
      children: [
        LoopBlockFoot(
          child: SetupChoice<ClickMode>(
            values: const [
              ClickMode.off,
              ClickMode.recFirst,
              ClickMode.rec,
              ClickMode.playRec,
            ],
            selected: tempo.state.confirmedClickMode,
            underTick: true,
            size: 21,
            label: (mode) => switch (mode) {
              ClickMode.off => l10n.loopClickOff,
              ClickMode.recFirst => l10n.loopClickFirst,
              ClickMode.rec => l10n.loopClickRecording,
              ClickMode.playRec => l10n.loopClickAlways,
            },
            keyOf: (mode) => Key('loop_click_${mode.name}'),
            onChanged: canEdit
                ? (mode) => unawaited(tempo.setClickMode(mode))
                : null,
          ),
        ),
      ],
    );
  }
}

/// The Count-in block: Off, 1 bar, 2 bars, 4 bars. While recording starts
/// on sound, the help says a count-in switches it to the pedal press; while a
/// count-in is set, that First sound turns it off.
class LoopCountInBlock extends StatelessWidget {
  /// Creates a [LoopCountInBlock].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tempo = context.watch<TempoCubit>();
    final snapshot = tempo.state.recordStartSnapshot;
    final confirmed = tempo.state.confirmedRecordStart;
    final canEdit = snapshot?.canEdit ?? false;
    return SetupBlock(
      title: l10n.loopTempoCountIn,
      help: !canEdit
          ? snapshot == null
                ? l10n.recordStartUnavailable
                : l10n.recordStartCaptureLocked
          // A count-in and First sound are exclusive: choosing either turns
          // the other off.
          : (confirmed?.soundStart ?? false)
          ? l10n.setupLoopCountInSound
          : (confirmed?.countInBars ?? 0) > 0
          ? l10n.setupLoopCountInOff
          : null,
      children: [
        LoopBlockFoot(
          child: SetupChoice<int>(
            values: kCountInBarOptions,
            selected: confirmed?.countInBars,
            underTick: true,
            size: 21,
            label: (bars) => countInLabels(l10n)[bars]!,
            keyOf: (bars) => Key('loop_count_in_$bars'),
            onChanged: canEdit
                ? (bars) => unawaited(tempo.setCountInBars(bars))
                : null,
          ),
        ),
      ],
    );
  }
}

/// Move the tempo (no place on the board): the tempo slider across the
/// tempo range in whole beats, between the tempo panel's minus and plus. A
/// drag shows the tempo it would set and sets it on release; a tap on the
/// track does nothing, since it would retime the loops by accident; a double
/// tap goes back to the tempo the page opened with. While the tempo is locked
/// it is dimmed, and a drag the lock lands under sets nothing.
class LoopTempoMoveBlock extends StatefulWidget {
  /// Creates a [LoopTempoMoveBlock].
  const new({required this.steps, super.key});

  /// The page's tempo steps.
  final TempoSteps steps;

  @override
  State<LoopTempoMoveBlock> createState() => _LoopTempoMoveBlockState();
}

class _LoopTempoMoveBlockState extends State<LoopTempoMoveBlock> {
  /// How many tempos were refused; a new one ends a held step.
  int _refusals = 0;
  double? _draft;
  double? _opening;

  /// The tempo the drag in progress started from.
  double? _dragFrom;

  static final double _min = kTempoRange.$1;
  static final double _max = kTempoRange.$2;

  /// Moves [live] by the whole BPM in [share] of the track, or by nothing.
  void _dragBy(double live, double share) {
    final from = _dragFrom ??= live > 0 ? live : kStartingTempo;
    final by = (share * (_max - _min)).round();
    final to = ((from + by).clamp(_min, _max) * 100).round() / 100;
    setState(() => _draft = by == 0 || to == from ? null : to);
  }

  void _dropDraft() {
    _dragFrom = null;
    if (mounted) setState(() => _draft = null);
  }

  /// Sets [bpm] and drops the drag's draft. The slider tells of a touch's
  /// end while dimmed too, with no draft; the lock is read again for one
  /// that landed since the last frame.
  void _commit(double? bpm) {
    _dragFrom = null;
    setState(() => _draft = null);
    final looper = context.read<LooperBloc>().state;
    if (bpm == null || tempoLocked(looper)) return;
    widget.steps.reset();
    unawaited(_set(bpm));
  }

  Future<void> _set(double bpm) async {
    final result = await _setTempo(
      context.read<TempoCubit>(),
      context.read<NoticesCubit>(),
      bpm,
    );
    if (!mounted || result.isOk) return;
    widget.steps.reset();
    setState(() => _refusals++);
  }

  /// [delta] BPM away from [live], the tempo the page shows.
  void _step(double live, double delta) {
    if (tempoLocked(context.read<LooperBloc>().state)) return;
    final bpm = widget.steps.step(live, delta);
    if (bpm != null) unawaited(_set(bpm));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final live = liveTempoBpm(context);
    _opening ??= live > 0 ? live : 120;
    final locked = context.select<LooperBloc, bool>(
      (bloc) => tempoLocked(bloc.state),
    );
    if (locked) _draft = null;
    final bpm = _draft ?? live;
    final fraction = bpm <= 0
        ? 0.0
        : ((bpm - _min) / (_max - _min)).clamp(0.0, 1.0);
    String words(double bpm) => bpm > 0
        ? '${tempoFigure(bpm)} ${l10n.loopTempoBpmUnit}'
        : l10n.loopTempoUnset;
    final note = _tempoNote(context);
    return SetupBlock(
      title: l10n.setupLoopTempoMoveTitle,
      help: note?.text,
      helpColor: (note?.warns ?? false) ? context.setupPalette.amber : null,
      children: [
        LoopBlockFoot(
          ownHeight: true,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 16,
            children: [
              // As high as the slider's track.
              TempoStepButton(
                key: const Key('loop_tempo_minus'),
                faster: false,
                width: 84,
                height: 56,
                refusal: _refusals,
                onStep: (delta) => _step(live, delta),
              ),
              Expanded(
                child: Opacity(
                  opacity: locked ? 0.4 : 1,
                  child: SetupSlider(
                    key: const Key('loop_tempo_slider'),
                    value: fraction,
                    label: words(bpm),
                    semanticLabel: l10n.loopTempoSliderLabel,
                    // Where a step lands, which with no tempo is around the
                    // one it starts from.
                    labelOf: (fraction) => words(
                      bpm > 0
                          ? _min + fraction * (_max - _min)
                          : kStartingTempo + (fraction > 0 ? 1 : -1),
                    ),
                    onStep: (by) => _step(live, by.toDouble()),
                    step: 1 / (_max - _min),
                    low: '${_min.toStringAsFixed(0)} ${l10n.loopTempoBpmUnit}',
                    high: '${_max.toStringAsFixed(0)} ${l10n.loopTempoBpmUnit}',
                    widestLabels: [
                      '${_max.toStringAsFixed(2)} ${l10n.loopTempoBpmUnit}',
                      l10n.loopTempoUnset,
                    ],
                    onChanged: null,
                    onDragBy: locked ? null : (share) => _dragBy(live, share),
                    onChangeEnd: (_) => _commit(_draft),
                    onChangeCancel: _dropDraft,
                    onDoubleTap: () => _commit(_opening),
                  ),
                ),
              ),
              TempoStepButton(
                key: const Key('loop_tempo_plus'),
                faster: true,
                width: 84,
                height: 56,
                refusal: _refusals,
                onStep: (delta) => _step(live, delta),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Bars and tempo (no place on the board): ÷2 and ×2, which read the loop
/// as half or twice its bars and the tempo with them, live only when the
/// engine would apply them, and Clear tempo, dimmed while the tempo is
/// locked.
class LoopTempoToolsBlock extends StatelessWidget {
  /// Creates a [LoopTempoToolsBlock].
  const new({required this.steps, super.key});

  /// The page's tempo steps, forgotten when this block changes the tempo.
  final TempoSteps steps;

  /// Back to no tempo, or the notice saying why the lock keeps it.
  Future<void> _clear(BuildContext context) async {
    final notices = context.read<NoticesCubit>();
    steps.reset();
    final result = await context.read<TempoCubit>().clearTempo();
    if (result.isOk) return;
    notices.show(
      Notice(
        id: AppNoticeId.tempoClearRefused,
        tone: NoticeTone.warning,
        title: (l10n) => l10n.loopTempoClearRefused,
        body: tempoClearRefusalReason(result),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tempo = context.read<TempoCubit>();
    final scaling = context.select<LooperBloc, ({bool halve, bool double})>(
      (bloc) => loopBarsScaling(bloc.state),
    );
    final bpm = liveTempoBpm(context);
    final locked = context.select<LooperBloc, bool>(
      (bloc) => tempoLocked(bloc.state),
    );
    VoidCallback scale(VoidCallback change) => () {
      steps.reset();
      change();
    };
    return SetupBlock(
      title: l10n.setupLoopTempoToolsTitle,
      explain: l10n.explainBars,
      help: l10n.setupLoopTempoToolsHelp,
      children: [
        LoopBlockFoot(
          ownHeight: true,
          child: Row(
            children: [
              Semantics(
                label: l10n.loopTempoHalveLabel,
                child: SetupButton(
                  key: const Key('loop_tempo_halve'),
                  label: l10n.loopTempoHalve,
                  onTap: scaling.halve ? scale(tempo.halveLoopBars) : null,
                ),
              ),
              const SizedBox(width: 10),
              Semantics(
                label: l10n.loopTempoDoubleLabel,
                child: SetupButton(
                  key: const Key('loop_tempo_double'),
                  label: l10n.loopTempoDouble,
                  onTap: scaling.double ? scale(tempo.doubleLoopBars) : null,
                ),
              ),
              const Spacer(),
              SetupButton(
                key: const Key('loop_tempo_clear'),
                label: l10n.loopTempoClear,
                onTap: bpm > 0 && !locked
                    ? () => unawaited(_clear(context))
                    : null,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
