import 'dart:async';
import 'dart:math' as math;

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/appliance/visible_area.dart';
import 'package:touch_calibration_repository/touch_calibration_repository.dart';

/// Where a touch calibration is (pen 30).
enum TouchCalibrationPhase {
  /// Reading the calibration in force.
  loading,

  /// Finding the part of the panel the metal leaves visible.
  area,

  /// Tapping the capture targets.
  capture,

  /// Applying the measured calibration, not yet stored.
  applying,

  /// Trying the new calibration, under the revert countdown.
  test,

  /// Storing the new calibration, after Keep.
  saving,

  /// Putting the stored calibration back.
  reverting,

  /// The new calibration was kept.
  kept,

  /// The previous calibration is back: the countdown ran out, or the player
  /// cancelled.
  reverted,

  /// A step of it failed ([TouchCalibrationState.failure]).
  failed,

  /// Another touch calibration, or a shutdown, is running: nothing was
  /// started.
  refused,
}

/// The step of a touch calibration that failed.
enum TouchCalibrationFailure {
  /// Reading the calibration in force.
  read,

  /// Applying the measured calibration.
  apply,

  /// Storing it, after Keep.
  save,

  /// Putting the previous calibration back.
  undo,
}

/// A touch calibration's progress.
class TouchCalibrationState extends Equatable {
  /// Creates a [TouchCalibrationState].
  const new({
    this.phase = TouchCalibrationPhase.loading,
    this.step = 0,
    this.steps = 0,
    this.target,
    this.secondsLeft = 0,
    this.busyKind,
    this.area = kWholePanel,
    this.targets = const [],
    this.fitFailed = false,
    this.missed = false,
    this.failure,
    this.timedOut = false,
  });

  /// Where the calibration is.
  final TouchCalibrationPhase phase;

  /// The current target's index in its phase.
  final int step;

  /// How many targets the phase has.
  final int steps;

  /// The point to tap, in the screen's normalized coordinates; `null` when
  /// nothing is to be tapped.
  final TouchPoint? target;

  /// Seconds before the test reverts to the previous calibration.
  final int secondsLeft;

  /// What refused the calibration, when [phase] is
  /// [TouchCalibrationPhase.refused].
  final GuardKind? busyKind;

  /// What the metal covers of the panel, as this calibration has it: the kept
  /// area until the player moves a side.
  final VisibleArea area;

  /// Every capture target, in the panel's normalized coordinates.
  final List<TouchPoint> targets;

  /// Whether the last taps did not line up, so the capture started over; until
  /// the first new tap.
  final bool fitFailed;

  /// Whether the last test tap missed its target.
  final bool missed;

  /// The step that failed, from [TouchCalibrationPhase.failed] until what
  /// follows it starts.
  final TouchCalibrationFailure? failure;

  /// Whether the countdown, not the player, put the previous calibration
  /// back.
  final bool timedOut;

  /// Whether Keep would store the calibration: every test target has been
  /// hit. A test drawn freely has none, so there it may be kept at once.
  bool get canKeep => phase == .test && step >= steps;

  @override
  List<Object?> get props => [
    phase,
    step,
    steps,
    target,
    secondsLeft,
    busyKind,
    area,
    targets,
    fitFailed,
    missed,
    failure,
    timedOut,
  ];
}

/// Calibrates one screen (SysVisibleArea, SysCalibrate, SysCalibrateTest):
/// the player moves the sides of the visible area to where the metal leaves
/// them in view, taps the capture targets, the fit that maps where the taps
/// landed onto where they were aimed is applied, and the player tries it
/// before keeping it: on the test targets, or by drawing anywhere when there
/// are none (the main display). Not kept within the test duration (30 s by
/// default), and the previous calibration comes back on its own, so a
/// calibration that made the screen untouchable undoes itself.
///
/// The targets are placed in the visible area, where the layout fitted into
/// it would draw them, and are measured in the coordinates of the whole
/// panel, because that is the space the touch matrix maps onto. The area is
/// tried with the touch and kept with it, through [_keepArea]; any other end
/// leaves the kept one as it was.
///
/// Taps arrive through [tap], already in the screen's normalized coordinates,
/// and already through the calibration in force: the fit is composed with it.
///
/// The new calibration is only applied while it is tried, and stored on Keep,
/// so one that a power cycle interrupts is gone after the reboot. Helper calls
/// run one at a time, in the order they were made: a revert never overtakes
/// the apply it undoes.
///
/// The calibration holds [GuardKind.touchCalibration] from [start] until it
/// is kept, reverted or left (#1375). That kind touches no audio, so it holds
/// up nothing audio does (a take, a device change, the warm-up's switch out
/// of silence): only a second touch calibration is refused, and a shutdown
/// that is already under way refuses this one. A restart or an update
/// install may still start during a calibration (the guard table lets a
/// restart cancel one): what was only tried is gone after the reboot. One
/// that the guard table refuses starts nothing and says what is running.
///
/// The Track display's targets are drawn on the Track display itself,
/// through [_readout], because only a tap on that panel can measure it; its
/// taps come back the same way. [_readout] is given only when the Track
/// display is the panel being calibrated.
class TouchCalibrationCubit({
  required final TouchCalibrationRepository _calibration,
  required final GuardRegistry _guards,
  required final TouchScreen _screen,

  /// The panel's size in its own pixels.
  required final ({int width, int height}) _panel,

  /// What the metal covers of the panel, as it was last kept.
  required final VisibleArea _keptArea,

  /// Saves the area once the player keeps the calibration.
  required final Future<void> Function(VisibleArea area) _keepArea,

  /// Puts the area last kept back, when the calibration does not go in.
  required final Future<void> Function(VisibleArea area) _putBackArea,

  /// Where the capture asks for taps, normalized to the layout that is drawn
  /// inside the visible area.
  required final List<TouchPoint> _captureTargets,

  /// Where the test asks for taps, as [_captureTargets]; empty for a test
  /// drawn freely.
  required final List<TouchPoint> _testTargets,

  /// The Track display, when it is the panel being calibrated.
  final ReadoutRepository? _readout,

  /// How long the player has to keep a new calibration.
  final Duration _testDuration = const Duration(seconds: 30),

  /// How close to a test target a tap has to land, in normalized units.
  final double _hitTolerance = 0.04,
}) extends Cubit<TouchCalibrationState> {
  /// Creates a [TouchCalibrationCubit] for [_screen].
  this
    : assert(_captureTargets.length >= 3, 'a fit needs three points'),
      super(TouchCalibrationState(area: _keptArea)) {
    if (_readout case final readout?) {
      _readoutInput.addAll([
        readout.calibrationTaps.listen(tap),
        readout.calibrationAreas.listen(setArea),
        readout.calibrationAnswers.listen(_answer),
      ]);
    }
  }

  final _readoutInput = <StreamSubscription<void>>[];

  late VisibleArea _area = _keptArea;

  /// The targets on the panel, once the area is known.
  List<TouchPoint> _capturePoints = const [];
  List<TouchPoint> _testPoints = const [];

  TouchMatrix? _previous;
  TouchMatrix? _tried;
  final _observed = <TouchPoint>[];

  /// Whether a calibration that is not stored may be in force: set before the
  /// apply starts, so leaving while it runs still reverts it.
  var _applied = false;
  Timer? _countdown;
  Future<void> _helper = Future.value();

  /// The calibration guard this session holds, from [start] until it ends.
  OperationGuard? _guard;

  /// Set when [close] starts, so an apply that lands while it waits starts
  /// no test countdown.
  var _closing = false;

  void _show(
    TouchCalibrationPhase phase, {
    int step = 0,
    int steps = 0,
    TouchPoint? target,
    int secondsLeft = 0,
    GuardKind? busyKind,
    bool fitFailed = false,
    bool missed = false,
    TouchCalibrationFailure? failure,
    bool timedOut = false,
  }) => emit(
    TouchCalibrationState(
      phase: phase,
      step: step,
      steps: steps,
      target: target,
      secondsLeft: secondsLeft,
      busyKind: busyKind,
      area: _area,
      targets: _capturePoints,
      fitFailed: fitFailed,
      missed: missed,
      failure: failure,
      timedOut: timedOut,
    ),
  );

  /// Runs [op] after every helper call made before it.
  Future<void> _serial(Future<void> Function() op) {
    final next = _helper.then((_) => op());
    _helper = next.then((_) {}, onError: (Object _) {});
    return next;
  }

  /// Holds the calibration guard, reads the calibration in force and shows
  /// the visible area. Refused while an operation the guard table forbids
  /// alongside a calibration is running.
  void start() {
    if (_guard != null) return;
    try {
      _guard = _guards.enter(
        GuardKind.touchCalibration,
        const GuardScope.internal(),
        purpose: 'touch calibration',
      );
    } on GuardRefused catch (refused) {
      _show(.refused, busyKind: refused.blockers.first.kind);
      return;
    }
    unawaited(_start());
  }

  Future<void> _start() async {
    try {
      _previous = await _calibration.read(_screen);
    } on Object {
      // Nothing was applied, so nothing needs the guard any more.
      if (isClosed || state.phase != .loading) return;
      _releaseGuard();
      _show(.failed, failure: .read);
      return;
    }
    // Cancelled, or left, while it was read: that already ended the session.
    if (isClosed || state.phase != .loading) return;
    _show(.area);
  }

  /// Moves the visible area's sides to [area], each kept in range.
  void setArea(VisibleArea area) {
    if (state.phase != .area) return;
    _area = clampVisibleArea(area);
    _show(.area);
  }

  /// The whole line is in view: goes on to the touch targets, inside it.
  void areaSeen() {
    if (state.phase != .area) return;
    _capturePoints = _onPanel(_captureTargets);
    _testPoints = _onPanel(_testTargets);
    _capture();
  }

  /// The answer given on the Track display. One that comes after its step
  /// has gone is not one for the step that replaced it.
  void _answer(bool next) {
    if (state.phase != .area) return;
    next ? areaSeen() : cancel();
  }

  List<TouchPoint> _onPanel(List<TouchPoint> targets) => [
    for (final target in targets)
      panelPointOf(target, area: _area, panel: _panel),
  ];

  void _capture({bool fitFailed = false}) {
    _observed.clear();
    _show(
      .capture,
      steps: _capturePoints.length,
      target: _capturePoints.first,
      fitFailed: fitFailed,
    );
  }

  /// A tap on the screen being calibrated, in its normalized coordinates.
  void tap(TouchPoint point) {
    switch (state.phase) {
      case .capture:
        _observed.add(point);
        if (_observed.length < _capturePoints.length) {
          _show(
            .capture,
            step: _observed.length,
            steps: _capturePoints.length,
            target: _capturePoints[_observed.length],
          );
        } else {
          unawaited(_fitAndApply());
        }
      case .test:
        final target = state.target;
        if (target == null) return;
        if (!_hits(point, target)) {
          _show(
            .test,
            step: state.step,
            steps: state.steps,
            target: target,
            secondsLeft: state.secondsLeft,
            missed: true,
          );
          return;
        }
        final next = state.step + 1;
        _show(
          .test,
          step: next,
          steps: _testPoints.length,
          target: next < _testPoints.length ? _testPoints[next] : null,
          secondsLeft: state.secondsLeft,
        );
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

  bool _hits(TouchPoint point, TouchPoint target) =>
      math.sqrt(
        math.pow(point.x - target.x, 2) + math.pow(point.y - target.y, 2),
      ) <=
      _hitTolerance;

  Future<void> _fitAndApply() async {
    final fit = _calibration.fit(List.of(_observed), _capturePoints);
    if (fit == null) {
      // The taps were too far off one another to fix a matrix (all on a line,
      // say): start the capture over rather than store nonsense.
      _capture(fitFailed: true);
      return;
    }
    final matrix = _tried = fit.after(_previous ?? TouchMatrix.identity);
    _show(.applying, step: _capturePoints.length, steps: _capturePoints.length);
    _applied = true;
    try {
      await _serial(() => _calibration.apply(_screen, matrix));
    } on Object {
      if (!isClosed && state.phase == .applying) {
        _show(.failed, failure: .apply);
      }
      return;
    }
    // Left, or cancelled, while it was applied: the revert is already queued.
    if (isClosed || _closing || state.phase != .applying) return;
    _show(
      .test,
      steps: _testPoints.length,
      target: _testPoints.firstOrNull,
      secondsLeft: _testDuration.inSeconds,
    );
    _countdown = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  void _tick() {
    if (state.phase != .test) return;
    final left = state.secondsLeft - 1;
    if (left > 0) {
      _show(
        .test,
        step: state.step,
        steps: state.steps,
        target: state.target,
        secondsLeft: left,
        missed: state.missed,
      );
      return;
    }
    unawaited(_revertThen(.reverted, timedOut: true));
  }

  /// Stores the new calibration and visible area, once every test target has
  /// been hit.
  void keep() {
    final matrix = _tried;
    if (!state.canKeep || matrix == null) return;
    _countdown?.cancel();
    _show(.saving);
    unawaited(_save(matrix));
  }

  Future<void> _save(TouchMatrix matrix) async {
    try {
      await _serial(() => _store(matrix));
    } on Object {
      if (!isClosed) _show(.failed, failure: .save);
      return;
    }
    _applied = false;
    _releaseGuard();
    if (!isClosed) _show(.kept);
  }

  /// Saves the area, then the matrix; the old area comes back when the matrix
  /// does not go in, so the two are kept together or not at all.
  Future<void> _store(TouchMatrix matrix) async {
    final moved = _area != _keptArea;
    if (moved) await _keepArea(_area);
    try {
      await _calibration.write(_screen, matrix);
    } on Object {
      if (moved) await _putBackArea(_keptArea);
      rethrow;
    }
  }

  /// Puts the stored calibration back and starts the capture over, inside the
  /// visible area already found. After a failed read, which measured nothing,
  /// it starts from the read.
  void restart() {
    if (state.phase != .test && state.phase != .failed) return;
    if (state.failure == .read) {
      _show(.loading);
      start();
    } else {
      unawaited(_revertThen(null));
    }
  }

  /// Leaves without changing anything: a calibration applied but not kept is
  /// reverted first. Ignored once Keep is storing it.
  void cancel() {
    switch (state.phase) {
      case .saving || .reverting || .kept || .reverted:
        return;
      case .loading ||
          .area ||
          .capture ||
          .applying ||
          .test ||
          .failed ||
          .refused:
        unawaited(_revertThen(.reverted));
    }
  }

  /// Reverts what this calibration applied, then emits [next], or starts the
  /// capture over when [next] is null. A failure it follows stays told until
  /// then.
  Future<void> _revertThen(
    TouchCalibrationPhase? next, {
    bool timedOut = false,
  }) async {
    _countdown?.cancel();
    final failure = state.failure;
    _show(.reverting, failure: failure);
    try {
      await _revert();
    } on Object {
      if (!isClosed) _show(.failed, failure: .undo);
      return;
    }
    if (isClosed) return;
    if (next == null) {
      // A step that failed may still have replaced the stored calibration, and
      // the new taps are measured through whichever is in force.
      if (failure != null && !await _readAgain()) return;
      _capture();
    } else {
      _releaseGuard();
      _show(next, failure: failure, timedOut: timedOut);
    }
  }

  /// Reads the calibration in force again; whether the capture can go on.
  Future<bool> _readAgain() async {
    try {
      _previous = await _calibration.read(_screen);
    } on Object {
      if (isClosed) return false;
      _releaseGuard();
      _show(.failed, failure: .read);
      return false;
    }
    return !isClosed;
  }

  /// Ends the session's hold on the calibration guard. Idempotent.
  void _releaseGuard() {
    _guard?.release();
    _guard = null;
  }

  Future<void> _revert() async {
    if (!_applied) return;
    _applied = false;
    await _serial(() async {
      try {
        await _calibration.restore(_screen);
      } on Object {
        // Still possibly in force: leaving the page tries again. Set inside
        // the helper call, so whatever waits on the queue sees it.
        _applied = true;
        rethrow;
      }
    });
  }

  /// Shows the visible area's step on the Track display. One that cannot be
  /// reached ends the calibration, as in [mirror].
  void mirrorArea() {
    final readout = _readout;
    if (readout == null) return;
    unawaited(readout.showCalibrationArea(_area).then(_mirrored));
  }

  void _mirrored(bool shown) {
    if (!shown && !isClosed) cancel();
  }

  /// Shows [target] on the Track display, with [label] saying which step it
  /// is; `null` clears it. A Track display that cannot be reached went away:
  /// nothing can be measured, so the calibration ends.
  void mirror(TouchPoint? target, {required String label}) {
    final readout = _readout;
    if (readout == null) return;
    unawaited(
      readout.showCalibrationTarget(target, label: label).then(_mirrored),
    );
  }

  @override
  Future<void> close() async {
    _closing = true;
    // The Track display stops answering taps and drops its target as the
    // page leaves.
    for (final input in _readoutInput) {
      unawaited(input.cancel());
    }
    unawaited(_readout?.showCalibrationTarget(null));
    _countdown?.cancel();
    // A revert or an apply already running finishes first: a Cancel's revert
    // has cleared [_applied] before it lands, and puts it back if it fails.
    await _helper;
    // Leaving the page by any other way than Keep must not leave an untried
    // calibration behind.
    try {
      await _revert();
    } on Object {
      // Nothing left to tell: the page is gone. The previous calibration is
      // still on /data for the next boot.
    }
    // Only now is nothing untried in force.
    _releaseGuard();
    return await super.close();
  }
}
