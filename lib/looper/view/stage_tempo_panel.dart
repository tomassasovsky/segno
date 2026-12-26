import 'dart:async';
import 'dart:math' as math;

import 'package:audio_values/audio_values.dart'
    show mixerGainAt, mixerTravelFor;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/common/hold_to_repeat.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/model/click_mode.dart';
import 'package:segno/looper/model/record_start.dart';
import 'package:segno/looper/model/tempo_lock.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:segno/looper/model/tempo_step.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_labels.dart';
import 'package:segno/looper/view/loop_settings/tempo_entry_sheet.dart';
import 'package:segno/looper/view/stage_panel.dart';
import 'package:segno/looper/view/stage_panel_outputs.dart';
import 'package:segno/looper/view/tempo_labels.dart';
import 'package:segno/theme/stage_panel_palette.dart';
import 'package:segno/theme/theme.dart';

/// What each Hear click choice is called on the tempo panel (`Tempo: the
/// tempo panel`).
String hearClickLabel(AppLocalizations l10n, ClickMode mode) => switch (mode) {
  ClickMode.off => l10n.loopClickOff,
  ClickMode.rec => l10n.loopClickRecording,
  ClickMode.recFirst => l10n.loopClickFirst,
  ClickMode.playRec => l10n.loopClickAlways,
};

/// A gain as the panels' sliders say it: whole decibels, `0 dB`, `−6 dB`,
/// `+3 dB`, and `−∞` for silence.
String stagePanelGain(double gain) {
  if (gain <= 0.001) return '−∞';
  final db = (20 * math.log(gain) / math.ln10).round();
  if (db == 0) return '0 dB';
  return '${db > 0 ? '+' : '−'}${db.abs()} dB';
}

/// A pan as the panels' sliders say it: the centre, or how far to one side.
String stagePanelPan(AppLocalizations l10n, double pan) {
  final percent = (pan.abs() * 100).round();
  if (percent == 0) return l10n.stageBackingCentre;
  return pan < 0
      ? l10n.routingPanLeftAmount(percent)
      : l10n.routingPanRightAmount(percent);
}

/// The tempo panel over the stage (SEG-232, `Tempo: the tempo panel`),
/// opened from the band's tempo and hanging under it.
class StageTempoPanelLayer extends StatelessWidget {
  /// Creates a [StageTempoPanelLayer].
  const new({required this.onClose, required this.onAllSettings, super.key});

  /// Hides the panel, after its closing motion.
  final VoidCallback onClose;

  /// Hides the panel and opens Loop settings on Tempo & click.
  final VoidCallback onAllSettings;

  @override
  Widget build(BuildContext context) => StagePanelLayer(
    onClose: onClose,
    width: StageTempoPanel.width,
    semanticLabel: context.l10n.stageTempoPanelLabel,
    panelKey: const Key('stage_tempo_panel'),
    scrimKey: const Key('stage_tempo_panel_scrim'),
    builder: (context, close) =>
        StageTempoPanel(onDone: close, onAllSettings: onAllSettings),
  );
}

/// The tempo panel's contents: the tempo with minus and plus, Tap tempo,
/// half and double, Clear, Count-in, Hear click, the click's volume and pan,
/// then the signature with All loop settings, and Done. Each control makes the
/// call the Tempo & click tab makes on [TempoCubit], under the same locks; the
/// pan is [BackingMixCubit]'s.
class StageTempoPanel extends StatelessWidget {
  /// Creates a [StageTempoPanel].
  const new({required this.onDone, required this.onAllSettings, super.key});

  /// Closes the panel.
  final VoidCallback onDone;

  /// Closes the panel and opens Loop settings on Tempo & click.
  final VoidCallback onAllSettings;

  /// The board's width.
  static const double width = 780;

  @override
  Widget build(BuildContext context) {
    final mask = context.select<TempoCubit, int>(
      (cubit) => cubit.state.clickOutputMask,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 24,
      children: [
        const _TempoControls(),
        const _CountInSection(),
        const _HearClickSection(),
        const _ClickMix(),
        if (StagePanelOutputs.watchShown(context))
          StagePanelOutputs(
            mask: mask,
            onMask: (mask) =>
                unawaited(context.read<TempoCubit>().setClickOutput(mask)),
          ),
        _Foot(onDone: onDone, onAllSettings: onAllSettings),
      ],
    );
  }
}

/// The tempo facts the panel draws.
typedef _TempoFacts = ({
  double bpm,
  bool locked,
  bool clockOwns,
  TempoFollowState follow,
});

/// Minus, the tempo with the line under it, plus; then Tap tempo, ÷2, ×2 and
/// Clear.
///
/// A step adds or takes 1 BPM from the live tempo ([TempoSteps]), so a held
/// button counts every repeat.
class _TempoControls extends StatefulWidget {
  const new();

  @override
  State<_TempoControls> createState() => _TempoControlsState();
}

class _TempoControlsState extends State<_TempoControls> {
  final _steps = TempoSteps();

  /// Why the last change was refused, on the line under the number until the
  /// next change of the tempo or [_refusedFor].
  String Function(AppLocalizations l10n)? _refused;
  Timer? _refusedTimer;

  /// How long a refusal stays, as a warning in the band does.
  static const Duration _refusedFor = Duration(seconds: 6);

  void _setRefused(String Function(AppLocalizations l10n)? why) {
    _refusedTimer?.cancel();
    _refusedTimer = why == null
        ? null
        : Timer(_refusedFor, () => _setRefused(null));
    if (_refused != why) setState(() => _refused = why);
  }

  @override
  void dispose() {
    _refusedTimer?.cancel();
    super.dispose();
  }

  /// Back to no tempo, or the line saying why the engine keeps it.
  Future<void> _clear() async {
    _steps.reset();
    _setRefused(null);
    final result = await context.read<TempoCubit>().clearTempo();
    if (!mounted || result.isOk) return;
    _setRefused(
      tempoClearRefusalReason(result) ?? (l10n) => l10n.loopTempoClearRefused,
    );
  }

  /// Sets [bpm], or says on the line why the tempo stays.
  Future<void> _change(double bpm) async {
    _setRefused(null);
    final result = await context.read<TempoCubit>().setTempo(bpm);
    if (!mounted || result.isOk) return;
    _steps.reset();
    _setRefused(tempoRefusalReason(result));
  }

  void _step(double delta) => _move((live) => _steps.step(live, delta));

  void _scale(double factor) => _move((live) => _steps.scale(live, factor));

  /// Sets what [next] makes of the live tempo, unless it is at its limit.
  void _move(double? Function(double live) next) {
    final looper = context.read<LooperBloc>().state;
    if (tempoLocked(looper)) return;
    final target = next(liveTempoOf(looper));
    if (target != null) unawaited(_change(target));
  }

  void _tap() {
    if (tempoLocked(context.read<LooperBloc>().state)) return;
    _steps.reset();
    _setRefused(null);
    context.read<TempoCubit>().tapTempo();
  }

  /// The number pad's exact tempo, applied as typed.
  Future<void> _type(double current) async {
    final bpm = await showTempoEntrySheet(context, current: current);
    if (bpm == null || !mounted) return;
    _steps.reset();
    await _change(bpm);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tempo = context.select<LooperBloc, _TempoFacts>((bloc) {
      final state = bloc.state;
      return (
        bpm: liveTempoOf(state),
        locked: tempoLocked(state),
        clockOwns: clockOwnsTempo(state),
        follow: state.tempoFollow,
      );
    });
    final live = !tempo.locked;
    final bpm = tempo.bpm;
    final (min, max) = kTempoRange;
    // Why the tempo can't move, or what moving it does, in place of the
    // line that says how to type one.
    final refused = _refused;
    final note = refused != null
        ? refused(l10n)
        : tempoLockLine(l10n, clockOwns: tempo.clockOwns, follow: tempo.follow);
    final warns =
        refused != null ||
        (!tempo.clockOwns && tempo.follow == TempoFollowState.retimes);
    return Column(
      key: const Key('stage_tempo_controls'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 24,
      children: [
        Row(
          spacing: 16,
          children: [
            _StepButton(
              key: const Key('stage_tempo_minus'),
              label: '−',
              semanticLabel: l10n.stageTempoSlower,
              onStep: live && (bpm <= 0 || bpm > min) ? () => _step(-1) : null,
            ),
            Expanded(
              child: StagePanelTap(
                key: const Key('stage_tempo_type'),
                radius: 14,
                semanticLabel: l10n.a11yStageTempoType(tempoFigure(bpm)),
                onTap: live
                    ? () => unawaited(_type(bpm > 0 ? bpm : kStartingTempo))
                    : null,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      spacing: 10,
                      children: [
                        AppText(
                          tempoFigure(bpm),
                          key: const Key('stage_tempo_figure'),
                          maxLines: 1,
                          style: TextStyle(
                            color: context.stagePalette.ink,
                            fontSize: 88,
                            fontWeight: FontWeight.w700,
                            fontFeatures: const [FontFeature.tabularFigures()],
                            height: 1,
                          ),
                        ),
                        AppText(
                          l10n.stageBpmUnit,
                          maxLines: 1,
                          style: TextStyle(
                            color: context.stagePalette.muted,
                            fontSize: 26,
                            height: 1,
                          ),
                        ),
                      ],
                    ),
                    // One line of one height whatever it says, also when a
                    // long note is scaled to fit, so the panel keeps its
                    // size.
                    SizedBox(
                      height: MediaQuery.textScalerOf(context).scale(18) * 1.2,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: AppText(
                          note ??
                              l10n.stageTempoTypeHint(min.round(), max.round()),
                          maxLines: 1,
                          key: Key(
                            note == null
                                ? 'stage_tempo_hint'
                                : 'stage_tempo_note',
                          ),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            // Amber for what a change is about to do and for a
                            // refused one; a lock is a plain statement.
                            color: warns
                                ? context.surface.warning
                                : context.stagePanelPalette.faint,
                            fontSize: 18,
                            height: 1.2,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _StepButton(
              key: const Key('stage_tempo_plus'),
              label: '+',
              semanticLabel: l10n.stageTempoFaster,
              onStep: live && bpm < max ? () => _step(1) : null,
            ),
          ],
        ),
        Row(
          spacing: 12,
          children: [
            // The board's 300, less the 4 its row runs over the sheet's
            // 720: it gives way, as the board's flex row does.
            Expanded(
              child: StagePanelButton(
                key: const Key('stage_tempo_tap'),
                label: l10n.loopTempoTap,
                height: 96,
                fontSize: 30,
                strong: true,
                onTap: live ? _tap : null,
              ),
            ),
            StagePanelButton(
              key: const Key('stage_tempo_half'),
              label: '÷2',
              semanticLabel: l10n.stageTempoHalf,
              width: 116,
              height: 96,
              onTap: live && bpm > 0 && bpm / 2 >= min
                  ? () => _scale(0.5)
                  : null,
            ),
            StagePanelButton(
              key: const Key('stage_tempo_double'),
              label: '×2',
              semanticLabel: l10n.stageTempoDouble,
              width: 116,
              height: 96,
              onTap: live && bpm > 0 && bpm * 2 <= max ? () => _scale(2) : null,
            ),
            // Live while the loops follow the tempo: the engine keeps it for
            // them and says why.
            StagePanelButton(
              key: const Key('stage_tempo_clear'),
              label: l10n.stageTempoClear,
              semanticLabel: l10n.loopTempoClear,
              width: 156,
              height: 96,
              onTap: live && bpm > 0 ? () => unawaited(_clear()) : null,
            ),
          ],
        ),
      ],
    );
  }
}

/// A tempo step, 84 × 96, which repeats while held.
class _StepButton extends StatelessWidget {
  const new({
    required this.label,
    required this.semanticLabel,
    required this.onStep,
    super.key,
  });

  final String label;
  final String semanticLabel;

  /// One step; null while the tempo cannot move that way.
  final VoidCallback? onStep;

  @override
  Widget build(BuildContext context) => HoldToRepeat(
    onStep: onStep,
    builder: (context, onTap) => StagePanelButton(
      label: label,
      semanticLabel: semanticLabel,
      width: 84,
      height: 96,
      fontSize: 44,
      onTap: onTap,
    ),
  );
}

typedef _RecordStartFacts = ({
  RecordStartSettings? confirmed,
  RecordStartSnapshot? snapshot,
});

/// The Count-in choices, with why they cannot be taken while they cannot,
/// and the note that a count-in switches Start recording from Sound to
/// Pedal.
class _CountInSection extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final start = context.select<TempoCubit, _RecordStartFacts>(
      (cubit) => (
        confirmed: cubit.state.confirmedRecordStart,
        snapshot: cubit.state.recordStartSnapshot,
      ),
    );
    final canEdit = start.snapshot?.canEdit ?? false;
    return StagePanelSection(
      heading: l10n.loopTempoCountIn,
      note: !canEdit
          ? start.snapshot == null
                ? l10n.recordStartUnavailable
                : l10n.recordStartCaptureLocked
          : (start.confirmed?.soundStart ?? false)
          ? l10n.loopTempoCountInSoundNote
          : null,
      noteKey: Key(
        canEdit
            ? 'stage_count_in_sound_note'
            : 'stage_count_in_disabled_reason',
      ),
      child: StagePanelChoices<int>(
        values: kCountInBarOptions,
        labelOf: (bars) => countInLabels(l10n)[bars]!,
        keyOf: (bars) => Key('stage_count_in_$bars'),
        selected: start.confirmed?.countInBars,
        enabled: canEdit,
        onSelected: (bars) =>
            unawaited(context.read<TempoCubit>().setCountInBars(bars)),
      ),
    );
  }
}

typedef _ClickFacts = ({ClickMode? confirmed, ClickModeSnapshot? snapshot});

/// The Hear click choices, with why they cannot be taken while they cannot.
class _HearClickSection extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final click = context.select<TempoCubit, _ClickFacts>(
      (cubit) => (
        confirmed: cubit.state.confirmedClickMode,
        snapshot: cubit.state.clickModeSnapshot,
      ),
    );
    final canEdit = click.snapshot?.canEdit ?? false;
    return StagePanelSection(
      heading: l10n.loopTempoHearClick,
      explain: l10n.explainClick,
      note: canEdit
          ? null
          : click.snapshot == null
          ? l10n.clickModeUnavailable
          : l10n.clickModeCaptureLocked,
      noteKey: const Key('stage_click_disabled_reason'),
      child: StagePanelChoices<ClickMode>(
        values: kHearClickChoices,
        labelOf: (mode) => hearClickLabel(l10n, mode),
        keyOf: (mode) => Key('stage_click_${mode.name}'),
        selected: click.confirmed,
        enabled: canEdit,
        onSelected: (mode) =>
            unawaited(context.read<TempoCubit>().setClickMode(mode)),
      ),
    );
  }
}

/// The click's volume on the Mixer's gain axis; a double tap puts back
/// 0 dB.
/// The click's volume and pan, side by side as the backing's are.
class _ClickMix extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final click = context.select<TempoCubit, ({double gain, bool ready})>(
      (cubit) => (gain: cubit.state.clickVolume, ready: cubit.state.clickReady),
    );
    final pan = context.select<BackingMixCubit, ({double at, bool ready})>(
      (cubit) => (at: cubit.state.clickPan, ready: cubit.state.clickPanReady),
    );
    final tempo = context.read<TempoCubit>();
    final mix = context.read<BackingMixCubit>();
    return Row(
      spacing: 28,
      children: [
        Expanded(
          child: StagePanelSlider(
            key: const Key('stage_click_volume'),
            label: l10n.clickVolumeLabel,
            value: mixerTravelFor(click.gain),
            readoutOf: (travel) => stagePanelGain(mixerGainAt(travel)),
            enabled: click.ready,
            onChanged: (travel) =>
                unawaited(tempo.setClickVolume(mixerGainAt(travel))),
            onReset: () => unawaited(tempo.setClickVolume(1)),
          ),
        ),
        Expanded(
          child: StagePanelSlider(
            key: const Key('stage_click_pan'),
            label: l10n.routingPan,
            semanticLabel: l10n.mixerClickPan,
            value: (pan.at + 1) / 2,
            readoutOf: (value) => stagePanelPan(l10n, value * 2 - 1),
            enabled: pan.ready,
            onChanged: (value) => mix.setClickPan(value * 2 - 1),
            onReset: () => mix.setClickPan(0),
          ),
        ),
      ],
    );
  }
}

/// Under a rule: the signature and All loop settings, and Done.
class _Foot extends StatelessWidget {
  const new({required this.onDone, required this.onAllSettings});

  final VoidCallback onDone;
  final VoidCallback onAllSettings;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final signature = context.select<LooperBloc, String>((bloc) {
      final transport = bloc.state.transport;
      return timeSignatureLabel(transport.tsNum, transport.tsDen);
    });
    return Container(
      padding: const EdgeInsets.only(top: 22),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: context.stagePanelPalette.rule)),
      ),
      child: Row(
        children: [
          StagePanelTap(
            key: const Key('stage_tempo_all_settings'),
            radius: 8,
            onTap: onAllSettings,
            child: AppText(
              l10n.stageTempoFoot(signature, l10n.stageTempoAllSettings),
              maxLines: 1,
              style: TextStyle(color: context.stagePalette.muted, fontSize: 22),
            ),
          ),
          const Spacer(),
          StagePanelButton(
            key: const Key('stage_tempo_done'),
            label: l10n.done,
            onTap: onDone,
          ),
        ],
      ),
    );
  }
}
