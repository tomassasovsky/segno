import 'dart:ui' show lerpDouble;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/stage_lock_cubit.dart';
import 'package:segno/looper/view/foot_mode_view.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/looper/view/stage_top_bar.dart';
import 'package:segno/notices/notices.dart' show noticeTextWidth;
import 'package:segno/theme/theme.dart';

/// The stage's touch lock while it is on (SEG-228, `STAGE / Menu and Lock`):
/// a layer under the band that takes every touch on the stage and does
/// nothing with it but show how to unlock. The band shields its own
/// readouts, folds Menu away and turns Lock into the unlock button.
///
/// A foot view still covers the whole screen, band and all, so over one the
/// layer covers the screen and draws the lock button in the band's corner.
///
/// The footswitches, the encoder and the keyboard never arrive as touches,
/// so they pass the layer untouched.
class StageLockLayer extends StatelessWidget {
  /// Creates a [StageLockLayer].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final lock = context.watch<StageLockCubit>().state;
    final footView = context.select<ControlCubit, bool>(
      (cubit) =>
          !cubit.state.mode.isPlateState && !footModeOnStage(cubit.state.mode),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        if (lock.locked)
          Positioned.fill(
            top: footView ? 0 : StageTopBar.height,
            child: _LockedFocus(
              child: GestureDetector(
                key: const Key('stage_lock_shield'),
                behavior: HitTestBehavior.opaque,
                onTapDown: (_) => context.read<StageLockCubit>().touched(),
                onPanDown: (_) => context.read<StageLockCubit>().touched(),
                onSecondaryTapDown: (_) =>
                    context.read<StageLockCubit>().touched(),
                child: const SizedBox.expand(),
              ),
            ),
          ),
        // `Touch the stage`: centred, 40 above the foot of the stage; it
        // fades in and out in the motion's 160 ms.
        Positioned(
          left: 0,
          right: 0,
          bottom: 40,
          child: IgnorePointer(
            child: AnimatedOpacity(
              opacity: lock.locked && lock.hint ? 1 : 0,
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOut,
              child: const Center(child: _UnlockHint()),
            ),
          ),
        ),
        if (lock.locked && footView)
          const Positioned(
            top: 0,
            right: StageTopBar.bandInset,
            height: StageTopBar.height,
            child: Center(child: StageLockButton()),
          ),
      ],
    );
  }
}

/// Holds focus while the stage is locked, so an encoder press shows how to
/// unlock instead of opening Settings over the locked stage. A turn still
/// reaches the volume: the layer takes no [StageEncoderTurnIntent].
class _LockedFocus extends StatefulWidget {
  const new({required this.child});

  final Widget child;

  @override
  State<_LockedFocus> createState() => _LockedFocusState();
}

class _LockedFocusState extends State<_LockedFocus> {
  final FocusNode _focus = FocusNode(debugLabel: 'locked stage');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Actions(
    actions: <Type, Action<Intent>>{
      StageEncoderPressIntent: CallbackAction<StageEncoderPressIntent>(
        onInvoke: (_) => context.read<StageLockCubit>().touched(),
      ),
    },
    child: Focus(focusNode: _focus, child: widget.child),
  );
}

class _UnlockHint extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: context.stagePalette.toast,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: context.stagePalette.edge, width: 2),
    ),
    child: Padding(
      // The board's 16 by 24 inside the 2 px edge.
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
      child: AppText(
        context.l10n.stageLockedHint,
        key: const Key('stage_lock_hint'),
        maxLines: 1,
        style: TextStyle(
          fontFamily: SurfaceTheme.displayFont,
          color: context.stagePalette.ink,
          fontSize: 22,
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
  );
}

/// The band's lock button (`STAGE / Top band`, `Top band: icon Lock`): one
/// button through every state of the lock, so each state morphs into the
/// next and nothing cross-fades.
///
/// - Unlocked: a 64 px icon button like Menu. A tap locks.
/// - Locked: a white 64 px square with the dark padlock.
/// - Held: the square grows to its left into a pill just wide enough for
///   the padlock and `Hold to unlock`, with 20 of padding each side,
///   on the band's button colour with a white edge, in 160 ms. A white fill
///   runs left to right over one second, and the padlock and the words turn
///   dark where it covers them. A full hold unlocks; letting go early drains
///   the fill in 150 ms and then the pill shrinks back to the square.
///
/// With reduced motion each change of shape and colour is instant; the fill
/// still shows the second the hold takes.
class StageLockButton extends StatefulWidget {
  /// Creates a [StageLockButton].
  const new({this.opened, super.key});

  /// Told how far the held pill is open, 0 to 1, as it moves: the band
  /// fades the loop mode the pill grows over.
  final ValueNotifier<double>? opened;

  /// How long the hold takes.
  static const Duration holdTime = Duration(seconds: 1);

  /// The button's side, unlocked and locked: the band buttons' 64.
  static const double size = 64;

  /// The pill's padding each side of the padlock and words: the board's 20.
  static const double heldPadding = 20;

  /// The held pill's width: just wide enough for the padlock, its 12 gap
  /// and the words, with [heldPadding] each side.
  static double heldWidthOf(BuildContext context) =>
      heldPadding +
      28 +
      12 +
      noticeTextWidth(
        context,
        context.l10n.stageLockedHold,
        _LockFace.labelStyle(context),
      ) +
      heldPadding;

  /// How long a change of shape or colour takes: the band's 160 ms.
  static const Duration morph = Duration(milliseconds: 160);

  /// How long the fill takes to drain when the finger lifts early.
  static const Duration drain = Duration(milliseconds: 150);

  @override
  State<StageLockButton> createState() => _StageLockButtonState();
}

class _StageLockButtonState extends State<StageLockButton>
    with TickerProviderStateMixin {
  late final StageLockCubit _cubit = context.read<StageLockCubit>();

  /// 0 unlocked, 1 locked: the dark icon button turning white.
  late final AnimationController _locked = AnimationController(
    vsync: this,
    duration: StageLockButton.morph,
    value: _cubit.state.locked ? 1 : 0,
  );

  /// 0 the square, 1 the held pill.
  late final AnimationController _expand = AnimationController(
    vsync: this,
    duration: StageLockButton.morph,
  );

  /// The hold's share of its second: the white fill.
  late final AnimationController _hold = AnimationController(
    vsync: this,
    duration: StageLockButton.holdTime,
    reverseDuration: StageLockButton.drain,
  )..addStatusListener(_holdStatus);

  /// The pressed fill of the unlocked button: on at once, easing back.
  late final AnimationController _pressed = AnimationController(
    vsync: this,
    duration: StageLockButton.morph,
  );

  late final CurvedAnimation _lockedCurve = CurvedAnimation(
    parent: _locked,
    curve: Curves.easeOut,
  );

  late final CurvedAnimation _expandCurve = CurvedAnimation(
    parent: _expand,
    curve: Curves.easeOut,
  )..addListener(_tellOpened);

  void _tellOpened() => widget.opened?.value = _expandCurve.value;

  /// Whether a finger holds the locked button.
  bool _holding = false;

  bool get _reduced => MediaQuery.disableAnimationsOf(context);

  void _holdStatus(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.completed) {
      _cubit.unlock();
    } else if (status == AnimationStatus.dismissed && !_holding) {
      _shrink();
    }
  }

  void _shrink() {
    if (_reduced) {
      _expand.value = 0;
    } else {
      _expand.reverse();
    }
  }

  void _lockChanged(StageLockState state) {
    _holding = false;
    if (_reduced) {
      _locked.value = state.locked ? 1 : 0;
      _expand.value = 0;
      _hold.value = 0;
    } else if (state.locked) {
      _locked.forward();
    } else {
      // A full hold: the white pill shrinks back and darkens into Lock.
      _locked.reverse();
      _expand.reverse();
      _hold.reverse();
    }
  }

  void _down() {
    if (!mounted) return;
    if (!_cubit.state.locked) {
      _pressed.value = 1;
      return;
    }
    _holding = true;
    if (_reduced) {
      _expand.value = 1;
    } else {
      _expand.forward();
    }
    _hold.forward();
  }

  /// Drains the fill when the finger lifts early; the pill shrinks once it
  /// is empty. After a full hold the stage is already unlocked.
  void _up() {
    // Over a foot view a full hold removes the button before the lift.
    if (!mounted) return;
    if (!_cubit.state.locked) {
      _pressed.animateBack(0, duration: StageLockButton.morph);
      return;
    }
    _holding = false;
    if (_reduced) {
      _hold.value = 0;
      _expand.value = 0;
    } else if (_hold.isDismissed) {
      _shrink();
    } else {
      _hold.reverse();
    }
  }

  @override
  void dispose() {
    _lockedCurve.dispose();
    _expandCurve.dispose();
    _locked.dispose();
    _expand.dispose();
    _hold.dispose();
    _pressed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locked = context.select<StageLockCubit, bool>(
      (cubit) => cubit.state.locked,
    );
    final label = l10n.stageLockedHold;
    // Measured here, not in every frame of the motion.
    final heldWidth = StageLockButton.heldWidthOf(context);
    final face = AnimatedBuilder(
      animation: Listenable.merge([_locked, _expand, _hold, _pressed]),
      builder: (context, _) => _LockFace(
        locked: _lockedCurve.value,
        expand: _expandCurve.value,
        hold: _hold.value,
        pressed: _pressed.value,
        label: label,
        heldWidth: heldWidth,
      ),
    );
    // Raw pointer events, not a gesture: a long-press handler further up
    // would win the arena partway through the hold and cancel it.
    final listener = Listener(
      key: Key(locked ? 'stage_unlock' : 'stage_lock'),
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => _down(),
      onPointerUp: (_) => _up(),
      onPointerCancel: (_) => _up(),
      child: locked
          ? Semantics(
              container: true,
              button: true,
              label: l10n.a11yStageUnlock,
              onLongPress: _cubit.unlock,
              child: ExcludeSemantics(child: face),
            )
          : FocusableTapTarget(
              semanticLabel: l10n.stageLock,
              borderRadius: 14,
              onTap: _cubit.lock,
              child: face,
            ),
    );
    return BlocListener<StageLockCubit, StageLockState>(
      listenWhen: (before, now) => before.locked != now.locked,
      listener: (_, state) => _lockChanged(state),
      child: listener,
    );
  }
}

/// The lock button's look at one point of its motion: [locked], [expand],
/// [hold] and [pressed] each run from 0 to 1.
class _LockFace extends StatelessWidget {
  const new({
    required this.locked,
    required this.expand,
    required this.hold,
    required this.pressed,
    required this.label,
    required this.heldWidth,
  });

  final double locked;
  final double expand;
  final double hold;
  final double pressed;
  final String label;

  /// The pill's width once open.
  final double heldWidth;

  /// The pill's words: the board's 24/800.
  static TextStyle labelStyle(BuildContext context) => TextStyle(
    color: context.stagePalette.ink,
    fontSize: 24,
    fontWeight: FontWeight.w800,
  );

  @override
  Widget build(BuildContext context) {
    final width = lerpDouble(StageLockButton.size, heldWidth, expand)!;
    final ground = Color.lerp(
      Color.lerp(
        Color.lerp(
          context.stagePalette.button,
          context.stagePalette.buttonPressed,
          pressed,
        ),
        context.stagePalette.ink,
        locked,
      ),
      context.stagePalette.button,
      expand,
    )!;
    final edge = Color.lerp(
      Color.lerp(
        Color.lerp(
          context.stagePalette.edge,
          context.stagePalette.edgePressed,
          pressed,
        ),
        context.stagePalette.ink,
        locked,
      ),
      context.stagePalette.ink,
      expand,
    )!;
    // The padlock and the words: white on the dark pill, dark on white.
    final open = Color.lerp(
      Color.lerp(context.stagePalette.ink, context.stagePalette.band, locked),
      context.stagePalette.ink,
      expand,
    )!;
    return SizedBox(
      width: width,
      height: StageLockButton.size,
      child: CustomPaint(
        painter: _LockGroundPainter(
          ground: ground,
          edge: edge,
          fill: hold,
          stagePalette: context.stagePalette,
        ),
        child: ShaderMask(
          // Where the fill has reached, the content is dark.
          blendMode: BlendMode.srcIn,
          shaderCallback: (bounds) => LinearGradient(
            colors: [
              context.stagePalette.band,
              context.stagePalette.band,
              open,
              open,
            ],
            stops: [0, hold, hold, 1],
          ).createShader(bounds),
          child: ClipRRect(
            borderRadius: const BorderRadius.all(Radius.circular(12)),
            child: OverflowBox(
              alignment: Alignment.centerLeft,
              minWidth: 0,
              maxWidth: double.infinity,
              child: Padding(
                // The square centres the 28 px padlock; the pill sets it 20
                // in, the board's padding.
                padding: EdgeInsets.only(left: lerpDouble(18, 20, expand)!),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 12,
                  children: [
                    StageGlyphView(
                      glyph: StageGlyph.lock,
                      color: context.stagePalette.ink,
                      stroke: lerpDouble(2, 2.4, locked)!,
                    ),
                    // Only while the pill opens: the square has no words.
                    if (expand > 0)
                      Opacity(
                        opacity: expand,
                        child: AppText(
                          label,
                          key: const Key('stage_unlock_label'),
                          maxLines: 1,
                          style: labelStyle(context),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The lock button's ground, its white hold fill from the left to [fill] of
/// the width, and its 2 px edge, at radius 12.
class _LockGroundPainter extends CustomPainter {
  const new({
    required this.ground,
    required this.edge,
    required this.fill,
    required this.stagePalette,
  });

  final StagePalette stagePalette;

  final Color ground;
  final Color edge;
  final double fill;

  @override
  void paint(Canvas canvas, Size size) {
    final shape = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(12),
    );
    canvas
      ..save()
      ..clipRRect(shape)
      ..drawRect(Offset.zero & size, Paint()..color = ground)
      ..drawRect(
        Offset.zero & Size(size.width * fill, size.height),
        Paint()..color = stagePalette.ink,
      )
      ..restore()
      ..drawRRect(
        shape.deflate(1),
        Paint()
          ..color = edge
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
  }

  @override
  bool shouldRepaint(_LockGroundPainter old) =>
      old.ground != ground ||
      old.edge != edge ||
      old.fill != fill ||
      old.stagePalette != stagePalette;
}
