import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:screen_client/screen_client.dart';
import 'package:screen_client/testing.dart';

void main() {
  group(WakelockScreenClient, () {
    test('turns the wakelock on and off', () async {
      final calls = <bool>[];
      final screen = WakelockScreenClient(
        toggle: ({required enable}) async => calls.add(enable),
      );

      await screen.keepAwake(on: true);
      await screen.keepAwake(on: false);

      expect(calls, [true, false]);
    });

    test('leaves the screen to a system that refuses', () {
      final screen = WakelockScreenClient(
        toggle: ({required enable}) async =>
            throw PlatformException(code: 'NoActivity'),
      );

      expect(screen.keepAwake(on: true), completes);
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
