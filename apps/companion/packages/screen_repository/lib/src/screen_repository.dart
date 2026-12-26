// The clients are what a later part of SEG-295 works with.
// ignore_for_file: avoid_unused_constructor_parameters

import 'package:screen_client/screen_client.dart';

/// Keeps the screen on while at least one owner holds it.
class ScreenRepository {
  /// Creates a [ScreenRepository].
  new({required ScreenClient screen});

  // What the owners hold comes with a later part of SEG-295. Until then the
  // system decides.

  /// Keeps the screen on for [owner] until it calls [release]. A second call
  /// for the same owner changes nothing.
  void hold(Object owner) {}

  /// [owner] does not need the screen any more. It does nothing for one that
  /// does not hold it.
  void release(Object owner) {}
}
