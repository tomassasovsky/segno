import 'dart:async';
import 'dart:math' as math;

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:touch_calibration_repository/touch_calibration_repository.dart';

/// Where a touch calibration is (pen 30).
enum TouchCalibrationPhase {
  /// Reading the calibration in force.
  loading,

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

  /// The calibration could not be read or saved.
  failed,

  /// Another touch calibration, or a shutdown, is running: nothing was
  /// started.
  refused,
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

  @override
  List<Object?> get props => [
    phase,
    step,
    steps,
    target,
    secondsLeft,
    busyKind,
  ];
}

/// Measures one screen's touch calibration (SysCalibrate, SysCalibrateTest):
/// the player taps the capture targets, the fit that maps where the taps
/// landed onto where they were aimed is applied, and the player tries it
/// before keeping it: on the test targets, or by drawing anywhere when there
/// are none (the main display). Not kept within the test duration (30 s by
/// default), and the previous calibration comes back on its own, so a
/// calibration that made the screen untouchable undoes itself.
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
  required List<TouchPoint> captureTargets,

  /// Where the test asks for taps; empty for a test drawn freely.
  required List<TouchPoint> testTargets,

  /// The Track display, when it is the panel being calibrated.
  final ReadoutRepository? _readout,

  /// How long the player has to keep a new calibration.
  final Duration _testDuration = const Duration(seconds: 30),

  /// How close to a test target a tap has to land, in normalized units.
  final double _hitTolerance = 0.04,
}) extends Cubit<TouchCalibrationState> {
  /// Creates a [TouchCalibrationCubit] for [_screen].
  this
    : assert(captureTargets.length >= 3, 'a fit needs three points'),
      super(const TouchCalibrationState()) {
    _readoutTaps = _readout?.calibrationTaps.listen(tap);
  }

  StreamSubscription<TouchPoint>? _readoutTaps;

  final List<TouchPoint> _captureTargets = captureTargets;
  final List<TouchPoint> _testTargets = testTargets;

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

  /// Runs [op] after every helper call made before it.
  Future<void> _serial(Future<void> Function() op) {
    final next = _helper.then((_) => op());
    _helper = next.then((_) {}, onError: (Object _) {});
    return next;
  }

  /// Holds the calibration guard, reads the calibration in force and shows
  /// the first target. Refused while an operation the guard table forbids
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
      emit(
        TouchCalibrationState(
          phase: .refused,
          busyKind: refused.blockers.first.kind,
        ),
      );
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
      emit(const TouchCalibrationState(phase: .failed));
      return;
    }
    // Cancelled, or left, while it was read: that already ended the session.
    if (isClosed || state.phase != .loading) return;
    _capture();
  }

  void _capture() {
    _observed.clear();
    emit(
      TouchCalibrationState(
        phase: .capture,
        steps: _captureTargets.length,
        target: _captureTargets.first,
      ),
    );
  }

  /// A tap on the screen being calibrated, in its normalized coordinates.
  void tap(TouchPoint point) {
    switch (state.phase) {
      case .capture:
        _observed.add(point);
        if (_observed.length < _captureTargets.length) {
          emit(
            TouchCalibrationState(
              phase: .capture,
              step: _observed.length,
              steps: _captureTargets.length,
              target: _captureTargets[_observed.length],
            ),
          );
        } else {
          unawaited(_fitAndApply());
        }
      case .test:
        final target = state.target;
        if (target == null || !_hits(point, target)) return;
        final next = state.step + 1;
        emit(
          TouchCalibrationState(
            phase: .test,
            step: next,
            steps: _testTargets.length,
            target: next < _testTargets.length ? _testTargets[next] : null,
            secondsLeft: state.secondsLeft,
          ),
        );
      case .loading ||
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
    final fit = _calibration.fit(List.of(_observed), _captureTargets);
    if (fit == null) {
      // The taps were too far off one another to fix a matrix (all on a line,
      // say): start the capture over rather than store nonsense.
      _capture();
      return;
    }
    final matrix = _tried = fit.after(_previous ?? TouchMatrix.identity);
    emit(
      TouchCalibrationState(
        phase: .applying,
        step: _captureTargets.length,
        steps: _captureTargets.length,
      ),
    );
    _applied = true;
    try {
      await _serial(() => _calibration.apply(_screen, matrix));
    } on Object {
      if (!isClosed && state.phase == .applying) {
        emit(const TouchCalibrationState(phase: .failed));
      }
      return;
    }
    // Left, or cancelled, while it was applied: the revert is already queued.
    if (isClosed || _closing || state.phase != .applying) return;
    emit(
      TouchCalibrationState(
        phase: .test,
        steps: _testTargets.length,
        target: _testTargets.firstOrNull,
        secondsLeft: _testDuration.inSeconds,
      ),
    );
    _countdown = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  void _tick() {
    if (state.phase != .test) return;
    final left = state.secondsLeft - 1;
    if (left > 0) {
      emit(
        TouchCalibrationState(
          phase: .test,
          step: state.step,
          steps: state.steps,
          target: state.target,
          secondsLeft: left,
        ),
      );
      return;
    }
    unawaited(_revertThen(const TouchCalibrationState(phase: .reverted)));
  }

  /// Stores the new calibration.
  void keep() {
    final matrix = _tried;
    if (state.phase != .test || matrix == null) return;
    _countdown?.cancel();
    emit(const TouchCalibrationState(phase: .saving));
    unawaited(_save(matrix));
  }

  Future<void> _save(TouchMatrix matrix) async {
    try {
      await _serial(() => _calibration.write(_screen, matrix));
    } on Object {
      if (!isClosed) emit(const TouchCalibrationState(phase: .failed));
      return;
    }
    _applied = false;
    _releaseGuard();
    if (!isClosed) emit(const TouchCalibrationState(phase: .kept));
  }

  /// Puts the stored calibration back and starts the capture over.
  void restart() {
    if (state.phase != .test) return;
    unawaited(_revertThen(null));
  }

  /// Leaves without changing anything: a calibration applied but not kept is
  /// reverted first. Ignored once Keep is storing it.
  void cancel() {
    switch (state.phase) {
      case .saving || .reverting || .kept || .reverted:
        return;
      case .loading || .capture || .applying || .test || .failed || .refused:
        unawaited(_revertThen(const TouchCalibrationState(phase: .reverted)));
    }
  }

  /// Reverts what this calibration applied, then emits [next], or starts the
  /// capture over when [next] is null.
  Future<void> _revertThen(TouchCalibrationState? next) async {
    _countdown?.cancel();
    emit(const TouchCalibrationState(phase: .reverting));
    try {
      await _revert();
    } on Object {
      if (!isClosed) emit(const TouchCalibrationState(phase: .failed));
      return;
    }
    if (isClosed) return;
    if (next == null) {
      _capture();
    } else {
      _releaseGuard();
      emit(next);
    }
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

  /// Shows [target] on the Track display, with [label] saying which step it
  /// is; `null` clears it. A Track display that cannot be reached went away:
  /// nothing can be measured, so the calibration ends.
  void mirror(TouchPoint? target, {required String label}) {
    final readout = _readout;
    if (readout == null) return;
    unawaited(
      readout.showCalibrationTarget(target, label: label).then((shown) {
        if (!shown && !isClosed) cancel();
      }),
    );
  }

  @override
  Future<void> close() async {
    _closing = true;
    // The Track display stops answering taps and drops its target as the
    // page leaves.
    unawaited(_readoutTaps?.cancel());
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
