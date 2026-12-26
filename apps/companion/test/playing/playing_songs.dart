import 'package:document_store_client/testing.dart';
import 'package:songs_repository/songs_repository.dart';

Song song(String name, {String? session, int parts = 3}) => Song(
  id: name,
  name: name,
  sessionId: session,
  sessionName: session,
  parts: [
    for (var part = 1; part <= parts; part++)
      SongPart(name: 'Part $part', bars: 8),
  ],
);

/// The set of the drawing, and a song that is not in it. Two of its songs have
/// one session, and one has none.
final SongBook drawnBook = SongBook(
  setName: 'Friday',
  order: const ['Paper Lanterns', 'Reprise', 'Night Bus', 'A cappella'],
  songs: [
    song('Paper Lanterns', session: 's1'),
    song('Reprise', session: 's1'),
    song('Night Bus', session: 's2'),
    song('A cappella'),
    song('Salt and Copper', session: 's3'),
  ],
);

/// The sessions that the console of the tests has.
const Map<String, String> drawnSessions = {
  's1': 'Paper Lanterns',
  's2': 'Night Bus',
  's3': 'Salt and Copper',
  's4': 'Blue Room',
};

/// A repository with [book], at [place], as an earlier run of the app left
/// them.
Future<SongsRepository> songsWith({
  SongBook? book,
  PlayingPlace place = const PlayingPlace(songId: 'Paper Lanterns'),
}) async {
  final songs = SongsRepository(documents: FakeDocumentStore());
  await songs.change((_) => book ?? drawnBook);
  await songs.setPlace((_) => place);
  return songs;
}
