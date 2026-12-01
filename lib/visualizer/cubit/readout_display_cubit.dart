import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/logging/app_log.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/visualizer/application/readout_commands.dart';
import 'package:segno/visualizer/application/waveform_display_controller.dart';
import 'package:segno/visualizer/waveform_window_service.dart';

/// Runs the Track display: its window, the facts it draws, and the commands
/// its Loop panel sends back.
///
/// The state is how many times the window failed to open, so each failure
/// is a new state the shell can report.
class ReadoutDisplayCubit extends Cubit<int> {
  /// Connects the Track display in [window] to [repository].
  ///
  /// The readout's Loop panel changes the tempo, the length and the record
  /// timing through the owners the Loop settings pages use (#1654). [dimmed]
  /// is asked when a command arrives: a touch on a dimmed console only wakes
  /// it.
  new({
    required LooperRepository repository,
    required TempoSettings tempo,
    required RecordSettings record,
    required RecordTimingSettings timing,
    required WaveformWindowService window,
    required WaveformDisplayContext displayContext,
    required bool Function() dimmed,
  }) : _commands = ReadoutCommands(
         repository: repository,
         tempo: tempo,
         record: record,
         timing: timing,
         dimmed: dimmed,
         onRefused: window.showRefusal,
       ),
       _display = WaveformDisplayController(
         repository: repository,
         window: window,
         context: displayContext,
       ),
       super(0) {
    window.onReadoutCommand = _commands.handle;
    _failures = _display.failures.listen(_onFailure);
  }

  final ReadoutCommands _commands;
  final WaveformDisplayController _display;
  late final StreamSubscription<WaveformDisplayFailure> _failures;

  void _onFailure(WaveformDisplayFailure failure) {
    switch (failure) {
      case WaveformDisplayFailure.openFailed:
        emit(state + 1);
    }
  }

  /// Replaces the facts the readout draws.
  void updateContext(WaveformDisplayContext context) =>
      _display.updateContext(context);

  /// Opens the window, or leaves it closed, from the saved preference.
  void start({required bool enabled}) => _display.start(enabled: enabled);

  /// Follows a later change of that preference, or a retry.
  void setEnabled({required bool enabled}) =>
      _display.setEnabled(enabled: enabled);

  /// A touch on the readout woke the dimmed console.
  void woke() => _commands.woke();

  @override
  Future<void> close() async {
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
