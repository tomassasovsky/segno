import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:readout_repository/readout_repository.dart';

/// What the readout screen draws, as the main screen last sent it.
class ReadoutScreenState extends Equatable {
  /// Creates a [ReadoutScreenState].
  const new({
    required this.frame,
    this.visible = false,
    this.readout = const PerformanceReadout(),
    this.calibration,
    this.refusals = 0,
    this.refusal,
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

  /// How many commands the main screen refused, so each refusal is a new
  /// state.
  final int refusals;

  /// Why the main screen refused the latest of them.
  final ReadoutRefusal? refusal;

  /// A copy with the given fields replaced.
  ReadoutScreenState copyWith({
    bool? visible,
    WaveformFrame? frame,
    PerformanceReadout? readout,
    ReadoutCalibration? Function()? calibration,
    int? refusals,
    ReadoutRefusal? refusal,
  }) => ReadoutScreenState(
    visible: visible ?? this.visible,
    frame: frame ?? this.frame,
    readout: readout ?? this.readout,
    calibration: calibration == null ? this.calibration : calibration(),
    refusals: refusals ?? this.refusals,
    refusal: refusal ?? this.refusal,
  );

  @override
  List<Object?> get props => [
    visible,
    frame,
    readout,
    calibration,
    refusals,
    refusal,
  ];
}

/// The readout screen's side of the Track display: what the main screen
/// sends it to draw, and the touches, commands and calibration taps a
/// player makes on it, which go back to the main screen.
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
        ),
      ) {
    _subscriptions.addAll([
      repository.visibility.listen((v) => emit(state.copyWith(visible: v))),
      repository.frames.listen((f) => emit(state.copyWith(frame: f))),
      repository.readouts.listen((r) => emit(state.copyWith(readout: r))),
      repository.calibrations.listen(
        (c) => emit(state.copyWith(calibration: () => c)),
      ),
      repository.refusals.listen(
        (r) => emit(state.copyWith(refusals: state.refusals + 1, refusal: r)),
      ),
    ]);
  }

  final ReadoutScreenRepository _repository;
  final _subscriptions = <StreamSubscription<void>>[];

  /// A player touched the readout: activity on the Track display, which
  /// wakes an idle-dimmed console like a touch on the main one.
  void activity() => _repository.sendActivity();

  /// A player asked for [command] on the readout's Loop panel.
  void command(ReadoutCommand command) => _repository.sendCommand(command);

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
