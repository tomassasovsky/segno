import 'dart:async';
import 'dart:developer' show Timeline;

import 'package:bloc/bloc.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:equatable/equatable.dart';

part 'companion_state.dart';

/// Lets the player turn phones and tablets on, pair one and forget one.
///
/// A code is shown from [pageOpened] to [pageClosed].
class CompanionCubit extends Cubit<CompanionPageState> {
  /// Creates a [CompanionCubit]. [now] is the time the repository's codes run
  /// on, in µs.
  new({required CompanionRepository repository, int Function()? now})
    : _repository = repository,
      _now = now ?? _timelineNow,
      super(CompanionPageState(companion: repository.state));

  static int _timelineNow() => Timeline.now;

  static const Duration _second = Duration(seconds: 1);

  final CompanionRepository _repository;
  final int Function() _now;

  StreamSubscription<CompanionState>? _states;
  Timer? _clock;

  /// Follows the repository and asks it for a code.
  void pageOpened() {
    if (_states != null) return;
    _states = _repository.states.listen(_show);
    _clock = Timer.periodic(_second, (_) {
      // Reads the console's addresses again and leaves a running code alone.
      _repository.openPairing();
      _show(_repository.state);
    });
    _repository.openPairing();
    _show(_repository.state);
  }

  /// Ends the code. The page keeps what it shows while it slides away.
  void pageClosed() {
    if (_states == null) return;
    unawaited(_states?.cancel());
    _states = null;
    _clock?.cancel();
    _repository.closePairing();
  }

  /// Turns the server on or off, or on again after it failed.
  Future<void> setEnabled({required bool enabled}) =>
      _repository.setEnabled(enabled: enabled);

  /// Forgets a device, which needs a code to come back.
  Future<void> forget(String deviceId) => _repository.forget(deviceId);

  void _show(CompanionState companion) {
    final came = companion.connected
        .difference(state.companion.connected)
        .lastOrNull;
    final arrived = came ?? state.arrived?.id;
    emit(
      CompanionPageState(
        companion: companion,
        codeTimeLeft: switch (companion.codeEndsAt) {
          null => null,
          final endsAt => _secondsUntil(endsAt),
        },
        arrived: companion.devices
            .where(
              (device) =>
                  device.id == arrived &&
                  companion.connected.contains(device.id),
            )
            .firstOrNull,
      ),
    );
  }

  Duration _secondsUntil(int endsAt) {
    final left = endsAt - _now();
    return left <= 0
        ? Duration.zero
        : _second * (left / _second.inMicroseconds).ceil();
  }

  @override
  Future<void> close() {
    pageClosed();
    return super.close();
  }
}
