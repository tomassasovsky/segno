import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/stage_lock_cubit.dart';
import 'package:segno/looper/view/foot_mode_view.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/looper/view/stage_top_bar.dart';
import 'package:segno/theme/theme.dart';

/// The stage's touch lock while it is on (SEG-228, `STAGE / Menu and Lock`):
/// a layer under the band that takes every touch on the stage and does
/// nothing with it but show how to unlock. The band shields its own
/// readouts and draws the unlock button in place of Menu and Lock.
///
/// A foot view still covers the whole screen, band and all, so over one the
/// layer covers the screen and draws the unlock button in the band's corner.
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
          cubit.state.mode.hasFootView && !footModeOnStage(cubit.state.mode),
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
            child: Center(child: StageUnlockButton()),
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
      color: StagePalette.toast,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: StagePalette.edge, width: 2),
    ),
    child: Padding(
      // The board's 16 by 24 inside the 2 px edge.
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
      child: AppText(
        context.l10n.stageLockedHint,
        key: const Key('stage_lock_hint'),
        maxLines: 1,
        style: const TextStyle(
          color: StagePalette.ink,
          fontSize: 22,
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
  );
}

/// The lock button while locked: white, `Locked · hold to unlock`. A hold
/// fills it with sky from the left over one second and then unlocks, the
/// label reading `Keep holding` meanwhile; letting go early empties it in
/// 150 ms and it stays locked.
class StageUnlockButton extends StatefulWidget {
  /// Creates a [StageUnlockButton].
  const new({super.key});

  /// How long the hold takes.
  static const Duration holdTime = Duration(seconds: 1);

  @override
  State<StageUnlockButton> createState() => _StageUnlockButtonState();
}

class _StageUnlockButtonState extends State<StageUnlockButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _hold = AnimationController(
    vsync: this,
    duration: StageUnlockButton.holdTime,
    reverseDuration: const Duration(milliseconds: 150),
  )..addStatusListener(_holdStatus);

  /// Whether a finger is on the button: the label says `Keep holding`.
  bool _holding = false;

  void _holdStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted) {
      context.read<StageLockCubit>().unlock();
    }
  }

  void _press() {
    setState(() => _holding = true);
    _hold.forward();
  }

  /// Empties the fill when the finger lifts early. After a full hold the
  /// button is already gone, and the lift that follows does nothing.
  void _release() {
    if (!mounted) return;
    setState(() => _holding = false);
    _hold.reverse();
  }

  @override
  void dispose() {
    _hold.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    const radius = BorderRadius.all(Radius.circular(16));
    return Semantics(
      button: true,
      label: l10n.a11yStageUnlock,
      onLongPress: () => context.read<StageLockCubit>().unlock(),
      child: ExcludeSemantics(
        // Raw pointer events, not a gesture: a long-press handler further up
        // would win the arena partway through the hold and cancel it.
        child: Listener(
          key: const Key('stage_unlock'),
          behavior: HitTestBehavior.opaque,
          onPointerDown: (_) => _press(),
          onPointerUp: (_) => _release(),
          onPointerCancel: (_) => _release(),
          child: ClipRRect(
            borderRadius: radius,
            child: AnimatedBuilder(
              animation: _hold,
              builder: (context, child) => CustomPaint(
                painter: _HoldFillPainter(share: _hold.value),
                child: child,
              ),
              child: SizedBox(
                height: 72,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 22),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 12,
                    children: [
                      const StageGlyphView(
                        glyph: StageGlyph.lock,
                        color: StagePalette.band,
                        size: 30,
                        stroke: 2.4,
                      ),
                      // The label changes in place: its width eases and the
                      // words cross-fade.
                      AnimatedSize(
                        duration: const Duration(milliseconds: 160),
                        curve: Curves.easeOut,
                        alignment: Alignment.centerLeft,
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 160),
                          child: AppText(
                            _holding
                                ? l10n.stageLockedKeepHolding
                                : l10n.stageLockedHold,
                            key: ValueKey(_holding),
                            maxLines: 1,
                            style: const TextStyle(
                              color: StagePalette.band,
                              fontSize: 22,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The button's white ground, filled with sky from the left to [share].
class _HoldFillPainter extends CustomPainter {
  const new({required this.share});

  final double share;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..drawRect(Offset.zero & size, Paint()..color = StagePalette.ink)
      ..drawRect(
        Offset.zero & Size(size.width * share, size.height),
        Paint()..color = StagePalette.hold,
      );
  }

  @override
  bool shouldRepaint(_HoldFillPainter old) => old.share != share;
}
