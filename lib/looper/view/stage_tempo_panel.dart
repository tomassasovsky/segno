import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/model/click_mode.dart';
import 'package:segno/looper/model/record_start.dart';
import 'package:segno/looper/model/tempo_lock.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_labels.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/looper/view/stage_top_bar.dart';
import 'package:segno/looper/view/tempo_labels.dart';
import 'package:segno/theme/theme.dart';

/// What each Hear click choice is called: the Tempo & click tab's names.
String hearClickLabel(AppLocalizations l10n, ClickMode mode) => switch (mode) {
  ClickMode.off => l10n.loopClickOff,
  ClickMode.recFirst => l10n.loopClickFirst,
  ClickMode.rec => l10n.loopClickRecording,
  ClickMode.playRec => l10n.loopClickAlways,
};

/// The Hear click choices in the order the Tempo & click tab shows them.
const List<ClickMode> kHearClickChoices = [
  ClickMode.off,
  ClickMode.recFirst,
  ClickMode.rec,
  ClickMode.playRec,
];

/// The stage with the tempo panel open (SEG-194): a scrim over the stage,
/// which stays visible behind it, and the panel above the footer's tempo.
/// A tap on the scrim or Escape closes it. Drawn in the stage's overlay by
/// the footer's tempo block, so nothing is pushed and the panel goes away
/// with the footer.
class StageTempoPanelLayer extends StatefulWidget {
  /// Creates a [StageTempoPanelLayer].
  const new({required this.onClose, required this.onAllSettings, super.key});

  /// Closes the panel.
  final VoidCallback onClose;

  /// Closes the panel and opens Loop settings on Tempo & click.
  final VoidCallback onAllSettings;

  /// The panel's bottom edge from the screen's: the footer's 44 with the 22
  /// above and under it, and 22 clear of it.
  static const double bottomInset = 110;

  @override
  State<StageTempoPanelLayer> createState() => _StageTempoPanelLayerState();
}

class _StageTempoPanelLayerState extends State<StageTempoPanelLayer> {
  /// The panel's own focus scope: the keyboard and the encoder move inside
  /// the panel while it is open. The stage already holds the focus, so the
  /// scope asks for it; when the panel goes, the focus returns to the stage.
  final FocusScopeNode _scope = FocusScopeNode(debugLabel: 'stage tempo panel');

  @override
  void initState() {
    super.initState();
    // After the first frame: a scope that is not in the focus tree yet
    // cannot take the focus.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scope.requestFocus();
    });
  }

  @override
  void dispose() {
    _scope.dispose();
    super.dispose();
  }

  /// Keeps a key the panel does not use from the stage under it, whose
  /// shortcuts would run behind the scrim (C clears every track, Space
  /// plays). A Command or Control chord goes to the system.
  KeyEventResult _keepKey(FocusNode _, KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    return keyboard.isMetaPressed || keyboard.isControlPressed
        ? KeyEventResult.skipRemainingHandlers
        : KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _keepKey,
      // The app's own shortcuts, which sit above the stage and so above
      // [_keepKey]: Tab and the arrows move the focus, Enter and Space
      // press the focused control, and Escape closes the panel.
      child: Shortcuts(
        shortcuts: WidgetsApp.defaultShortcuts,
        child: Actions(
          actions: <Type, Action<Intent>>{
            DismissIntent: CallbackAction<DismissIntent>(
              onInvoke: (_) => widget.onClose(),
            ),
          },
          child: FocusScope(
            node: _scope,
            child: Stack(
              children: [
                // The whole screen, also outside the safe area.
                Positioned.fill(
                  child: GestureDetector(
                    key: const Key('stage_tempo_panel_scrim'),
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onClose,
                    child: ColoredBox(
                      color: surface.scrim.withValues(alpha: 0.35),
                    ),
                  ),
                ),
                // On the stage's side inset, where the footer's tempo starts.
                // Scaled down as one piece in a window too small for it.
                Positioned.fill(
                  child: SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(
                        StageTopBar.sideInset,
                        StageTopBar.height,
                        StageTopBar.sideInset,
                        StageTempoPanelLayer.bottomInset,
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.bottomStart,
                        child: StageTempoPanel(
                          onDone: widget.onClose,
                          onAllSettings: widget.onAllSettings,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The tempo panel (SEG-194): the tempo with minus, plus and Tap tempo, the
/// Count-in and Hear click choices, All loop settings and Done. Each control
/// makes the call the Tempo & click tab makes on [TempoCubit], under the same
/// locks.
class StageTempoPanel extends StatelessWidget {
  /// Creates a [StageTempoPanel].
  const new({required this.onDone, required this.onAllSettings, super.key});

  /// Closes the panel.
  final VoidCallback onDone;

  /// Closes the panel and opens Loop settings on Tempo & click.
  final VoidCallback onAllSettings;

  /// The panel's width.
  static const double width = 820;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final spacing = context.spacing;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: l10n.stageTempoPanelLabel,
      child: Material(
        key: const Key('stage_tempo_panel'),
        color: surface.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: surface.borderStrong),
        ),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: width,
          child: Padding(
            padding: EdgeInsets.all(spacing.xxl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: spacing.xl,
              children: [
                const _TempoSection(),
                const _CountInSection(),
                const _HearClickSection(),
                Row(
                  children: [
                    LoopOutlinedButton(
                      key: const Key('stage_tempo_all_settings'),
                      width: 260,
                      fitLabel: true,
                      label: l10n.stageTempoAllSettings,
                      trailingIcon: LucideIcons.chevronRight,
                      onTap: onAllSettings,
                    ),
                    const Spacer(),
                    LoopOutlinedButton(
                      key: const Key('stage_tempo_done'),
                      width: 125,
                      fitLabel: true,
                      tone: LoopButtonTone.accent,
                      label: l10n.done,
                      onTap: onDone,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A row's heading with its controls under it.
class _Section extends StatelessWidget {
  const new({required this.heading, required this.children});

  final String heading;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: context.spacing.md,
    children: [LoopSectionLabel(heading, fontSize: 22), ...children],
  );
}

/// The tempo facts the panel draws.
typedef _TempoFacts = ({
  double bpm,
  int tsNum,
  int tsDen,
  bool locked,
  bool clockOwns,
  TempoFollowState follow,
});

/// Minus, the tempo, plus, its unit and signature, and Tap tempo, then the
/// line that says a change retimes the loops or why the tempo is locked.
///
/// A step adds or takes 1 BPM from the live tempo, held between 30 and 300.
/// The live tempo lags a set by one engine snapshot, so while it still reads
/// what the last step replaced, the next step adds to that step's result: a
/// held button counts every repeat.
class _TempoSection extends StatefulWidget {
  const new();

  @override
  State<_TempoSection> createState() => _TempoSectionState();
}

class _TempoSectionState extends State<_TempoSection> {
  /// Where a step starts when no tempo is set, as on the Tempo & click tab
  /// and the readout.
  static const double _startingTempo = 120;

  /// How long a step's result stands in for a live tempo that has not
  /// caught up with it.
  static const Duration _pendingFor = Duration(seconds: 1);

  /// The tempo the last step asked for, the live tempo it replaced, and a
  /// stopwatch running since.
  ({double target, double from, Stopwatch age})? _pending;

  void _step(double delta) {
    final looper = context.read<LooperBloc>().state;
    if (tempoLocked(looper)) return;
    final live = _liveTempo(looper);
    final pending = _pending;
    final base =
        pending != null &&
            pending.from == live &&
            pending.age.elapsed < _pendingFor
        ? pending.target
        : live > 0
        ? live
        : _startingTempo;
    final (min, max) = kTempoRange;
    final target = ((base + delta).clamp(min, max) * 100).round() / 100;
    _pending = (target: target, from: live, age: clock.stopwatch()..start());
    unawaited(context.read<TempoCubit>().setTempo(target));
  }

  void _tap() {
    if (tempoLocked(context.read<LooperBloc>().state)) return;
    _pending = null;
    context.read<TempoCubit>().tapTempo();
  }

  static double _liveTempo(LooperState state) =>
      state.transport.tempoSource == TempoSource.none
      ? 0
      : state.transport.tempoBpm;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final spacing = context.spacing;
    final tempo = context.select<LooperBloc, _TempoFacts>((bloc) {
      final state = bloc.state;
      return (
        bpm: _liveTempo(state),
        tsNum: state.transport.tsNum,
        tsDen: state.transport.tsDen,
        locked: tempoLocked(state),
        clockOwns: state.transport.tempoSource == TempoSource.external,
        follow: state.tempoFollow,
      );
    });
    final live = !tempo.locked;
    final (min, max) = kTempoRange;
    final note = tempo.clockOwns
        ? l10n.readoutPanelClock
        : switch (tempo.follow) {
            TempoFollowState.free => null,
            TempoFollowState.retimes => l10n.readoutPanelRetimes,
            TempoFollowState.noGrid => l10n.readoutPanelNoGrid,
            TempoFollowState.noFollower => l10n.readoutPanelNoFollower,
            TempoFollowState.busy => l10n.readoutPanelBusy,
          };
    return _Section(
      heading: l10n.stageTempoHeading,
      children: [
        Opacity(
          key: const Key('stage_tempo_controls'),
          opacity: live ? 1 : surface.disabledOpacity,
          child: Row(
            spacing: spacing.lg,
            children: [
              _StepButton(
                key: const Key('stage_tempo_minus'),
                icon: LucideIcons.minus,
                semanticLabel: l10n.stageTempoSlower,
                onStep: live && (tempo.bpm <= 0 || tempo.bpm > min)
                    ? () => _step(-1)
                    : null,
              ),
              SizedBox(
                width: 196,
                child: AppText(
                  tempo.bpm > 0 ? tempo.bpm.toStringAsFixed(1) : '—',
                  key: const Key('stage_tempo_figure'),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  style: TextStyle(
                    color: surface.textPrimary,
                    fontSize: 64,
                    fontFamily: SurfaceTheme.monoFont,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    height: 1,
                  ),
                ),
              ),
              _StepButton(
                key: const Key('stage_tempo_plus'),
                icon: LucideIcons.plus,
                semanticLabel: l10n.stageTempoFaster,
                onStep: live && tempo.bpm < max ? () => _step(1) : null,
              ),
              Expanded(
                child: AppText(
                  '${l10n.stageBpmUnit} · '
                  '${timeSignatureLabel(tempo.tsNum, tempo.tsDen)}',
                  key: const Key('stage_tempo_unit'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: surface.textSecondary,
                    fontSize: 22,
                    height: 1,
                  ),
                ),
              ),
              LoopOutlinedButton(
                key: const Key('stage_tempo_tap'),
                width: 190,
                height: _StepButton.size,
                fitLabel: true,
                label: l10n.loopTempoTap,
                onTap: live ? _tap : null,
              ),
            ],
          ),
        ),
        if (note != null)
          AppText(
            note,
            key: const Key('stage_tempo_note'),
            style: TextStyle(
              // Amber for what a change is about to do; a lock is a plain
              // statement.
              color:
                  !tempo.clockOwns && tempo.follow == TempoFollowState.retimes
                  ? surface.warning
                  : surface.textSecondary,
              fontSize: 20,
              height: 1.2,
            ),
          ),
      ],
    );
  }
}

/// A tempo step: one step on a tap, and while held one more every
/// [repeatEvery] after [repeatDelay], the readout's timing. The encoder's
/// press steps once.
class _StepButton extends StatefulWidget {
  const new({
    required this.icon,
    required this.semanticLabel,
    required this.onStep,
    super.key,
  });

  /// The button's side.
  static const double size = 76;

  /// How long a hold waits before it repeats.
  static const Duration repeatDelay = Duration(milliseconds: 400);

  /// How often a hold repeats.
  static const Duration repeatEvery = Duration(milliseconds: 100);

  final IconData icon;
  final String semanticLabel;

  /// One step; null while the tempo cannot move that way.
  final VoidCallback? onStep;

  @override
  State<_StepButton> createState() => _StepButtonState();
}

class _StepButtonState extends State<_StepButton> {
  Timer? _hold;

  /// Whether the hold in progress has stepped, so its release adds no step.
  bool _repeated = false;

  void _down(PointerDownEvent _) {
    _repeated = false;
    _hold?.cancel();
    if (widget.onStep == null) return;
    _hold = Timer(_StepButton.repeatDelay, () {
      _repeat();
      _hold = Timer.periodic(_StepButton.repeatEvery, (_) => _repeat());
    });
  }

  void _repeat() {
    final step = widget.onStep;
    if (!mounted || step == null) return _stop();
    _repeated = true;
    step();
  }

  void _stop() {
    _hold?.cancel();
    _hold = null;
  }

  /// The release. The tap it makes, if it makes one, runs later in this
  /// same pointer event, and reads [_repeated]; after it the hold is over,
  /// so the encoder's next press steps.
  void _up(PointerUpEvent _) {
    _stop();
    if (_repeated) scheduleMicrotask(() => _repeated = false);
  }

  /// A cancelled touch makes no tap.
  void _cancel(PointerCancelEvent _) {
    _stop();
    _repeated = false;
  }

  /// A finger that slides off the button ends the hold.
  void _move(PointerMoveEvent event) {
    final box = context.findRenderObject();
    if (box is RenderBox &&
        !(Offset.zero & box.size).contains(event.localPosition)) {
      _stop();
    }
  }

  /// The tap that ends a touch, or the encoder's press.
  void _tap() {
    if (_repeated) {
      _repeated = false;
      return;
    }
    widget.onStep?.call();
  }

  @override
  void didUpdateWidget(_StepButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A lock or the range's end that lands mid-hold ends the hold.
    if (widget.onStep == null) _stop();
  }

  @override
  void dispose() {
    _hold?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: _down,
    onPointerMove: _move,
    onPointerUp: _up,
    onPointerCancel: _cancel,
    child: LoopOutlinedButton(
      width: _StepButton.size,
      height: _StepButton.size,
      icon: widget.icon,
      semanticLabel: widget.semanticLabel,
      onTap: widget.onStep == null ? null : _tap,
    ),
  );
}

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
    return _Section(
      heading: l10n.loopTempoCountIn,
      children: [
        LoopChoiceRow<int>(
          values: kCountInBarOptions,
          labelOf: (bars) => countInLabels(l10n)[bars]!,
          keyOf: (bars) => Key('stage_count_in_$bars'),
          selected: start.confirmed?.countInBars,
          enabled: canEdit,
          onSelected: (bars) =>
              unawaited(context.read<TempoCubit>().setCountInBars(bars)),
          width: _choiceRowWidth(context),
          height: _choiceHeight,
          gap: context.spacing.sm,
          fontSize: _choiceFontSize,
        ),
        if (!canEdit)
          _RowNote(
            start.snapshot == null
                ? l10n.recordStartUnavailable
                : l10n.recordStartCaptureLocked,
            key: const Key('stage_count_in_disabled_reason'),
          )
        else if (start.confirmed?.soundStart ?? false)
          _RowNote(
            l10n.loopTempoCountInSoundNote,
            key: const Key('stage_count_in_sound_note'),
          ),
      ],
    );
  }
}

typedef _RecordStartFacts = ({
  RecordStartSettings? confirmed,
  RecordStartSnapshot? snapshot,
});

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
    return _Section(
      heading: l10n.loopTempoHearClick,
      children: [
        LoopChoiceRow<ClickMode>(
          values: kHearClickChoices,
          labelOf: (mode) => hearClickLabel(l10n, mode),
          keyOf: (mode) => Key('stage_click_${mode.name}'),
          selected: click.confirmed,
          enabled: canEdit,
          onSelected: (mode) =>
              unawaited(context.read<TempoCubit>().setClickMode(mode)),
          width: _choiceRowWidth(context),
          height: _choiceHeight,
          gap: context.spacing.sm,
          fontSize: _choiceFontSize,
        ),
        if (!canEdit)
          _RowNote(
            click.snapshot == null
                ? l10n.clickModeUnavailable
                : l10n.clickModeCaptureLocked,
            key: const Key('stage_click_disabled_reason'),
          ),
      ],
    );
  }
}

typedef _ClickFacts = ({ClickMode? confirmed, ClickModeSnapshot? snapshot});

/// The choice rows' button height and label size.
const double _choiceHeight = 64;
const double _choiceFontSize = 22;

/// The panel's width inside its padding, which a choice row fills.
double _choiceRowWidth(BuildContext context) =>
    StageTempoPanel.width - 2 * context.spacing.xxl;

/// The sentence under a choice row.
class _RowNote extends StatelessWidget {
  const new(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => AppText(
    text,
    style: TextStyle(
      color: context.surface.textSecondary,
      fontSize: 20,
      height: 1.2,
    ),
  );
}
