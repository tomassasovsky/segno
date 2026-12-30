import 'package:screen_client/src/screen_client.dart';

/// A screen that remembers what it was told.
class FakeScreenClient implements ScreenClient {
  /// Each call, in order: whether to stay on.
  final List<bool> calls = [];

  @override
  Future<void> keepAwake({required bool on}) async => calls.add(on);
}
