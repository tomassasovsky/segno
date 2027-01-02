import 'dart:math' as math;
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/src/pretend_pedals.dart';
import 'package:console_link_client/src/pretend_sounds.dart';

/// How many bars every loop of the pretend console has.
const int kPretendBars = 4;

/// Sixteenth notes in a loop, for its picture.
const int _steps = kPretendBars * 16;

/// A session of the pretend console.
class PretendSong {
  /// Creates a [PretendSong].
  const new(
    this.id,
    this.name,
    this.bpm, {
    this.loops = const {0, 1, 2, 3, 5, 7},
  });

  /// `SessionItem.id`.
  final String id;

  /// Its name.
  final String name;

  /// Its tempo.
  final double bpm;

  /// The tracks that hold a loop.
  final Set<int> loops;
}

/// The sessions of the pretend console: the first set of the drawing, and one
/// where nothing is recorded yet.
const List<PretendSong> kPretendSongs = [
  PretendSong('s-20261120-200000', 'Paper Lanterns', 96),
  PretendSong('s-20261121-200000', 'Night Bus', 118),
  PretendSong('s-20261122-200000', 'Slow Tide', 78),
  PretendSong('s-20261123-200000', 'Salt and Copper', 106),
  PretendSong('s-20261124-200000', 'Idea from Tuesday', 92, loops: {2, 3}),
  PretendSong('s-20261125-200000', 'New idea', 100, loops: {}),
];

/// The sound a board came from, and the pedals as it had them.
class PretendSound {
  /// Creates a [PretendSound].
  const new({required this.id, required this.name, required this.pedals});

  /// Its `SoundInfo.id`.
  final String id;

  /// Its name.
  final String name;

  /// Its pedals.
  final List<PretendPedal> pedals;
}

/// A ready sound that can be loaded.
typedef PretendShelfSound = ({
  String id,
  String family,
  String name,
  List<String> kinds,
});

/// The ready sounds of the shelf.
final List<PretendShelfSound> kPretendShelf = [
  for (final MapEntry(key: family, value: sounds) in kPretendSounds.entries)
    for (final MapEntry(key: name, value: kinds) in sounds.entries)
      (
        id: _idOf('$family $name'),
        family: family,
        name: name,
        kinds: kinds.split(' '),
      ),
];

/// What the player saved already. The second pedal is a hosted plugin.
final PretendSound kPretendSaved = PretendSound(
  id: 'mine-1',
  name: 'Old tape',
  pedals: [.fresh('', 'vinyl'), .fresh('', 'Tape Machine')],
);

String _idOf(String name) =>
    name.toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), '-');

/// A track of a [PretendRig].
class PretendTrackValues {
  /// Creates a [PretendTrackValues].
  new(
    this.name, {
    required this.recorded,
    required this.gain,
    required this.pan,
    required this.muted,
    required this.inputs,
  });

  /// Its name.
  String name;

  /// Whether it holds a loop.
  final bool recorded;

  /// `TrackInfo.gain`.
  double gain;

  /// `TrackInfo.pan`.
  double pan;

  /// `TrackInfo.muted`.
  bool muted;

  /// `TrackInfo.parked`.
  bool parked = false;

  /// `TrackInfo.inputs`, one for each of its lanes.
  final List<int> inputs;

  /// The outputs it plays in.
  List<int> outputs = [0];

  /// `TrackListen.solo`.
  bool solo = false;

  /// `TrackListen.through`.
  MonitorThrough through = .off;

  /// `TrackDirection.reversed`.
  bool reversed = false;
}

/// An input of a [PretendRig].
class PretendInputValues {
  /// Creates a [PretendInputValues].
  new(this.name, this.source, {required this.gain, this.outputs = const [0]});

  /// Its name.
  String name;

  /// What plays into it at first.
  final InputSource source;

  /// `InputInfo.gain`.
  double gain;

  /// `InputInfo.pan`.
  double pan = 0;

  /// `InputInfo.muted`.
  bool muted = false;

  /// The outputs it is heard in, unless it is never heard.
  List<int> outputs;

  /// `InputInfo.heard`.
  InputHeard heard = .on;
}

/// What one session of the pretend console holds. It keeps the player's
/// changes while another one is open.
class PretendRig {
  /// The rig of the drawing, for [song].
  new of(PretendSong song)
    : bpm = song.bpm,
      _turn = kPretendSongs.indexOf(song),
      tracks = [
        for (final (channel, (name, gain, pan, input)) in _tracks.indexed)
          PretendTrackValues(
            name,
            recorded: song.loops.contains(channel),
            gain: gain,
            pan: pan,
            muted: channel == 0 || channel == 7,
            inputs: [?input],
          ),
      ] {
    _put('input:0', 'gate reverb delay harmony', off: const {2, 3});
    _put('input:1', 'overdrive chorus delay spring', off: const {0, 2});
    _put('input:2', 'tremolo reverb');
    _put('track:0', 'comp eq');
    _put('track:1', 'comp');
    _put('track:2', 'chorus delay');
    _put('track:3', 'mod reverb');
    _put('track:4', 'gate reverb comp eq');
    _put('track:6', 'overdrive delay');
    _put('track:7', 'reverb');
    sounds['track:4'] = PretendSound(
      id: _idOf('Vocal Close Reverb'),
      name: 'Close Reverb',
      pedals: pedalsOf('track:4'),
    );
  }

  // The name, the gain, the pan and the input of each track.
  static const List<(String, double, double, int?)> _tracks = [
    ('Drums', 1, 0, null),
    ('Bass', 0.856, 0, null),
    ('Guitar', 0.903, -0.32, null),
    ('Keys', 0.766, 0.32, 2),
    ('Voice', 0.856, 0, 0),
    ('Shaker', 0.526, 0.44, null),
    ('Lead', 0.766, -0.2, 1),
    ('Claps', 0.563, 0, null),
  ];

  /// Its tempo.
  double bpm;

  /// Beats in a bar, and the note that a beat is.
  (int, int) signature = (4, 4);

  /// Its tracks, by channel.
  final List<PretendTrackValues> tracks;

  /// Its inputs, by id.
  final Map<int, PretendInputValues> inputs = {
    0: PretendInputValues(
      'Vocal mic',
      InputSource.mic,
      gain: 0.856,
      outputs: const [0, 1],
    ),
    1: PretendInputValues('Guitar', InputSource.guitar, gain: 0.766),
    2: PretendInputValues('Keyboard', InputSource.keys, gain: 0.903),
  };

  /// The pedals of each chain that has some, by `BoardPlace.text`.
  final Map<String, List<PretendPedal>> chains = {};

  /// The sound each spot came from.
  final Map<String, PretendSound?> sounds = {};

  /// The spots whose echoes end with Stop.
  final Set<String> cut = {};

  // Another song has its beats elsewhere.
  final int _turn;

  late final Map<int, Uint8List> _pictures = {
    for (final channel in tracks.indexed.map((track) => track.$1))
      channel: _picture(channel),
  };

  /// Whether a track holds a loop.
  bool get hasLoops => tracks.any((track) => track.recorded);

  /// The pedals on [chain].
  List<PretendPedal> pedalsOf(String chain) => chains[chain] ?? const [];

  /// The picture of the loop at [channel].
  Uint8List pictureOf(int channel) => _pictures[channel]!;

  /// How loud the loop at [channel] is at [position], 0 to 1.
  double levelOf(int channel, double position) =>
      pictureOf(channel)[(position * kPeakCount).floor()] / 255;

  void _put(String chain, String kinds, {Set<int> off = const {}}) =>
      chains[chain] = [
        for (final (index, kind) in kinds.split(' ').indexed)
          PretendPedal.fresh('$chain-$index', kind, on: !off.contains(index)),
      ];

  // For each track: how fast a note dies away, in sixteenths, and how loud one
  // is on each sixteenth of a bar.
  static const List<(double, String)> _notes = [
    (1.2, '9040804090907040'),
    (2.5, '8008006080060060'),
    (1.6, '7065064050605060'),
    (60, '5000000000000000'),
    (4, '7065040070600500'),
    (0.7, '5353535353535353'),
    (3, '8000706000805000'),
    (0.8, '0000900000009000'),
  ];

  Uint8List _picture(int channel) {
    final (decay, bar) = _notes[channel];
    final picture = Uint8List(kPeakCount);
    for (var step = 0; step < _steps; step++) {
      // The bars are a little different, as if somebody played them.
      final loud =
          int.parse(bar[(step + _turn) % bar.length]) / 10 +
          0.04 * math.sin(step * 2.4 + channel);
      if (loud < 0.1) continue;
      final from = step * kPeakCount ~/ _steps;
      for (var at = from; at < kPeakCount; at++) {
        final age = (at - from) * _steps / kPeakCount;
        final peak = 255 * loud * math.exp(-age / decay);
        if (peak < 1) break;
        picture[at] = math.max(picture[at], peak.round());
      }
    }
    return picture;
  }
}
