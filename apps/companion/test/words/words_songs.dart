import 'package:companion_protocol/companion_protocol.dart';
import 'package:songs_repository/songs_repository.dart';

import '../playing/scripted_console.dart';

const String _verse =
    'Paper lanterns on the wire\nevery window catching fire\n'
    'say you’ll stay until the rain\nlearns the shape of both our names';
const String _chorus =
    'Hold the light, hold the line\n'
    'let it swing from your hand to mine\npaper burns but not tonight\n'
    'paper lanterns, keep us bright';

/// The song of the drawing.
const Song lanterns = Song(
  id: 'lanterns',
  name: 'Paper Lanterns',
  sessionId: 's1',
  parts: [
    SongPart(name: 'Intro', bars: 4, tracks: {2}),
    SongPart(name: 'Verse', bars: 8, tracks: {1, 2, 3, 5}, words: _verse),
    SongPart(name: 'Chorus', bars: 8, tracks: {0, 1, 2, 3, 4}, words: _chorus),
    SongPart(name: 'Verse', bars: 8, tracks: {1, 2, 3, 5}, words: _verse),
    SongPart(name: 'Chorus', bars: 8, tracks: {0, 1, 2, 3, 4}, words: _chorus),
    SongPart(name: 'Bridge', bars: 4, tracks: {2, 4}),
    SongPart(name: 'Chorus', bars: 8, tracks: {0, 1, 2, 3, 4}, words: _chorus),
    SongPart(name: 'Outro', bars: 4, tracks: {2}),
  ],
);

const SongBook lanternsBook = SongBook(
  setName: 'Friday',
  order: ['lanterns', 'bus'],
  songs: [
    lanterns,
    Song(
      id: 'bus',
      name: 'Night Bus',
      parts: [SongPart(name: 'Song', bars: 8, words: 'Last one home')],
    ),
  ],
);

const List<String> _names = [
  'Drums',
  'Bass',
  'Guitar',
  'Keys',
  'Voice',
  'Shaker',
];

/// A console with the loops of the song: four bars of two seconds.
class WordsConsole extends ScriptedConsole {
  /// One that plays the tracks of the verse.
  new() {
    rig();
    transport();
    sessions({'s1': 'Paper Lanterns'}, current: 's1');
    play(const {1, 2, 3, 5});
    run();
  }

  final WordsClock _clock = WordsClock();

  @override
  WordsClock get clock => _clock;

  /// Of one bar, in µs.
  static const int bar = 2 * Duration.microsecondsPerSecond;

  /// The tracks [sounding] play, and the others are silent.
  void play(Set<int> sounding) {
    for (final (channel, name) in _names.indexed) {
      say(
        StateKeys.track(channel),
        TrackInfo(
          name: name,
          state: TrackState.playing,
          gain: 1,
          pan: 0,
          muted: !sounding.contains(channel),
          parked: false,
          inputs: const [],
          locked: false,
          looks: const [],
        ),
      );
    }
  }

  /// The loops start now.
  void run() =>
      clock.anchor(LoopAnchor(at: clock.now, position: 0, lapMicros: 4 * bar));

  /// The loops stop, and go back to their start.
  void halt() {
    transport(playing: false);
    clock.anchor(
      LoopAnchor(
        at: clock.now,
        position: 0,
        lapMicros: 4 * bar,
        running: false,
      ),
    );
  }

  /// The player goes [bars] further.
  void pass(num bars) => clock.now += (bars * bar).round();
}

/// A [ScriptedClock] of a console that can start again.
class WordsClock extends ScriptedClock {
  @override
  ({String boot, int revision})? epoch = (boot: 'a', revision: 1);
}
