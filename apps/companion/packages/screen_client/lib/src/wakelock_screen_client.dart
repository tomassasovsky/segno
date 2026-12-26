import 'package:screen_client/src/screen_client.dart';

/// The [ScreenClient] of Android and iOS, over wakelock_plus.
class WakelockScreenClient implements ScreenClient {
  /// Creates a [WakelockScreenClient].
  new();

  // The wakelock comes with a later part of SEG-295. Until then the system
  // decides.
  @override
  Future<void> keepAwake({required bool on}) async {}
}
