import 'package:flutter_test/flutter_test.dart';
import 'package:screen_client/testing.dart';
import 'package:screen_repository/screen_repository.dart';

void main() {
  group(ScreenRepository, () {
    late FakeScreenClient screen;
    late ScreenRepository repository;

    setUp(() {
      screen = FakeScreenClient();
      repository = ScreenRepository(screen: screen);
    });

    test('keeps the screen on until the last owner lets go', () {
      final link = Object();
      final download = Object();

      repository
        ..hold(link)
        ..hold(download)
        ..release(link);
      expect(screen.calls, [true]);

      repository.release(download);
      expect(screen.calls, [true, false]);
    });

    test('counts an owner that holds it twice once', () {
      final link = Object();

      repository
        ..hold(link)
        ..hold(link)
        ..release(link);

      expect(screen.calls, [true, false]);
    });

    test('tells two owners that are equal apart', () {
      final one = Duration(seconds: int.parse('1'));
      final other = Duration(seconds: int.parse('1'));

      repository
        ..hold(one)
        ..hold(other)
        ..release(one);

      expect(one, other);
      expect(screen.calls, [true]);
    });

    test('leaves the screen alone for an owner that does not hold it', () {
      repository.release(Object());

      expect(screen.calls, isEmpty);
    });

    test('keeps the screen on again after everyone let go', () {
      final link = Object();

      repository
        ..hold(link)
        ..release(link)
        ..hold(link);

      expect(screen.calls, [true, false, true]);
    });
  });
}
