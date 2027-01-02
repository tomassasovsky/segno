import 'package:screen_client/src/screen_client.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// The [ScreenClient] of Android and iOS, over wakelock_plus.
class WakelockScreenClient implements ScreenClient {
  /// Creates a [WakelockScreenClient]. A test gives its own `toggle`.
  new({this._toggle = WakelockPlus.toggle});

  final Future<void> Function({required bool enable}) _toggle;

  @override
  Future<void> keepAwake({required bool on}) async {
    try {
      await _toggle(enable: on);
    } on Exception {
      // The screen then goes off as it always does.
    }
  }
}
