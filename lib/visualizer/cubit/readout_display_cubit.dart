import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/visualizer/application/waveform_display_controller.dart';

/// What the Track display reported that the shell says.
class ReadoutDisplayState extends Equatable {
  /// Creates a [ReadoutDisplayState].
  const new({this.openFailures = 0, this.touches = 0});

  /// How many times the Track display window failed to open. Each failure
  /// is a new state, so the shell says each one.
  final int openFailures;

  /// How many times a player touched the readout. Each touch is a new
  /// state, so the shell wakes an idle-dimmed console on each one.
  final int touches;

  @override
  List<Object?> get props => [openFailures, touches];
}

/// Runs the Track display: its window, the facts it draws, and the touches
/// on it.
class ReadoutDisplayCubit extends Cubit<ReadoutDisplayState> {
  /// Connects the Track display in [readout] to [repository], drawing
  /// [displayContext] until [updateContext] replaces it.
  new({
    required LooperRepository repository,
    required ReadoutRepository readout,
    required WaveformDisplayContext displayContext,
    required LogSink log,
  }) : _log = log,
       _display = WaveformDisplayController(
         repository: repository,
         window: readout,
         context: displayContext,
         log: log,
       ),
       super(const ReadoutDisplayState()) {
    _activitySubscription = readout.activity.listen(
      (_) => emit(
        ReadoutDisplayState(
          openFailures: state.openFailures,
          touches: state.touches + 1,
        ),
      ),
    );
    _openFailures = _display.openFailures.listen(
      (_) => emit(
        ReadoutDisplayState(
          openFailures: state.openFailures + 1,
          touches: state.touches,
        ),
      ),
    );
  }

  final WaveformDisplayController _display;
  final LogSink _log;
  late final StreamSubscription<void> _activitySubscription;
  late final StreamSubscription<void> _openFailures;

  /// Replaces the facts the readout draws.
  void updateContext(WaveformDisplayContext context) =>
      _display.updateContext(context);

  /// Opens the window, or leaves it closed, from the saved preference.
  void start({required bool enabled}) => _display.start(enabled: enabled);

  /// Follows a later change of that preference, or a retry.
  void setEnabled({required bool enabled}) =>
      _display.setEnabled(enabled: enabled);

  @override
  Future<void> close() async {
    unawaited(_activitySubscription.cancel());
    await _openFailures.cancel();
    try {
      await _display.close();
    } on Object catch (error, stack) {
      _log.error(
        'waveform display teardown failed',
        error: error,
        stack: stack,
      );
    }
    return await super.close();
  }
}
