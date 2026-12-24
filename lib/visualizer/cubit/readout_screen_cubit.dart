import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/visualizer/application/readout_takeover.dart';

/// What the readout screen draws, as the main screen last sent it.
class ReadoutScreenState extends Equatable {
  /// Creates a [ReadoutScreenState].
  const new({
    required this.frame,
    this.visible = false,
    this.highContrast = false,
    this.readout = const PerformanceReadout(),
    this.calibration,
    this.calibrationArea,
    this.view = ReadoutView.selectedTrack,
    this.footModeChanged = false,
  });

  /// Whether the main screen wants the readout drawn. False until it says
  /// so, so a disabled readout preference never flashes it at boot.
  final bool visible;

  /// Whether the high-contrast colours are on (Setup › Appearance ›
  /// Contrast), whether or not the readout is drawn.
  final bool highContrast;

  /// The latest waveform frame.
  final WaveformFrame frame;

  /// The latest performance readout.
  final PerformanceReadout readout;

  /// The calibration step on screen, or `null` when the readout is not
  /// being calibrated.
  final ReadoutCalibration? calibration;

  /// The visible area whose calibration step is on screen, or `null` when it
  /// is not.
  final ReadoutVisibleArea? calibrationArea;

  /// The view on the readout while nothing takes it over (SEG-237).
  final ReadoutView view;

  /// Whether the foot mode changed in the last 2 s, which shows its pedals.
  final bool footModeChanged;

  /// What takes the readout over now.
  ReadoutTakeover get takeover =>
      readoutTakeoverOf(readout, footModeChanged: footModeChanged);

  /// A copy with the given fields replaced.
  ReadoutScreenState copyWith({
    bool? visible,
    bool? highContrast,
    WaveformFrame? frame,
    PerformanceReadout? readout,
    ReadoutCalibration? Function()? calibration,
    ReadoutVisibleArea? Function()? calibrationArea,
    ReadoutView? view,
    bool? footModeChanged,
  }) => ReadoutScreenState(
    visible: visible ?? this.visible,
    highContrast: highContrast ?? this.highContrast,
    frame: frame ?? this.frame,
    readout: readout ?? this.readout,
    calibration: calibration == null ? this.calibration : calibration(),
    calibrationArea: calibrationArea == null
        ? this.calibrationArea
        : calibrationArea(),
    view: view ?? this.view,
    footModeChanged: footModeChanged ?? this.footModeChanged,
  );

  @override
  List<Object?> get props => [
    visible,
    highContrast,
    frame,
    readout,
    calibration,
    calibrationArea,
    view,
    footModeChanged,
  ];
}

/// The readout screen's side of the Track display: what the main screen
/// sends it to draw, the view a finger turns it to, and the touches and
/// calibration taps a player makes on it, which go back to the main screen.
class ReadoutScreenCubit extends Cubit<ReadoutScreenState> {
  /// Follows [repository], the readout screen's end of the screen link,
  /// starting from what it last received.
  new({required ReadoutScreenRepository repository})
    : _repository = repository,
      super(
        ReadoutScreenState(
          visible: repository.visible,
          highContrast: repository.highContrast,
          frame: repository.frame,
          readout: repository.readout,
          calibration: repository.calibration,
          calibrationArea: repository.calibrationArea,
          view: readoutStartViewOf(repository.readout),
        ),
      ) {
    _subscriptions.addAll([
      repository.visibility.listen((v) => emit(state.copyWith(visible: v))),
      repository.highContrasts.listen(
        (on) => emit(state.copyWith(highContrast: on)),
      ),
      repository.frames.listen((f) => emit(state.copyWith(frame: f))),
      repository.readouts.listen(_onReadout),
      repository.calibrations.listen(
        (c) => emit(state.copyWith(calibration: () => c)),
      ),
      repository.calibrationAreas.listen(
        (a) => emit(state.copyWith(calibrationArea: () => a)),
      ),
    ]);
  }

  final ReadoutScreenRepository _repository;
  final _subscriptions = <StreamSubscription<void>>[];
  Timer? _footModeShown;

  /// Follows a new readout. The view goes back to the one it starts on when
  /// the views change, when the foot mode changes, when a take-over ends,
  /// and when the one on is no longer shown. A foot mode change shows its
  /// pedals for [kReadoutFootModeTakeover]; the first readout after a blank
  /// one is not a change.
  void _onReadout(PerformanceReadout readout) {
    final before = state;
    // The blank readout the screen starts from, and goes back to on a hide,
    // has no foot mode of its own: the first real one is not a change.
    final modeChanged =
        before.readout != const PerformanceReadout() &&
        readout.mode != before.readout.mode;
    var footModeChanged = before.footModeChanged;
    if (modeChanged) {
      _footModeShown?.cancel();
      footModeChanged = readoutShowsFootMode(readout);
      if (footModeChanged) {
        _footModeShown = Timer(kReadoutFootModeTakeover, _footModeShownEnds);
      }
    }
    _settle(
      state.copyWith(readout: readout, footModeChanged: footModeChanged),
      restart:
          modeChanged ||
          readout.views != before.readout.views ||
          !readoutViewsShownOf(readout).contains(state.view),
    );
  }

  void _footModeShownEnds() {
    if (isClosed) return;
    _settle(state.copyWith(footModeChanged: false));
  }

  /// Emits [next], on the view it starts on when [restart] or when a
  /// take-over just ended.
  void _settle(ReadoutScreenState next, {bool restart = false}) {
    final ended =
        state.takeover != ReadoutTakeover.none &&
        next.takeover == ReadoutTakeover.none;
    emit(
      restart || ended
          ? next.copyWith(view: readoutStartViewOf(next.readout))
          : next,
    );
  }

  /// A finger settled the readout on [view]. A take-over holds the view,
  /// and a view that is not on is not taken.
  void showView(ReadoutView view) {
    if (state.takeover != ReadoutTakeover.none) return;
    if (!readoutViewsShownOf(state.readout).contains(view)) return;
    emit(state.copyWith(view: view));
  }

  /// A player touched the readout: activity on the Track display, which
  /// wakes an idle-dimmed console like a touch on the main one.
  void activity() => _repository.sendActivity();

  /// A tap landed during calibration, at [tap] in the readout's normalized
  /// coordinates.
  void calibrationTap(({double x, double y}) tap) =>
      _repository.sendCalibrationTap(tap);

  /// A player moved a side of the visible area being calibrated.
  void moveCalibrationArea(ReadoutVisibleArea area) =>
      _repository.sendCalibrationArea(area);

  /// The visible area's question was answered: [next] goes on to the touch
  /// targets, otherwise the calibration is cancelled.
  void answerCalibrationArea({required bool next}) =>
      _repository.sendCalibrationAnswer(next: next);

  @override
  Future<void> close() async {
    _footModeShown?.cancel();
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    return await super.close();
  }
}
