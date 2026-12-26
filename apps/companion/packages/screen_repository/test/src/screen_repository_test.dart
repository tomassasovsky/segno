import 'package:flutter_test/flutter_test.dart';
import 'package:screen_client/testing.dart';
import 'package:screen_repository/screen_repository.dart';

void main() {
  group(ScreenRepository, () {
    test('leaves the screen alone for an owner that does not hold it', () {
      final screen = FakeScreenClient();

      ScreenRepository(screen: screen).release(Object());

      expect(screen.calls, isEmpty);
    });

    test('takes an owner', () {
      final repository = ScreenRepository(screen: FakeScreenClient());

      expect(() => repository.hold(Object()), returnsNormally);
    });
  });
}
