import 'package:flutter_test/flutter_test.dart';
import 'package:screen_client/screen_client.dart';
import 'package:screen_client/testing.dart';

void main() {
  group(WakelockScreenClient, () {
    test('leaves the screen to the system for now, without an error', () {
      expect(WakelockScreenClient().keepAwake(on: true), completes);
    });
  });

  group(FakeScreenClient, () {
    test('remembers each call', () async {
      final screen = FakeScreenClient();

      await screen.keepAwake(on: true);
      await screen.keepAwake(on: false);

      expect(screen.calls, [true, false]);
    });
  });
}
