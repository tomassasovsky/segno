import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/appliance/visible_area.dart';
import 'package:segno/appliance/visible_area_fit.dart';
import 'package:segno/common/system_glyphs.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/touch_calibration/cubit/touch_calibration_cubit.dart';
import 'package:segno/settings/touch_calibration/view/touch_calibration_failure_label.dart';
import 'package:segno/settings/touch_calibration/view/visible_area_step.dart';
import 'package:segno/theme/theme.dart';

/// The main display's calibration, on the whole panel: the part of it the
/// metal leaves visible (SysVisibleArea), then its touch.
class MainCalibrationView extends StatelessWidget {
  /// Creates a [MainCalibrationView].
  const new({required this.onCancel, super.key});

  /// Leaves, putting the previous calibration back.
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<TouchCalibrationCubit>();
    final (:finding, :ready, :area) = context
        .select<
          TouchCalibrationCubit,
          ({bool finding, bool ready, VisibleArea area})
        >(
          (cubit) => (
            finding:
                cubit.state.phase == .loading || cubit.state.phase == .area,
            ready: cubit.state.phase == .area,
            area: cubit.state.area,
          ),
        );
    return Scaffold(
      backgroundColor: context.systemPalette.ground,
      // One step fades into the next (the Setup motion board's 120 ms page
      // cross-fade).
      body: AnimatedSwitcher(
        duration: kSystemPageFade,
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeOut,
        layoutBuilder: (current, previous) =>
            Stack(fit: StackFit.expand, children: [...previous, ?current]),
        child: finding
            ? VisibleAreaStep(
                key: const Key('visible_area_step'),
                area: area,
                metrics: VisibleAreaMetrics.stage,
                onChanged: ready ? cubit.setArea : null,
                onCancel: onCancel,
                onNext: ready ? cubit.areaSeen : null,
              )
            : MainTouchCalibration(onCancel: onCancel),
      ),
    );
  }
}

/// The main display's touch calibration: the corner targets with the
/// instruction in the middle (SysCalibrate), then drawing anywhere to try it
/// (SysCalibrateTest). The middle is drawn as the app will be, inside the
/// visible area being tried; the targets, the dots and the taps are in the
/// panel's own coordinates.
class MainTouchCalibration extends StatefulWidget {
  /// Creates a [MainTouchCalibration].
  const new({required this.onCancel, super.key});

  /// Leaves, putting the previous calibration back.
  final VoidCallback onCancel;

  /// How far apart the dots of a drawn line are.
  static const double dotSpacing = 32;

  /// How many dots a drawn line keeps.
  static const int dotTrail = 40;

  @override
  State<MainTouchCalibration> createState() => _MainTouchCalibrationState();
}

class _MainTouchCalibrationState extends State<MainTouchCalibration> {
  /// The dots drawn while testing, in screen pixels.
  final List<Offset> _dots = [];

  void _down(PointerEvent event, Size screen) {
    final cubit = context.read<TouchCalibrationCubit>();
    switch (cubit.state.phase) {
      case .capture:
        // Global, so through no transform: the matrix maps onto the panel.
        cubit.tap((
          x: event.position.dx / screen.width,
          y: event.position.dy / screen.height,
        ));
      case .test:
        setState(() => _dot(event.localPosition, force: true));
      case .loading ||
          .area ||
          .applying ||
          .saving ||
          .reverting ||
          .kept ||
          .reverted ||
          .failed ||
          .refused:
        return;
    }
  }

  void _move(PointerEvent event) {
    if (context.read<TouchCalibrationCubit>().state.phase != .test) return;
    setState(() => _dot(event.localPosition));
  }

  /// Adds a dot at [at] when it is a dot's spacing from the last one.
  void _dot(Offset at, {bool force = false}) {
    if (!force &&
        _dots.isNotEmpty &&
        (_dots.last - at).distance < MainTouchCalibration.dotSpacing) {
      return;
    }
    _dots.add(at);
    if (_dots.length > MainTouchCalibration.dotTrail) _dots.removeAt(0);
  }

  void _startAgain() {
    setState(_dots.clear);
    context.read<TouchCalibrationCubit>().restart();
  }

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<TouchCalibrationCubit>();
    final state = context.watch<TouchCalibrationCubit>().state;
    // The test's middle stays through Keep, a revert and the close that
    // follows: going back to the targets there would look like a new
    // capture. After a failure the middle keeps saying what failed instead.
    final testing = switch (state.phase) {
      _ when state.failure != null => false,
      .test || .saving || .reverting || .kept || .reverted => true,
      _ => false,
    };
    // A failure or a refusal says so over a clear screen, with no targets.
    final targeting = switch (state.phase) {
      .capture || .applying => true,
      _ => false,
    };
    final targets = state.targets;
    return ColoredBox(
      color: context.systemPalette.ground,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final screen = constraints.biggest;
          return Stack(
            children: [
              Positioned.fill(
                child: Listener(
                  key: const Key('touch_calibration_area'),
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (event) => _down(event, screen),
                  onPointerMove: _move,
                ),
              ),
              if (testing)
                for (final dot in _dots)
                  Positioned(
                    left: dot.dx - 13,
                    top: dot.dy - 13,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        key: const Key('touch_calibration_dot'),
                        decoration: BoxDecoration(
                          color: context.systemPalette.sky,
                          shape: BoxShape.circle,
                        ),
                        child: const SizedBox.square(dimension: 26),
                      ),
                    ),
                  )
              else if (targeting)
                for (var i = 0; i < targets.length; i++)
                  Positioned(
                    left: targets[i].x * screen.width - _Target.span / 2,
                    top: targets[i].y * screen.height - _Target.span / 2,
                    child: _Target(
                      progress: state.phase != .capture
                          ? i < state.step
                                ? _TargetProgress.done
                                : _TargetProgress.todo
                          : i < state.step
                          ? _TargetProgress.done
                          : i == state.step
                          ? _TargetProgress.now
                          : _TargetProgress.todo,
                    ),
                  ),
              // The capture's middle fades into the test's (the Setup
              // motion board's 120 ms page cross-fade).
              // Keyed: the targets before it come and go, and without a key
              // the switcher would be rebuilt in a target's place.
              Positioned.fill(
                key: const Key('touch_calibration_middle'),
                child: VisibleAreaFit(
                  area: state.area,
                  child: AnimatedSwitcher(
                    duration: kSystemPageFade,
                    switchInCurve: Curves.easeOut,
                    switchOutCurve: Curves.easeOut,
                    layoutBuilder: (current, previous) =>
                        Stack(children: [...previous, ?current]),
                    child: Padding(
                      key: ValueKey(testing),
                      padding: EdgeInsets.only(
                        top: (testing ? 560 : 400) * screen.height / 1080,
                      ),
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: testing
                            ? _TestMiddle(
                                // Shown while it counts; after Keep or a
                                // revert there is no time left to tell.
                                secondsLeft: state.phase == .test
                                    ? state.secondsLeft
                                    : null,
                                onStartAgain: _startAgain,
                                onKeep: cubit.keep,
                              )
                            : _CaptureMiddle(
                                state: state,
                                onCancel: widget.onCancel,
                                onStartAgain: _startAgain,
                              ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// The instruction, the step and Cancel, while the targets are tapped; or
/// what failed, with Start again beside Cancel.
class _CaptureMiddle extends StatelessWidget {
  const new({
    required this.state,
    required this.onCancel,
    required this.onStartAgain,
  });

  final TouchCalibrationState state;
  final VoidCallback onCancel;
  final VoidCallback onStartAgain;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final failure = state.failure;
    final heading = switch (state.phase) {
      _ when failure != null => touchCalibrationFailureLabel(l10n, failure),
      .capture when state.fitFailed => l10n.touchCalibrationFitFailed,
      .refused => l10n.operationBusy(state.busyKind?.name ?? 'other'),
      _ => l10n.touchCalibrationInstruction,
    };
    final capturing = state.phase == .capture && state.target != null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 20,
      children: [
        AppText(
          heading,
          key: const Key('touch_calibration_heading'),
          textAlign: TextAlign.center,
          style: TextStyle(
            color: context.stagePalette.ink,
            fontSize: 48,
            fontWeight: FontWeight.w700,
          ),
        ),
        // The step's line keeps its height, so Cancel does not move.
        Opacity(
          opacity: capturing ? 1 : 0,
          child: AppText(
            l10n.touchCalibrationStep(state.step + 1, state.steps),
            key: const Key('touch_calibration_step'),
            style: TextStyle(color: context.stagePalette.muted, fontSize: 28),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 40),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 16,
            children: [
              SystemButton(
                key: const Key('touch_calibration_cancel'),
                label: l10n.cancel,
                onPressed: onCancel,
              ),
              if (failure != null)
                SystemButton(
                  key: const Key('touch_calibration_restart'),
                  label: l10n.touchCalibrationRestart,
                  primary: true,
                  onPressed: onStartAgain,
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The instruction to draw, Start again and Keep calibration, and what
/// leaving does, while the new calibration is tried.
class _TestMiddle extends StatelessWidget {
  const new({
    required this.secondsLeft,
    required this.onStartAgain,
    required this.onKeep,
  });

  /// Until the old calibration comes back on its own; null hides the line
  /// and keeps its place.
  final int? secondsLeft;
  final VoidCallback onStartAgain;
  final VoidCallback onKeep;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 20,
      children: [
        AppText(
          l10n.touchCalibrationDrawInstruction,
          key: const Key('touch_calibration_heading'),
          textAlign: TextAlign.center,
          style: TextStyle(
            color: context.stagePalette.ink,
            fontSize: 48,
            fontWeight: FontWeight.w700,
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 30),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 16,
            children: [
              SystemButton(
                key: const Key('touch_calibration_restart'),
                label: l10n.touchCalibrationRestart,
                onPressed: onStartAgain,
              ),
              SystemButton(
                key: const Key('touch_calibration_keep'),
                label: l10n.touchCalibrationKeep,
                primary: true,
                onPressed: onKeep,
              ),
            ],
          ),
        ),
        Opacity(
          opacity: secondsLeft == null ? 0 : 1,
          child: AppText(
            l10n.touchCalibrationKeepsOldIn(secondsLeft ?? 0),
            key: const Key('touch_calibration_keeps_old'),
            textAlign: TextAlign.center,
            style: TextStyle(color: context.systemPalette.faint, fontSize: 24),
          ),
        ),
      ],
    );
  }
}

enum _TargetProgress { done, now, todo }

/// A corner target: a check in an ink disc once tapped, the crosshair while
/// it is the one to tap, a small idle ring before.
class _Target extends StatelessWidget {
  const new({required this.progress});

  /// The crosshair's span; every state is centred in it.
  static const double span = 200;

  final _TargetProgress progress;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: SizedBox.square(
        dimension: span,
        child: Center(
          child: switch (progress) {
            _TargetProgress.done => DecoratedBox(
              key: const Key('touch_calibration_done'),
              decoration: BoxDecoration(
                color: context.stagePalette.ink,
                shape: BoxShape.circle,
              ),
              child: SizedBox.square(
                dimension: 56,
                child: Center(
                  child: SystemGlyphIcon(
                    SystemGlyph.check,
                    size: 32,
                    color: context.systemPalette.ground,
                    stroke: 3,
                  ),
                ),
              ),
            ),
            _TargetProgress.now => CustomPaint(
              key: const Key('touch_calibration_target'),
              size: const Size.square(span),
              painter: _CrosshairPainter(stagePalette: context.stagePalette),
            ),
            // The board's 20 px box with a 3 px edge outside it: 26 across,
            // its corners rounded by 10.
            _TargetProgress.todo => Container(
              key: const Key('touch_calibration_todo'),
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: context.systemPalette.line, width: 3),
              ),
            ),
          },
        ),
      ),
    );
  }
}

/// Rings of radius 70 and 34, a dot of 6, and the four arms from the edge to
/// 64 px of the centre's 100, all 3 px in ink.
class _CrosshairPainter extends CustomPainter {
  const new({required this.stagePalette});

  final StagePalette stagePalette;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 200);
    final paint = Paint()
      ..color = stagePalette.ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    const c = Offset(100, 100);
    canvas
      ..drawCircle(c, 70, paint)
      ..drawCircle(c, 34, paint)
      ..drawCircle(c, 6, Paint()..color = stagePalette.ink)
      ..drawLine(const Offset(100, 0), const Offset(100, 64), paint)
      ..drawLine(const Offset(100, 136), const Offset(100, 200), paint)
      ..drawLine(const Offset(0, 100), const Offset(64, 100), paint)
      ..drawLine(const Offset(136, 100), const Offset(200, 100), paint);
  }

  @override
  bool shouldRepaint(_CrosshairPainter oldDelegate) =>
      oldDelegate.stagePalette != stagePalette;
}
