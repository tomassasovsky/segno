import 'package:document_store_client/testing.dart';
import 'package:songs_repository/songs_repository.dart';

typedef _Plan = List<(String name, int bars, Set<int> tracks)>;

const _Plan _long = [
  ('Intro', 4, {2}),
  ('Verse', 8, {0, 1, 2}),
  ('Chorus', 8, {0, 1, 2, 3, 4}),
  ('Verse', 8, {0, 1, 2, 5}),
  ('Chorus', 8, {0, 1, 2, 3, 4, 5, 7}),
  ('Bridge', 4, {3, 4}),
  ('Chorus', 8, {0, 1, 2, 3, 4, 5, 6, 7}),
  ('Outro', 4, {2, 3}),
];
const _Plan _short = [
  ('Intro', 4, {1, 5}),
  ('Verse', 8, {0, 1, 5}),
  ('Lift', 4, {1, 3, 5}),
  ('Chorus', 8, {0, 1, 3, 4, 5}),
  ('Outro', 4, {0, 5, 7}),
];

const String verseWords =
    'Paper lanterns on the wire\n'
    'every window catching fire\n'
    'say you’ll stay until the rain\n'
    'learns the shape of both our names';

Song _planned(String name, double bpm, _Plan plan, {String? session}) => Song(
  id: name,
  name: name,
  bpm: bpm,
  sessionId: session,
  sessionName: session == null ? null : name,
  parts: [
    for (final (part, bars, tracks) in plan)
      SongPart(
        name: part,
        bars: bars,
        tracks: tracks,
        words: part == 'Verse' ? verseWords : '',
      ),
  ],
);

/// The songs of the drawing. The pretend console has the sessions of the first
/// two, and no longer that of the third.
final SongBook plannedBook = SongBook(
  setName: 'Friday at The Vault',
  order: const ['Paper Lanterns', 'Night Bus', 'Slow Tide', 'Salt and Copper'],
  songs: [
    _planned('Paper Lanterns', 96, _long, session: 's-20261120-200000'),
    _planned('Night Bus', 118, _short, session: 's-20261121-200000'),
    _planned('Slow Tide', 78, _long, session: 's-gone'),
    _planned('Salt and Copper', 106, _short),
    _planned('Idea from Tuesday', 92, const [
      ('Loop', 4, {2, 3}),
    ]),
  ],
);

/// A repository with [book], in an app that was left on Songs with the first
/// one.
Future<SongsRepository> plannedSongs({SongBook? book}) async {
  final songs = SongsRepository(documents: FakeDocumentStore());
  final kept = book ?? plannedBook;
  await songs.change((_) => kept);
  await songs.setPlace(
    (_) => PlayingPlace(songId: kept.order.firstOrNull, page: 'songs'),
  );
  return songs;
}
