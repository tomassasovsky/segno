import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:equatable/equatable.dart';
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
  new({required this._settings, required this._facts})
    : super(const BluetoothRetiredState());

  final SettingsRepository _settings;
  final ConsoleFactsRepository _facts;

  /// Emits the paired-device count when the notice has never been shown and
  /// a pairing remains.
  void load() => unawaited(_load());

  Future<void> _load() async {
    if (await _settings.loadBluetoothRetiredNoticeShown()) return;
    final count = await _facts.retiredBluetoothPairings();
    if (count == 0 || isClosed) return;
    emit(BluetoothRetiredState(count: count));
  }

  /// Records that the notice reached the screen, so the next start stays
  /// quiet.
  void markShown() => unawaited(_settings.saveBluetoothRetiredNoticeShown());
}
