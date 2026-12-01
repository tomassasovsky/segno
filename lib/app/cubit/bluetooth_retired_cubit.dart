import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:settings_repository/settings_repository.dart';

/// Whether this console should be told its Bluetooth pairings will not
/// return.
class BluetoothRetiredState extends Equatable {
  /// Creates a [BluetoothRetiredState]. [count] is null until the notice is
  /// due.
  const new({this.count});

  /// Paired devices an earlier build left behind, once the notice is due.
  final int? count;

  @override
  List<Object?> get props => [count];
}

/// Asks once, at start, whether the retired-Bluetooth notice is due, and
/// records when it has been shown.
class BluetoothRetiredCubit extends Cubit<BluetoothRetiredState> {
  /// Creates a [BluetoothRetiredCubit].
  new({required this._settings, required this._facts, required this._log})
    : super(const BluetoothRetiredState());

  final SettingsRepository _settings;
  final ConsoleFactsRepository _facts;
  final LogSink _log;

  /// Emits the paired-device count when the notice has never been shown and
  /// a pairing remains. A question that fails says nothing; the next start
  /// asks again.
  void load() => unawaited(_load());

  Future<void> _load() async {
    final int count;
    try {
      if (await _settings.loadBluetoothRetiredNoticeShown()) return;
      count = await _facts.retiredBluetoothPairings();
    } on Object catch (error, stack) {
      _log.error('retired Bluetooth check failed', error: error, stack: stack);
      return;
    }
    if (count == 0 || isClosed) return;
    emit(BluetoothRetiredState(count: count));
  }

  /// Records that the notice reached the screen, so the next start stays
  /// quiet. A record that fails says it again at the next start.
  void markShown() => unawaited(
    _settings.saveBluetoothRetiredNoticeShown().catchError(
      (Object error, StackTrace stack) => _log.error(
        'retired Bluetooth notice not recorded',
        error: error,
        stack: stack,
      ),
    ),
  );
}
