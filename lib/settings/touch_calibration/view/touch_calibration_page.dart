import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/appliance/cubit/visible_area_cubit.dart';
import 'package:segno/appliance/display_role.dart';
import 'package:segno/appliance/visible_area.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/touch_calibration/cubit/touch_calibration_cubit.dart';
import 'package:segno/settings/touch_calibration/view/calibration_target.dart';
import 'package:segno/settings/touch_calibration/view/main_calibration_view.dart';
import 'package:segno/settings/touch_calibration/view/touch_calibration_failure_label.dart';
import 'package:segno/settings/touch_calibration/view/visible_area_step.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';
import 'package:touch_calibration_repository/touch_calibration_repository.dart';

/// What the page that opened a calibration has to tell once it closes. A
/// calibration the player left tells nothing.
enum TouchCalibrationResult {
  /// The new calibration was kept.
  kept,

  /// The countdown ran out, so the previous calibration is back.
  timedOut,
}

/// Screen calibration: the part of the panel the metal leaves visible, then
/// its touch. The main display is calibrated full screen (the SysVisibleArea,
/// SysCalibrate and SysCalibrateTest boards): the visible area's line, four
/// targets in its corners, then drawing anywhere to try the result before
/// keeping it.
///
/// The Track display's steps are drawn on the Track display itself,
/// through the screen link, because only a tap on that panel can measure
/// it; for it this page mirrors where the line or the target is and carries the
/// countdown and the buttons, five targets to tap and three to try.
class TouchCalibrationPage extends StatelessWidget {
  /// Creates a [TouchCalibrationPage] for [screen].
  const new({required this.screen, super.key});

  /// The panel being calibrated.
  final TouchScreen screen;

  /// The route that opens the page for [screen], and pops how it ended.
  static Route<TouchCalibrationResult> route(TouchScreen screen) =>
      MaterialPageRoute(builder: (_) => TouchCalibrationPage(screen: screen));

  /// Where the main display's targets sit, normalized to its layout inside
  /// the visible area:
  /// 120 px in from each corner of the 1920 x 1080 board, clockwise from
  /// the top left.
  static const List<TouchPoint> mainTargets = [
    (x: 120 / 1920, y: 120 / 1080),
    (x: 1800 / 1920, y: 120 / 1080),
    (x: 1800 / 1920, y: 960 / 1080),
    (x: 120 / 1920, y: 960 / 1080),
  ];

  /// Where the Track display's capture targets sit, normalized to its layout
  /// inside the visible area: the four corners pen 30 starts from, and the
  /// centre.
  static const List<TouchPoint> captureTargets = [
    (x: 0.12, y: 0.16),
    (x: 0.88, y: 0.16),
    (x: 0.88, y: 0.84),
    (x: 0.12, y: 0.84),
    (x: 0.5, y: 0.5),
  ];

  /// Where the Track display's test targets sit: away from the capture
  /// targets, so a hit shows the fit holds between them.
  static const List<TouchPoint> testTargets = [
    (x: 0.28, y: 0.3),
    (x: 0.72, y: 0.7),
    (x: 0.45, y: 0.78),
  ];

  @override
  Widget build(BuildContext context) {
    final readout = screen == TouchScreen.readout;
    final role = readout ? DisplayRole.track : DisplayRole.main;
    final metrics = readout
        ? VisibleAreaMetrics.readout
        : VisibleAreaMetrics.stage;
    final panel = metrics.panel;
    final areas = context.read<VisibleAreaCubit>();
    return BlocProvider(
      create: (context) => TouchCalibrationCubit(
        calibration: context.read<TouchCalibrationRepository>(),
        guards: context.read<GuardRegistry>(),
        screen: screen,
        panel: (width: panel.width.round(), height: panel.height.round()),
        keptArea: areas.state.areaOf(role),
        keepArea: (area) => areas.keep(role, area),
        putBackArea: (area) => areas.putBack(role, area),
        captureTargets: readout ? captureTargets : mainTargets,
        testTargets: readout ? testTargets : const [],
        readout: readout ? context.read<ReadoutRepository>() : null,
      )..start(),
      child: TouchCalibrationView(screen: screen),
    );
  }
}

/// The calibration page's layout, under its [TouchCalibrationCubit].
class TouchCalibrationView extends StatefulWidget {
  /// Creates a [TouchCalibrationView].
  const new({required this.screen, super.key});

  /// The panel being calibrated.
  final TouchScreen screen;

  /// The Track display's mirror of its panel, 16:9 at the area's height.
  static const Size trackArea = Size(1186, 660);

  @override
  State<TouchCalibrationView> createState() => _TouchCalibrationViewState();
}

class _TouchCalibrationViewState extends State<TouchCalibrationView> {
  bool get _readout => widget.screen == TouchScreen.readout;

  /// Kept, so that [dispose] can give the panel back.
  late final VisibleAreaCubit _areas = context.read<VisibleAreaCubit>();

  @override
  void initState() {
    super.initState();
    if (!_readout) _areas.setCalibratingMain(calibrating: true);
  }

  @override
  void dispose() {
    if (!_readout) _areas.setCalibratingMain(calibrating: false);
    super.dispose();
  }

  /// Mirrors the cubit's target onto the Track display.
  void _mirror(TouchCalibrationState state) {
    final target = state.target;
    context.read<TouchCalibrationCubit>().mirror(
      target,
      label: target == null ? '' : _stepLabel(context.l10n, state),
    );
  }

  /// Closes this page, not what may have opened over it (Power options).
  void _leave(TouchCalibrationResult? result) {
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    if (route.isCurrent) {
      Navigator.pop(context, result);
    } else {
      Navigator.of(context).removeRoute(route, result);
    }
  }

  void _cancel() => context.read<TouchCalibrationCubit>().cancel();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return BlocListener<TouchCalibrationCubit, TouchCalibrationState>(
      listener: (context, state) {
        switch (state.phase) {
          case .kept:
            _leave(TouchCalibrationResult.kept);
          case .reverted:
            _leave(state.timedOut ? TouchCalibrationResult.timedOut : null);
          case .area:
            context.read<TouchCalibrationCubit>().mirrorArea();
          case .capture || .test:
            if (_readout) _mirror(state);
          // The 7" keeps its last target while a calibration is applied,
          // stored or reverted, rather than blanking for a moment.
          case .loading ||
              .applying ||
              .saving ||
              .reverting ||
              .failed ||
              .refused:
            return;
        }
      },
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): _cancel},
        child: Focus(
          autofocus: true,
          skipTraversal: true,
          child: !_readout
              ? MainCalibrationView(onCancel: _cancel)
              : SetupFrame(
                  title: l10n.touchCalibrationTitle(l10n.displaysTrackDisplay),
                  onLeading: _cancel,
                  body: const Column(
                    children: [
                      SizedBox(height: 18),
                      _Instruction(),
                      Expanded(child: Center(child: _TrackMirror())),
                      _Footer(),
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}

String _stepLabel(AppLocalizations l10n, TouchCalibrationState state) =>
    state.phase == .test
    ? l10n.touchCalibrationTestStep(state.step + 1, state.steps)
    : l10n.touchCalibrationStep(state.step + 1, state.steps);

class _Instruction extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<TouchCalibrationCubit>().state;
    final testing = state.phase == .test;
    final failure = state.failure;
    final heading = switch (state.phase) {
      _ when failure != null => touchCalibrationFailureLabel(l10n, failure),
      .refused => l10n.operationBusy(state.busyKind?.name ?? 'other'),
      .test when state.target == null => l10n.touchCalibrationTestDone,
      .test when state.missed => l10n.touchCalibrationMissed,
      .test => l10n.touchCalibrationTestInstruction,
      .loading || .area => l10n.visibleAreaTrackQuestion,
      .capture when state.fitFailed => l10n.touchCalibrationFitFailed,
      _ => l10n.touchCalibrationTrackInstruction,
    };
    final showStep =
        state.target != null && (testing || state.phase == .capture);
    return Row(
      children: [
        Expanded(
          child: AppText(
            heading,
            key: const Key('touch_calibration_heading'),
            style: SetupText.blockTitle(context).copyWith(
              color:
                  failure != null ||
                      state.phase == .refused ||
                      state.missed ||
                      state.fitFailed
                  ? context.setupPalette.amber
                  : null,
            ),
          ),
        ),
        if (showStep)
          AppText(
            _stepLabel(l10n, state),
            key: const Key('touch_calibration_step'),
            style: SetupText.rowValue(context),
          ),
      ],
    );
  }
}

/// Where the Track display's target is, drawn small here: the taps land on
/// the Track display, not on this mirror.
class _TrackMirror extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final (:target, :area) = context
        .select<
          TouchCalibrationCubit,
          ({TouchPoint? target, VisibleArea? area})
        >(
          (cubit) => (
            target: cubit.state.target,
            area: cubit.state.phase == .loading || cubit.state.phase == .area
                ? cubit.state.area
                : null,
          ),
        );
    return ExcludeSemantics(
      child: _AreaBox(
        key: const Key('touch_calibration_track_mirror'),
        size: TouchCalibrationView.trackArea,
        target: target,
        area: area,
      ),
    );
  }
}

class _AreaBox extends StatelessWidget {
  const new({
    required this.size,
    required this.target,
    required this.area,
    super.key,
  });

  final Size size;
  final TouchPoint? target;

  /// Where the visible area's line is, while it is being moved.
  final VisibleArea? area;

  @override
  Widget build(BuildContext context) {
    final target = this.target;
    final area = this.area;
    // A DecoratedBox, not a Container: a Container insets its child by the
    // border, which would draw the target a pixel off where taps are
    // measured from.
    return SizedBox.fromSize(
      size: size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: context.setupPalette.ground,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: context.setupPalette.line),
        ),
        child: Stack(
          children: [
            if (area != null)
              Positioned.fill(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: FittedBox(
                    fit: BoxFit.fill,
                    child: CustomPaint(
                      key: const Key('touch_calibration_track_line'),
                      size: VisibleAreaMetrics.readout.panel,
                      painter: VisibleAreaLinePainter(
                        area,
                        systemPalette: context.systemPalette,
                        stagePalette: context.stagePalette,
                      ),
                    ),
                  ),
                ),
              ),
            if (target != null)
              PositionedCalibrationTarget(target: target, area: size),
          ],
        ),
      ),
    );
  }
}

class _Footer extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<TouchCalibrationCubit>();
    final state = context.watch<TouchCalibrationCubit>().state;
    final testing = state.phase == .test;
    final note = SetupText.rowValue(context);
    return SizedBox(
      height: 64,
      child: Row(
        children: [
          Expanded(
            child: AppText(
              // Beside a Keep that is off, what turns it on.
              testing && !state.canKeep
                  ? l10n.touchCalibrationKeepNeeds(state.steps)
                  : l10n.touchCalibrationPrevious,
              key: const Key('touch_calibration_note'),
              style: note,
            ),
          ),
          // Also here, for a panel whose touch is too far off to press it
          // there.
          if (state.phase == .area)
            SetupButton(
              key: const Key('touch_calibration_area_next'),
              primary: true,
              label: l10n.visibleAreaNext,
              onTap: cubit.areaSeen,
            ),
          if (state.phase == .failed)
            SetupButton(
              key: const Key('touch_calibration_restart'),
              primary: true,
              label: l10n.touchCalibrationRestart,
              onTap: cubit.restart,
            ),
          if (testing) ...[
            AppText(
              l10n.touchCalibrationCountdown(state.secondsLeft),
              key: const Key('touch_calibration_countdown'),
              style: note,
            ),
            const SizedBox(width: 24),
            SetupButton(
              key: const Key('touch_calibration_restart'),
              label: l10n.touchCalibrationRestart,
              onTap: cubit.restart,
            ),
            const SizedBox(width: 14),
            SetupButton(
              key: const Key('touch_calibration_keep'),
              primary: true,
              label: l10n.touchCalibrationKeep,
              onTap: state.canKeep ? cubit.keep : null,
            ),
          ],
        ],
      ),
    );
  }
}
