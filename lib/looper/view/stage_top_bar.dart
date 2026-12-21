import 'dart:async';
import 'dart:ui' show lerpDouble;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/common/press_dim.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_speed.dart' show speedFactorLabel;
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/record_timing_cubit.dart';
import 'package:segno/looper/cubit/stage_lock_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_labels.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_page.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/looper/view/stage_lock_layer.dart';
import 'package:segno/looper/view/stage_menu.dart';
import 'package:segno/looper/view/stage_tempo_panel.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/session/session.dart';
import 'package:segno/theme/theme.dart';

/// The stage's top band (SEG-228, `STAGE / Top band`): the session name
/// at the leading edge with the foot mode under it outside Record, then the
/// tempo and the loop mode with its start rule, then Menu and Lock.
///
/// The tempo opens the tempo panel under the band, and the loop mode Loop
/// settings on its Loop mode tab. Sessions, Sound, Instruments, Setup and
/// Record performance are behind the menu button ([StageMenuLayer]).
///
/// Locked, the readouts ignore touches, Menu folds away and Lock turns into
/// the white unlock square, the one way back ([StageLockButton]).
///
/// Each element subscribes to its own slice, so a session rename rebuilds the
/// name and a tempo change the tempo.
class StageTopBar extends StatelessWidget {
  /// Creates a [StageTopBar].
  const new({super.key});

  /// The band's height: the redesign's 112.
  static const double height = 112;

  /// The track run's inset from the screen edges: the pen's 60.
  static const double sideInset = 60;

  /// The band's own inset from the screen edges: the board's 24.
  static const double bandInset = 24;

  /// The narrowest row the band's groups fit at full size. In a narrower
  /// window the row is laid out at this width and scaled down as one piece.
  static const double rowWidth = 1200;

  /// How much the row is scaled in a stage [width] wide.
  static double rowScale(double width) =>
      ((width - 2 * bandInset) / rowWidth).clamp(0, 1).toDouble();

  /// The board's gap between the band's groups.
  static const double _gap = 24;

  @override
  Widget build(BuildContext context) {
    final locked = context.select<StageLockCubit, bool>(
      (cubit) => cubit.state.locked,
    );
    return Container(
      key: const Key('stage_top_bar'),
      height: height,
      decoration: const BoxDecoration(
        color: StagePalette.band,
        border: Border(
          bottom: BorderSide(color: StagePalette.bandRule, width: 2),
        ),
      ),
      child: NoticeBar(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: bandInset),
          child: _NarrowScale(
            child: Row(
              children: [
                Expanded(
                  child: AbsorbPointer(
                    absorbing: locked,
                    child: const Row(
                      children: [
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 6,
                            children: [_StageMessage(), _FootModeChip()],
                          ),
                        ),
                        _LoopSpeed(),
                        SizedBox(width: _gap),
                        _TempoBlock(),
                        SizedBox(width: 20),
                        _LoopModeBlock(),
                      ],
                    ),
                  ),
                ),
                _TrailingButtons(locked: locked),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Menu and Lock (`Top band: icon Lock`). Locking folds Menu away to the
/// right in 160 ms, eased out, while Lock turns white in place
/// ([StageLockButton]); unlocking unfolds it. Menu sits 16 from the loop
/// mode, the board's 24 less its 8, and the white square the full 24. With
/// reduced motion the change is instant.
class _TrailingButtons extends StatelessWidget {
  const new({required this.locked});

  final bool locked;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      TweenAnimationBuilder<double>(
        tween: Tween(end: locked ? 1 : 0),
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : StageLockButton.morph,
        curve: Curves.easeOut,
        builder: (context, folded, menu) =>
            _MenuFold(folded: folded, locked: locked, child: menu!),
        child: const _MenuButton(),
      ),
      const StageLockButton(),
    ],
  );
}

/// Menu at a point of its fold: [folded] 0 is Menu with 16 before it and 10
/// after, 1 is nothing but the 24 before the locked square. Locked, Menu
/// takes no touch, focus or reader: a tap on Menu just after Lock must not
/// open the menu over the locked stage.
class _MenuFold extends StatelessWidget {
  const new({required this.folded, required this.locked, required this.child});

  final double folded;
  final bool locked;
  final Widget child;

  /// Menu's slot unfolded: 16, Menu's 64 and the 10 before Lock.
  static const double _open = 90;

  @override
  Widget build(BuildContext context) {
    final menu = Padding(
      padding: const EdgeInsets.only(left: 16, right: 10),
      child: IgnorePointer(
        ignoring: locked,
        child: ExcludeFocus(
          excluding: locked,
          child: ExcludeSemantics(
            excluding: locked,
            child: Opacity(opacity: 1 - folded, child: child),
          ),
        ),
      ),
    );
    // Unfolded, nothing is clipped, so Menu's focus ring shows.
    return ClipRect(
      clipBehavior: folded == 0 ? Clip.none : Clip.hardEdge,
      child: SizedBox(
        width: lerpDouble(_open, StageTopBar._gap, folded),
        child: OverflowBox(
          alignment: Alignment.centerRight,
          minWidth: 0,
          maxWidth: double.infinity,
          child: menu,
        ),
      ),
    );
  }
}

/// Lays the band's row out at [StageTopBar.rowWidth] and scales it down
/// as one piece in a window narrower than that, so no group overflows or
/// squeezes the name to nothing.
class _NarrowScale extends StatelessWidget {
  const new({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) =>
        constraints.maxWidth >= StageTopBar.rowWidth
        ? child
        : FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: SizedBox(
              width: StageTopBar.rowWidth,
              height: StageTopBar.height,
              child: child,
            ),
          ),
  );
}

/// Under the session name outside Tracks: the foot mode, outlined in its
/// colour, `MUTE MODE`. A tap goes back to Tracks, so a console with no
/// pedal board plugged in can always leave a foot mode.
class _FootModeChip extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final mode = context.select<ControlCubit, InteractionMode>(
      (cubit) => cubit.state.mode,
    );
    if (mode == InteractionMode.record) return const SizedBox.shrink();
    final l10n = context.l10n;
    final color = StagePalette.footMode(mode);
    final label = l10n.stageFootModeChip(footModeName(l10n, mode));
    return FocusableTapTarget(
      key: const Key('stage_foot_mode'),
      semanticLabel: l10n.stageFootModeChipBack(label),
      borderRadius: 8,
      onTap: () => context.read<ControlCubit>().setMode(InteractionMode.record),
      child: PressDim(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: color, width: 2),
          ),
          child: AppText(
            label.toUpperCase(),
            maxLines: 1,
            style: TextStyle(
              color: color,
              fontSize: 22,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.5,
            ),
          ),
        ),
      ),
    );
  }
}

/// What the band's chip calls a foot mode: `Mute`, `Mixer`, `Multiply`.
String footModeName(AppLocalizations l10n, InteractionMode mode) =>
    switch (mode) {
      InteractionMode.record => l10n.readoutFootModeTracks,
      InteractionMode.mute => l10n.actionModeMute,
      InteractionMode.fx => l10n.actionModeFx,
      InteractionMode.custom => l10n.actionModeCustom,
      InteractionMode.mixer => l10n.footMixerTitle,
      InteractionMode.fade => l10n.actionModeFade,
      InteractionMode.reverse => l10n.actionModeReverse,
      InteractionMode.speed => l10n.actionModeSpeed,
      InteractionMode.peel => l10n.actionModePeel,
      InteractionMode.tuner => l10n.actionModeTuner,
      InteractionMode.multiply => l10n.actionModeMultiply,
      InteractionMode.divide => l10n.actionModeDivide,
      InteractionMode.sessions => l10n.actionModeSessions,
    };

/// The menu button: three lines, or the close cross on white while the menu
/// is open (`STAGE / Top band`). It owns the menu's layer, which draws over
/// the stage under the band.
class _MenuButton extends StatefulWidget {
  const new();

  @override
  State<_MenuButton> createState() => _MenuButtonState();
}

class _MenuButtonState extends State<_MenuButton> {
  final OverlayPortalController _menu = OverlayPortalController();

  /// Asks the open menu to run its closing motion.
  final ValueNotifier<int> _closeRequests = ValueNotifier(0);

  /// Whether the menu is open and not on its way out: the button shows the
  /// cross. It turns back as soon as the menu starts to close.
  bool _open = false;

  void _toggle() {
    if (_open) {
      setState(() => _open = false);
      _closeRequests.value++;
    } else if (!_menu.isShowing) {
      setState(() {
        _open = true;
        _menu.show();
      });
    }
  }

  void _closed() {
    if (!mounted) return;
    setState(() {
      _open = false;
      if (_menu.isShowing) _menu.hide();
    });
  }

  @override
  void dispose() {
    _closeRequests.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final open = _open;
    return OverlayPortal(
      controller: _menu,
      overlayChildBuilder: (_) =>
          StageMenuLayer(onClose: _closed, closeRequests: _closeRequests),
      child: _BandButton(
        key: const Key('stage_menu_button'),
        semanticLabel: open ? l10n.stageMenuClose : l10n.stageMenu,
        onTap: _toggle,
        inverted: open,
        // The lines turn into the cross: a quarter turn and a cross-fade in
        // the menu's 160 ms, while the button fills white.
        child: AnimatedSwitcher(
          duration: _BandButton.morph,
          switchInCurve: Curves.easeOut,
          switchOutCurve: Curves.easeOut,
          transitionBuilder: (child, animation) => FadeTransition(
            opacity: animation,
            child: RotationTransition(
              turns: Tween<double>(begin: -0.25, end: 0).animate(animation),
              child: child,
            ),
          ),
          child: open
              ? const StageGlyphView(
                  key: ValueKey('close'),
                  glyph: StageGlyph.close,
                  color: StagePalette.band,
                  stroke: 2.4,
                )
              : const StageGlyphView(
                  key: ValueKey('menu'),
                  glyph: StageGlyph.menu,
                  color: StagePalette.ink,
                ),
        ),
      ),
    );
  }
}

/// A 64-high band button (`STAGE / Top band`): 12 radius, a 2 px edge, white
/// when [inverted], and the board's pressed fill while a finger is on it.
class _BandButton extends StatefulWidget {
  const new({
    required this.semanticLabel,
    required this.onTap,
    required this.child,
    this.inverted = false,
    super.key,
  });

  final String semanticLabel;
  final VoidCallback onTap;
  final Widget child;
  final bool inverted;

  static const double size = 64;

  /// How long the button takes to turn white and back: the menu's 160 ms.
  static const Duration morph = Duration(milliseconds: 160);

  @override
  State<_BandButton> createState() => _BandButtonState();
}

class _BandButtonState extends State<_BandButton> {
  bool _pressed = false;

  void _press(bool pressed) {
    if (mounted && pressed != _pressed) setState(() => _pressed = pressed);
  }

  @override
  Widget build(BuildContext context) {
    final fill = widget.inverted
        ? StagePalette.ink
        : _pressed
        ? StagePalette.buttonPressed
        : StagePalette.button;
    final edge = widget.inverted
        ? StagePalette.ink
        : _pressed
        ? StagePalette.edgePressed
        : StagePalette.edge;
    return Listener(
      onPointerDown: (_) => _press(true),
      onPointerUp: (_) => _press(false),
      onPointerCancel: (_) => _press(false),
      child: FocusableTapTarget(
        semanticLabel: widget.semanticLabel,
        borderRadius: 14,
        onTap: widget.onTap,
        child: AnimatedContainer(
          // A press shows at once; turning white eases.
          duration: _pressed ? Duration.zero : _BandButton.morph,
          curve: Curves.easeOut,
          height: _BandButton.size,
          width: _BandButton.size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: edge, width: 2),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

/// The bar's centre: the session name, or a message in its place (#1562).
///
/// A track's message is said on its column when the column is on screen and
/// free to say it, and here otherwise: the other bank's tracks, and a column
/// that gives its place to a queued action's cue.
class _StageMessage extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final bank = context.select<ControlCubit, int>(
      (cubit) => cubit.state.activeBank,
    );
    // One bit per channel whose card says its own message: an int, so a
    // meter tick that changes none of them rebuilds nothing.
    final cards = context.select<LooperBloc, int>((bloc) {
      final looper = bloc.state;
      var mask = 0;
      for (final track in looper.tracks) {
        final channel = track.channel;
        if (channel ~/ ControlState.tracksPerBank != bank) continue;
        final cue = track.pending || looper.songWaitingSection == channel;
        if (cue) continue;
        mask |= 1 << channel;
      }
      return mask;
    });
    final countingIn = context.select<LooperBloc, bool>((bloc) {
      final transport = bloc.state.transport;
      return transport.countingIn && transport.countInBeatsLeft > 0;
    });
    return NoticeBarMessage(
      fallback: const _CountInOrSessionName(),
      // A count-in shows over a standing must-act message, which comes back
      // when the take starts: the count is over in a few beats.
      fallbackOverMustAct: countingIn,
      trackCards: (channel) => cards & (1 << channel) != 0,
    );
  }
}

/// The centre line with no passing message on it: the beats left of a
/// running count-in (SEG-194), else the session name. The footer names the
/// count-in that is set, so the running count is here, on the line the
/// player reads for what the stage is doing now. The count also shows over
/// a standing must-act message; a passing message takes the line for its
/// time.
class _CountInOrSessionName extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final beatsLeft = context.select<LooperBloc, int>((bloc) {
      final transport = bloc.state.transport;
      return transport.countingIn ? transport.countInBeatsLeft : 0;
    });
    if (beatsLeft <= 0) return const _SessionName();
    return AppText(
      context.l10n.countingInLabel(beatsLeft),
      key: const Key('stage_count_in'),
      textAlign: TextAlign.start,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: context.noticeTheme.barTitle.copyWith(
        color: context.surface.rec,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}

/// The open session's name at the band's leading edge — a readout; the
/// menu's Sessions is the way to the sessions. `Unsaved` while no session
/// is open.
class _SessionName extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final name = context.select<SessionCubit, String?>(
      (cubit) => cubit.state.currentSessionName,
    );
    // The top bar's centre line, which a message takes over in its place.
    return AppText(
      name ?? l10n.sessionUnsaved,
      key: const Key('stage_session_name'),
      textAlign: TextAlign.start,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: context.noticeTheme.barTitle.copyWith(
        color: StagePalette.ink,
        fontSize: 32,
        fontWeight: FontWeight.w700,
      ),
    );
  }
}

/// The tempo slice the band renders. A record, so `context.select` compares
/// it structurally and a per-poll engine tick rebuilds nothing until a drawn
/// fact changes.
typedef _TempoFacts = ({double bpm, bool hasTempo, int tsNum, int tsDen});

/// The band's tempo: `84` large and `BPM · 4/4` under it. The figure reads
/// `—` on the tempo-free path (`TempoSource.none`): drawing `0` over a grid
/// that does not exist would state a wrong fact. A whole tempo has no
/// decimal; a tapped `84.5` keeps it. A tap opens the tempo panel under the
/// band (SEG-194), which sets the tempo, the count-in and the click.
class _TempoBlock extends StatefulWidget {
  const new();

  /// The figure's box, sized for `999.9` at 44, so no tempo moves the band.
  static const double bpmWidth = 132;

  @override
  State<_TempoBlock> createState() => _TempoBlockState();
}

class _TempoBlockState extends State<_TempoBlock> {
  final OverlayPortalController _panel = OverlayPortalController();

  void _openAllSettings() {
    _panel.hide();
    unawaited(openLoopSettings(initial: LoopSettingsTab.tempo));
  }

  static String _figure(double bpm) => bpm == bpm.roundToDouble()
      ? bpm.toStringAsFixed(0)
      : bpm.toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tempo = context.select<LooperBloc, _TempoFacts>((bloc) {
      final transport = bloc.state.transport;
      return (
        bpm: transport.tempoBpm,
        hasTempo: transport.tempoSource != TempoSource.none,
        tsNum: transport.tsNum,
        tsDen: transport.tsDen,
      );
    });
    final bpm = tempo.hasTempo ? _figure(tempo.bpm) : '—';
    final signature = '${tempo.tsNum}/${tempo.tsDen}';
    return OverlayPortal(
      controller: _panel,
      overlayChildBuilder: (_) => StageTempoPanelLayer(
        onClose: _panel.hide,
        onAllSettings: _openAllSettings,
      ),
      child: _BandReadout(
        semanticLabel: l10n.a11yStageTempo(bpm, signature),
        onTap: _panel.show,
        child: Column(
          key: const Key('stage_band_tempo'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            SizedBox(
              width: _TempoBlock.bpmWidth,
              child: AppText(
                bpm,
                key: const Key('stage_band_bpm'),
                textAlign: TextAlign.end,
                maxLines: 1,
                style: const TextStyle(
                  color: StagePalette.ink,
                  fontSize: 44,
                  fontWeight: FontWeight.w800,
                  fontFeatures: [FontFeature.tabularFigures()],
                  height: 1,
                ),
              ),
            ),
            AppText(
              '${l10n.stageBpmUnit} · $signature',
              key: const Key('stage_band_signature'),
              maxLines: 1,
              style: const TextStyle(color: StagePalette.muted, fontSize: 20),
            ),
          ],
        ),
      ),
    );
  }
}

/// `2×` over `Loop speed` while the loop plays at another Speed (SEG-56),
/// before the tempo; nothing at 1×. The boards draw no speed, so it takes the
/// loop mode block's two lines (owner to review, redesign decisions note).
/// Every factor takes the width of the widest, so a change of factor moves
/// nothing, and the marker fades in and out over 160 ms.
class _LoopSpeed extends StatelessWidget {
  const new();

  /// The widest factor, so every factor takes the same width.
  static const String _widest = '8×';

  static const TextStyle _figure = TextStyle(
    color: StagePalette.ink,
    fontSize: 30,
    fontWeight: FontWeight.w800,
    height: 1,
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final speed = context.select<LooperBloc, SpeedFactor>(
      (bloc) => bloc.state.speed,
    );
    final reduce = MediaQuery.disableAnimationsOf(context);
    return AnimatedSwitcher(
      duration: reduce ? Duration.zero : const Duration(milliseconds: 160),
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeOut,
      child: speed == SpeedFactor.normal
          ? const SizedBox.shrink(key: ValueKey(SpeedFactor.normal))
          : Padding(
              key: const Key('stage_band_speed'),
              padding: const EdgeInsetsDirectional.only(start: 24),
              child: Semantics(
                label: '${l10n.stageLoopSpeed} ${speedFactorLabel(speed)}',
                excludeSemantics: true,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    Stack(
                      children: [
                        const Opacity(
                          opacity: 0,
                          child: AppText(_widest, style: _figure),
                        ),
                        AppText(speedFactorLabel(speed), style: _figure),
                      ],
                    ),
                    AppText(
                      l10n.stageLoopSpeed,
                      maxLines: 1,
                      style: const TextStyle(
                        color: StagePalette.muted,
                        fontSize: 20,
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

/// The loop mode in capitals, `MULTI`, with the rule a new take starts on
/// under it, `Starts on the bar`, both against the box's right edge, beside
/// Menu. A tap opens Loop settings on its Loop mode
/// tab (#1653, #1659).
class _LoopModeBlock extends StatelessWidget {
  const new();

  /// The block's width: `Empieza al inicio del loop` at 20.
  static const double width = 260;

  static String startRule(AppLocalizations l10n, RecordTiming timing) =>
      switch (timing) {
        RecordTiming.immediately => l10n.stageStartsImmediately,
        RecordTiming.loopStart => l10n.stageStartsLoopStart,
        RecordTiming.bar => l10n.stageStartsBar,
        RecordTiming.half ||
        RecordTiming.quarter ||
        RecordTiming.eighth ||
        RecordTiming.sixteenth => l10n.stageStartsNote(
          recordTimingLabels(l10n)[timing]!,
        ),
      };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mode = context.select<LooperBloc, LooperMode>(
      (bloc) => bloc.state.transport.looperMode,
    );
    final timing = context.select<RecordTimingCubit, RecordTiming>(
      (cubit) => cubit.state.defaultTiming,
    );
    final label = switch (mode) {
      LooperMode.multi => l10n.looperModeMultiLabel,
      LooperMode.sync => l10n.looperModeSyncLabel,
      LooperMode.song => l10n.looperModeSongLabel,
      LooperMode.band => l10n.looperModeBandLabel,
      LooperMode.free => l10n.looperModeFreeLabel,
    };
    final rule = startRule(l10n, timing);
    return _BandReadout(
      semanticLabel: '${l10n.a11yStageLoopMode(label)}, $rule',
      onTap: () => unawaited(openLoopSettings(initial: LoopSettingsTab.mode)),
      // A fixed box sized for the longest rule in Spanish, so a mode or rule
      // change moves nothing beside it (#1308).
      child: SizedBox(
        key: const Key('stage_band_mode'),
        width: width,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          spacing: 4,
          children: [
            AppText(
              label.toUpperCase(),
              key: const Key('stage_band_mode_name'),
              textAlign: TextAlign.end,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: StagePalette.ink,
                fontSize: 30,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.6,
                height: 1,
              ),
            ),
            AppText(
              rule,
              key: const Key('stage_band_start_rule'),
              textAlign: TextAlign.end,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: StagePalette.muted, fontSize: 20),
            ),
          ],
        ),
      ),
    );
  }
}

/// A band readout as a button (#1653): one encoder stop, as tall as the
/// band's buttons. A press fills it with the band buttons' pressed colour at
/// once and lets go in 160 ms, with no ink ripple.
class _BandReadout extends StatefulWidget {
  const new({
    required this.semanticLabel,
    required this.onTap,
    required this.child,
  });

  final String semanticLabel;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_BandReadout> createState() => _BandReadoutState();
}

class _BandReadoutState extends State<_BandReadout> {
  bool _pressed = false;

  void _press(bool pressed) {
    if (mounted && pressed != _pressed) setState(() => _pressed = pressed);
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => _press(true),
    onPointerUp: (_) => _press(false),
    onPointerCancel: (_) => _press(false),
    child: FocusableTapTarget(
      semanticLabel: widget.semanticLabel,
      borderRadius: 8,
      onTap: widget.onTap,
      child: AnimatedContainer(
        // A press shows at once; letting go eases.
        duration: _pressed ? Duration.zero : _BandButton.morph,
        curve: Curves.easeOut,
        constraints: const BoxConstraints(minHeight: _BandButton.size),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: _pressed
              ? StagePalette.buttonPressed
              : StagePalette.buttonPressed.withValues(alpha: 0),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Align(widthFactor: 1, child: widget.child),
      ),
    ),
  );
}
