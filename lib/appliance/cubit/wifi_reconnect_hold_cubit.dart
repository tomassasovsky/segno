import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:wifi_repository/wifi_repository.dart';

/// Holds the appliance's background WiFi reconnect while [sync] says the
/// music is up.
///
/// A reconnect scans every channel, and a scan takes the radio off-channel;
/// that must not happen mid-show. Only a change of the hold is written, and
/// writes go out in order: a quick play-and-stop must not land its release
/// before its hold. A write that fails must not stop the ones after it: a
/// hold that is never released would keep the console offline after the
/// show. Closing releases a hold this run set.
class WifiReconnectHoldCubit({required final WifiRepository _wifi})
    extends Cubit<bool> {
  /// Creates a [WifiReconnectHoldCubit] over [_wifi].
  this : super(false);

  /// Unknown until the first [sync], which therefore always writes: a
  /// release at startup clears a hold a previous run of the app left behind.
  bool? _held;
  Future<void> _writes = Future<void>.value();

  /// Writes [hold] when it differs from the last write.
  void sync({required bool hold}) {
    if (isClosed || hold == _held) return;
    _held = hold;
    _write(hold: hold);
  }

  void _write({required bool hold}) => _writes = _writes
      .then((_) => _wifi.holdReconnects(hold: hold))
      .catchError((Object _) {});

  @override
  Future<void> close() {
    if (_held ?? false) _write(hold: false);
    return super.close();
  }
}
