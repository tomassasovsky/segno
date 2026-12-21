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
    this.readout = const PerformanceReadout(),
    this.calibration,
    this.view = ReadoutView.selectedTrack,
    this.step = 0,
  });

  /// Whether the main screen wants the readout drawn. False until it says
  /// so, so a disabled readout preference never flashes it at boot.
  final bool visible;

  /// The latest waveform frame.
  final WaveformFrame frame;

  /// The latest performance readout.
  final PerformanceReadout readout;

  /// The calibration step on screen, or `null` when the readout is not
  /// being calibrated.
  final ReadoutCalibration? calibration;

  /// The view on the readout while nothing takes it over (SEG-237).
  final ReadoutView view;

  /// Which way the last swipe went: `1` to the next view, `-1` to the one
  /// before, `0` when the view changed without one.
  final int step;

  /// A copy with the given fields replaced.
  ReadoutScreenState copyWith({
    bool? visible,
    WaveformFrame? frame,
    PerformanceReadout? readout,
    ReadoutCalibration? Function()? calibration,
    ReadoutView? view,
    int? step,
  }) => ReadoutScreenState(
    visible: visible ?? this.visible,
    frame: frame ?? this.frame,
    readout: readout ?? this.readout,
    calibration: calibration == null ? this.calibration : calibration(),
    view: view ?? this.view,
    step: step ?? this.step,
  );

  @override
  List<Object?> get props => [
    visible,
    frame,
    readout,
    calibration,
    view,
    step,
  ];
}

/// The readout screen's side of the Track display: what the main screen
/// sends it to draw, the view a swipe on it turns to, and the touches and
/// calibration taps a player makes on it, which go back to the main screen.
class ReadoutScreenCubit extends Cubit<ReadoutScreenState> {
  /// Follows [repository], the readout screen's end of the screen link,
  /// starting from what it last received.
  new({required ReadoutScreenRepository repository})
    : _repository = repository,
      super(
        ReadoutScreenState(
          visible: repository.visible,
          frame: repository.frame,
          readout: repository.readout,
          calibration: repository.calibration,
          view: readoutStartViewOf(repository.readout),
        ),
      ) {
    _subscriptions.addAll([
      repository.visibility.listen((v) => emit(state.copyWith(visible: v))),
      repository.frames.listen((f) => emit(state.copyWith(frame: f))),
      repository.readouts.listen(_onReadout),
      repository.calibrations.listen(
        (c) => emit(state.copyWith(calibration: () => c)),
      ),
    ]);
  }

  final ReadoutScreenRepository _repository;
  final _subscriptions = <StreamSubscription<void>>[];

  /// Follows a new readout. The view goes back to the one it starts on when
  /// the views change, when a take-over ends, and when the one on is no
  /// longer shown.
  void _onReadout(PerformanceReadout readout) {
    final before = state.readout;
    final ended =
        readoutTakeoverOf(before) != ReadoutTakeover.none &&
        readoutTakeoverOf(readout) == ReadoutTakeover.none;
    final restart =
        ended ||
        readout.views != before.views ||
        !readoutViewsShownOf(readout).contains(state.view);
    emit(
      restart
          ? state.copyWith(
              readout: readout,
              view: readoutStartViewOf(readout),
              step: 0,
            )
          : state.copyWith(readout: readout),
    );
  }

  /// A swipe on the readout: [direction] `1` goes to the next view that is
  /// on, `-1` to the one before, round the ends. A take-over holds the view.
  void swipe(int direction) {
    if (readoutTakeoverOf(state.readout) != ReadoutTakeover.none) return;
    final shown = readoutViewsShownOf(state.readout);
    if (shown.length < 2) return;
    final at = shown.indexOf(state.view);
    final next = shown[(at + direction) % shown.length];
    emit(state.copyWith(view: next, step: direction));
  }

  /// A player touched the readout: activity on the Track display, which
  /// wakes an idle-dimmed console like a touch on the main one.
  void activity() => _repository.sendActivity();

  /// A tap landed during calibration, at [tap] in the readout's normalized
  /// coordinates.
  void calibrationTap(({double x, double y}) tap) =>
      _repository.sendCalibrationTap(tap);

  @override
  Future<void> close() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    return await super.close();
  }
}
