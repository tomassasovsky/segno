import 'package:flutter_test/flutter_test.dart';
import 'package:settings_repository/settings_repository.dart';

void main() {
  const setup = ReadoutViewSetup.defaults;

  group(ReadoutViewSetup, () {
    test('starts with only the selected track on', () {
      expect(setup.shown, [ReadoutViewChoice.selectedTrack]);
      expect(setup.startsOn, ReadoutViewChoice.selectedTrack);
      expect(setup.order, ReadoutViewChoice.values);
    });

    test('turns views on and off; the selected track stays on', () {
      final on = setup.withView(ReadoutViewChoice.song, on: true);
      expect(on.shown, [
        ReadoutViewChoice.selectedTrack,
        ReadoutViewChoice.song,
      ]);
      expect(on.withView(ReadoutViewChoice.selectedTrack, on: false), on);
      expect(on.withView(ReadoutViewChoice.song, on: false), setup);
    });

    test('turning off the start view starts on the selected track', () {
      final timed = setup
          .withView(ReadoutViewChoice.time, on: true)
          .startingOn(ReadoutViewChoice.time);
      expect(timed.startsOn, ReadoutViewChoice.time);
      expect(
        timed.withView(ReadoutViewChoice.time, on: false).startsOn,
        ReadoutViewChoice.selectedTrack,
      );
    });

    test('starts only on a view that is on', () {
      expect(setup.startingOn(ReadoutViewChoice.tracks), setup);
    });

    test('moves a view to the index it is dropped at', () {
      expect(setup.moved(3, 0).order, [
        ReadoutViewChoice.song,
        ReadoutViewChoice.selectedTrack,
        ReadoutViewChoice.tracks,
        ReadoutViewChoice.time,
      ]);
      expect(setup.moved(0, 3).order.last, ReadoutViewChoice.selectedTrack);
    });

    test('lists the views that are on in their order', () {
      final both = setup
          .withView(ReadoutViewChoice.tracks, on: true)
          .withView(ReadoutViewChoice.time, on: true)
          .moved(2, 0);
      expect(both.shown, [
        ReadoutViewChoice.time,
        ReadoutViewChoice.selectedTrack,
        ReadoutViewChoice.tracks,
      ]);
    });

    test('survives a round trip through its record', () {
      final both = setup
          .withView(ReadoutViewChoice.song, on: true)
          .moved(3, 1)
          .startingOn(ReadoutViewChoice.song);
      expect(ReadoutViewSetup.fromJson(both.toJson()), both);
      expect(ReadoutViewSetup.fromJson(both.toJson()).hashCode, both.hashCode);
    });

    test('a record with unknown or missing views falls back view by view', () {
      final read = ReadoutViewSetup.fromJson(const <String, dynamic>{
        'order': ['time', 'levels'],
        'enabled': ['levels', 'time'],
        'startsOn': 'levels',
      });
      expect(read.order, [
        ReadoutViewChoice.time,
        ReadoutViewChoice.selectedTrack,
        ReadoutViewChoice.tracks,
        ReadoutViewChoice.song,
      ]);
      expect(read.shown, [
        ReadoutViewChoice.time,
        ReadoutViewChoice.selectedTrack,
      ]);
      expect(read.startsOn, ReadoutViewChoice.selectedTrack);
      expect(ReadoutViewSetup.fromJson('time'), setup);
    });
  });
}
