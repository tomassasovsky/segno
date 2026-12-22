import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/appliance/cubit/visible_area_cubit.dart';
import 'package:segno/appliance/display_role.dart';
import 'package:segno/appliance/visible_area.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_frame.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/settings/touch_calibration/cubit/touch_calibration_cubit.dart';
import 'package:segno/settings/touch_calibration/view/calibration_target.dart';
import 'package:segno/settings/touch_calibration/view/main_calibration_view.dart';
import 'package:segno/settings/touch_calibration/view/visible_area_step.dart';
import 'package:segno/theme/theme.dart';
import 'package:touch_calibration_repository/touch_calibration_repository.dart';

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

  /// The route that opens the page for [screen].
  static Route<void> route(TouchScreen screen) =>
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
        captureTargets: readout ? captureTargets : mainTargets,
        testTargets: readout ? testTargets : const [],
        readout: readout ? context.read<ReadoutRepository>() : null,
      )..start(),
      child: TouchCalibrationView(screen: screen),
    );
  }
}

/// Where the Track display's mirror sits on the page, in the 1920 x 1080
/// pen canvas: the settings frame's content box across, at y 276 (#1590
/// lines it up with the title).
abstract final class TrackMirrorArea {
  /// The area.
  static final Rect rect = Rect.fromLTWH(
    SpacingTheme.standard.xxl,
    276,
    kLoopPenSize.width - 2 * SpacingTheme.standard.xxl,
    660,
  );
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

  void _cancel() => context.read<TouchCalibrationCubit>().cancel();

  void _stage() => Navigator.popUntil(context, (route) => route.isFirst);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final display = _readout
        ? l10n.displaysTrackDisplay
        : l10n.displaysMainDisplay;
    return BlocListener<TouchCalibrationCubit, TouchCalibrationState>(
      listener: (context, state) {
        switch (state.phase) {
          case .kept || .reverted:
            Navigator.maybePop(context);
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
          child: !_readout
              ? MainCalibrationView(onCancel: _cancel)
              : Scaffold(
                  body: LoopSettingsFrame(
                    crumb: l10n.settingsCrumb(l10n.settingsDisplaysTitle),
                    title: l10n.touchCalibrationTitle(display),
                    onBack: _cancel,
                    onStage: _stage,
                    actions: LoopOutlinedButton(
                      key: const Key('touch_calibration_cancel'),
                      width: 125,
                      label: l10n.cancel,
                      onTap: _cancel,
                    ),
                    children: [
                      const Positioned(
                        left: 0,
                        top: 124,
                        right: 0,
                        child: _Instruction(),
                      ),
                      // Centred under the instruction, in the frame's
                      // content box.
                      Positioned(
                        left:
                            TrackMirrorArea.rect.left -
                            LoopSettingsFrame.insetOf(context) +
                            (TrackMirrorArea.rect.width -
                                    TouchCalibrationView.trackArea.width) /
                                2,
                        top: TrackMirrorArea.rect.top - kLoopTopBarHeight,
                        child: const _TrackMirror(),
                      ),
                      const Positioned(
                        left: 0,
                        top: 124 + 740,
                        right: 0,
                        height: 76,
                        child: _Footer(),
                      ),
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
    final surface = context.surface;
    final state = context.watch<TouchCalibrationCubit>().state;
    final testing = state.phase == .test;
    final heading = switch (state.phase) {
      .failed => l10n.touchCalibrationFailed,
      .refused => l10n.operationBusy(state.busyKind?.name ?? 'other'),
      .test when state.target == null => l10n.touchCalibrationTestDone,
      .test => l10n.touchCalibrationTestInstruction,
      .loading || .area => l10n.visibleAreaTrackQuestion,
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
            style: TextStyle(
              color: state.phase == .failed || state.phase == .refused
                  ? surface.warning
                  : surface.frameText,
              fontSize: 28,
              height: 1.1,
            ),
          ),
        ),
        if (showStep)
          AppText(
            _stepLabel(l10n, state),
            key: const Key('touch_calibration_step'),
            style: TextStyle(
              color: surface.frameCrumb,
              fontSize: 24,
              height: 1.1,
            ),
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
    final surface = context.surface;
    final target = this.target;
    final area = this.area;
    // A DecoratedBox, not a Container: a Container insets its child by the
    // border, which would draw the target a pixel off where taps are
    // measured from.
    return SizedBox.fromSize(
      size: size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: surface.meterTrack,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: surface.frameControlLine),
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
                      painter: VisibleAreaLinePainter(area),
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
    final surface = context.surface;
    final cubit = context.read<TouchCalibrationCubit>();
    final state = context.watch<TouchCalibrationCubit>().state;
    final testing = state.phase == .test;
    final note = TextStyle(
      color: surface.frameCrumb,
      fontSize: 22,
      height: 1.1,
    );
    return Row(
      children: [
        Expanded(child: AppText(l10n.touchCalibrationPrevious, style: note)),
        // Also here, for a panel whose touch is too far off to press it there.
        if (state.phase == .area)
          LoopOutlinedButton(
            key: const Key('touch_calibration_area_next'),
            width: 237,
            tone: LoopButtonTone.accent,
            label: l10n.visibleAreaNext,
            onTap: cubit.areaSeen,
          ),
        if (testing) ...[
          AppText(
            l10n.touchCalibrationCountdown(state.secondsLeft),
            key: const Key('touch_calibration_countdown'),
            style: note,
          ),
          const SizedBox(width: 24),
          LoopOutlinedButton(
            key: const Key('touch_calibration_restart'),
            width: 128,
            label: l10n.touchCalibrationRestart,
            onTap: cubit.restart,
          ),
          const SizedBox(width: 23),
          LoopOutlinedButton(
            key: const Key('touch_calibration_keep'),
            width: 237,
            tone: LoopButtonTone.accent,
            label: l10n.touchCalibrationKeep,
            onTap: cubit.keep,
          ),
        ],
      ],
    );
  }
}
