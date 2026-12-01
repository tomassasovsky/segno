import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/logging/app_log.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/visualizer/application/readout_commands.dart';
import 'package:segno/visualizer/application/waveform_display_controller.dart';
import 'package:segno/visualizer/waveform_window_service.dart';

/// What the Track display reported that the shell says.
class ReadoutDisplayState extends Equatable {
  /// Creates a [ReadoutDisplayState].
  const new({this.openFailures = 0});

  /// How many times the Track display window failed to open. Each failure
  /// is a new state, so the shell says each one.
  final int openFailures;

  @override
  List<Object?> get props => [openFailures];
}

/// Runs the Track display: its window, the facts it draws, and the commands
/// its Loop panel sends back.
class ReadoutDisplayCubit extends Cubit<ReadoutDisplayState> {
  /// Connects the Track display in [window] to [repository], drawing
  /// [displayContext] until [updateContext] replaces it.
  ///
  /// The readout's Loop panel changes the tempo, the length and the record
  /// timing through the owners the Loop settings pages use (#1654). A
  /// command that arrives while the context says the console is dimmed is
  /// dropped: the touch that wakes it presses nothing.
  new({
    required LooperRepository repository,
    required TempoSettings tempo,
    required RecordSettings record,
    required RecordTimingSettings timing,
    required WaveformWindowService window,
    required WaveformDisplayContext displayContext,
  }) : _window = window,
       _context = displayContext,
       _display = WaveformDisplayController(
         repository: repository,
         window: window,
         context: displayContext,
       ),
       super(const ReadoutDisplayState()) {
    _commands = ReadoutCommands(
      repository: repository,
      tempo: tempo,
      record: record,
      timing: timing,
      dimmed: () => _context.dimmed,
      onRefused: window.showRefusal,
    );
    window.onReadoutCommand = _commands.handle;
    _failures = _display.failures.listen(_onFailure);
  }

  final WaveformWindowService _window;
  final WaveformDisplayController _display;
  late final ReadoutCommands _commands;
  late final StreamSubscription<WaveformDisplayFailure> _failures;
  WaveformDisplayContext _context;

  void _onFailure(WaveformDisplayFailure failure) {
    switch (failure) {
      case WaveformDisplayFailure.openFailed:
        emit(ReadoutDisplayState(openFailures: state.openFailures + 1));
    }
  }

  /// Replaces the facts the readout draws.
  void updateContext(WaveformDisplayContext context) {
    _context = context;
    _display.updateContext(context);
  }

  /// Opens the window, or leaves it closed, from the saved preference.
  void start({required bool enabled}) => _display.start(enabled: enabled);

  /// Follows a later change of that preference, or a retry.
  void setEnabled({required bool enabled}) =>
      _display.setEnabled(enabled: enabled);

  /// A touch on the readout woke the dimmed console.
  void woke() => _commands.woke();

  @override
  Future<void> close() async {
    _window.onReadoutCommand = null;
    await _failures.cancel();
    try {
      await _display.close();
    } on Object catch (error, stack) {
      AppLog.error(
        'waveform display teardown failed',
        error: error,
        stack: stack,
      );
    }
    return await super.close();
  }
}
