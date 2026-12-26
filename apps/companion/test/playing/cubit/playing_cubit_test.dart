import 'package:companion/playing/playing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:songs_repository/songs_repository.dart';

import '../../helpers/helpers.dart';

void main() {
  group(PlayingCubit, () {
    test('starts with no song, following nothing', () async {
      final repositories = TestRepositories();
      final cubit = PlayingCubit(
        console: repositories.console,
        songs: repositories.songs,
      );
      addTearDown(cubit.close);

      const song = Song(id: 'song-1', name: 'Paper Lanterns', parts: []);
      expect(cubit.state, const PlayingState());
      expect(cubit.state, isNot(const PlayingState(song: song)));
    });
  });
}
