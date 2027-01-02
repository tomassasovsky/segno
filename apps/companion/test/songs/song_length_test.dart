import 'package:companion/songs/song_length.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:songs_repository/songs_repository.dart';

import 'planned_songs.dart';

SessionItem _session({required int beats}) => SessionItem(
  id: 's',
  name: 'Waltz',
  tracks: 1,
  bpm: 96,
  numerator: beats,
  denominator: 4,
);

void main() {
  final song = plannedBook.song('Paper Lanterns')!;

  group('lengthOf', () {
    test('plays each part once, four beats to a bar', () {
      expect(barsOf(song), 52);
      expect(lengthText(lengthOf(song)!), '2:10');
    });

    test('takes the beats of a bar from the session', () {
      expect(lengthText(lengthOf(song, session: _session(beats: 3))!), '1:38');
    });

    test('is not known without a tempo', () {
      expect(lengthOf(Song(id: 'a', name: 'a', parts: song.parts)), isNull);
    });
  });

  group('lengthText', () {
    test('rounds to seconds, and to the next minute', () {
      expect(lengthText(const Duration(milliseconds: 9500)), '0:10');
      expect(lengthText(const Duration(milliseconds: 59600)), '1:00');
    });
  });
}
