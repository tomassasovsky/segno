import 'dart:async';

import 'package:screen_client/screen_client.dart';

/// Keeps the screen on while at least one owner holds it.
class ScreenRepository {
  /// Creates a [ScreenRepository].
  new({required this._screen});

  final ScreenClient _screen;

  // Two owners can be equal, such as two states without a field.
  final Set<Object> _owners = Set.identity();

  /// Keeps the screen on for [owner] until it calls [release]. A second call
  /// for the same owner changes nothing.
  void hold(Object owner) {
    if (_owners.add(owner) && _owners.length == 1) {
      unawaited(_screen.keepAwake(on: true));
    }
  }

  /// [owner] does not need the screen any more. It does nothing for one that
  /// does not hold it.
  void release(Object owner) {
    if (_owners.remove(owner) && _owners.isEmpty) {
      unawaited(_screen.keepAwake(on: false));
    }
  }
}
