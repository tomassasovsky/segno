import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/src/pretend_effects.dart';
import 'package:console_link_client/src/pretend_pedals.dart';
import 'package:meta/meta.dart';

/// A take to write with [writePretendTake]: a few passes of one loop, which its
/// tracks play in or leave out.
@immutable
class PretendTake {
  /// Creates a [PretendTake].
  const new({
    required this.id,
    required this.name,
    required this.at,
    required this.bpm,
    required this.loops,
    required this.tracks,
    this.beats = 4,
    this.sampleRate = 48000,
  });

  /// A take of seven loops and three tracks. The tracks come in one after the
  /// other, the drums are stopped once, the keys are muted once, and all of it
  /// takes 21 seconds.
  static const PretendTake sample = PretendTake(
    id: '5e60a7e0000000000000000000000001',
    name: 'Paper Lanterns',
    at: '2026-12-20T21:14:00.000Z',
    bpm: 96,
    loops: 7,
    tracks: [
      PretendTrack('Drums', loops: {0, 1, 2, 3, 5, 6}),
      PretendTrack('Bass', loops: {1, 2, 3, 4, 5, 6}, pan: -0.25),
      PretendTrack('Keys', loops: {2, 3, 4, 5, 6}, muted: {5}, pan: 0.5),
    ],
  );

  /// Its take id: 32 hexadecimal digits.
  final String id;

  /// Its name.
  final String name;

  /// When it was recorded, as ISO 8601.
  final String at;

  /// Its tempo. One loop is one bar.
  final double bpm;

  /// How often the loop goes round. A take with none has no columns.
  final int loops;

  /// Its tracks, by channel.
  final List<PretendTrack> tracks;

  /// Beats in a bar, of quarter notes.
  final int beats;

  /// Frames per second.
  final int sampleRate;

  int get _beatFrames => (sampleRate * 60 / bpm).round();

  /// The frames of one loop.
  int get loopFrames => _beatFrames * beats;

  /// The frame the first loop begins on. Before it is half a beat of nothing,
  /// then the bar the first loop was recorded in.
  int get firstLoop => _beatFrames ~/ 2 + loopFrames;

  /// The frames of the whole take. It goes on for a beat after the last loop.
  int get frames => firstLoop + loops * loopFrames + _beatFrames;

  /// The pedals that the track at [channel] was recorded with, as they were
  /// set when the take began.
  List<PretendPedal> pedalsOf(int channel) {
    final PretendTrack(:pedals, :presses) = tracks[channel];
    return [
      for (final (index, kind)
          in pedals.split(' ').where((kind) => kind.isNotEmpty).indexed)
        PretendPedal.fresh(
          _slotOf(channel, index),
          kind,
          // The first press changes how it was.
          on:
              !(presses
                      .where((press) => press.pedal == index)
                      .firstOrNull
                      ?.on ??
                  false),
        ),
    ];
  }

  /// The switches of [pedalsOf] that moved, in order.
  List<PedalPress> pressesOf(int channel) => [
    for (final press in tracks[channel].presses)
      PedalPress(
        frame: firstLoop + press.loop * loopFrames,
        slot: _slotOf(channel, press.pedal),
        on: press.on,
      ),
  ];

  static String _slotOf(int channel, int pedal) => 'take-$channel-$pedal';
}

/// A switch that moved at the start of a loop: that of a pedal, by its place in
/// [PretendTrack.pedals].
typedef PretendPress = ({int loop, int pedal, bool on});

/// A track of a [PretendTake].
@immutable
class PretendTrack {
  /// Creates a [PretendTrack].
  const new(
    this.name, {
    required this.loops,
    this.muted = const {},
    this.pan = 0,
    this.pedals = '',
    this.presses = const [],
    this.hasPedals = false,
  });

  /// Its name.
  final String name;

  /// The loops it plays in, from 0.
  final Set<int> loops;

  /// Those of [loops] in which it is muted: only its dry stem has them.
  final Set<int> muted;

  /// Its place from -1 (left) to 1 (right).
  final double pan;

  /// What it was recorded with: keys of the pretend console's pedals, with a
  /// space between them.
  final String pedals;

  /// The pedals that were switched during the take, in order.
  final List<PretendPress> presses;

  /// Whether it had pedals of the whole track. They make it half as loud, which
  /// is in the file of what was heard of it and in no lane.
  final bool hasPedals;
}

/// Writes [take] to the folder [to] with the files of a finished take that a
/// companion can download: the manifest, the event log, the master in two parts
/// that meet in the middle of a loop, one input as heard, a wet and a dry stem
/// for each track, and what was heard of one with pedals of its own.
///
/// The same take always gives the same bytes. The parts have no digest in the
/// manifest.
Future<void> writePretendTake(Directory to, PretendTake take) async {
  final writer = _TakeWriter(to, take);
  await Directory('${to.path}/stems/wet').create(recursive: true);
  await Directory('${to.path}/stems/dry').create();
  await Directory('${to.path}/stems/heard').create();

  final frames = take.frames;
  final master = Float32List(frames * 2);
  for (final (channel, track) in take.tracks.indexed) {
    final wet = _heardOf(
      take,
      channel,
      pedals: take.pedalsOf(channel),
      presses: take.pressesOf(channel),
      muted: true,
    );
    if (track.hasPedals) {
      final heard = Float32List(frames * 2);
      _mix(wet, into: heard, pan: track.pan, gain: 0.5);
      await writer.stem('stems/heard/track$channel.wav', heard, channels: 2);
      _mix(wet, into: master, pan: track.pan, gain: 0.5);
    } else {
      _mix(wet, into: master, pan: track.pan);
    }
    await writer.stem('stems/wet/track$channel-lane0.wav', wet);
    await writer.stem(
      'stems/dry/track$channel-lane0.wav',
      _dryOf(take, channel),
    );
  }

  // What was played to record the first loop.
  final played = Float32List(frames)
    ..setAll(take.firstLoop - take.loopFrames, _loopOf(take, 0));
  final input = Float32List(frames * 2);
  _mix(played, into: input, pan: 0);
  _mix(played, into: master, pan: 0);

  final seam = take.firstLoop + take.loops * take.loopFrames ~/ 2 + 1;
  await writer.part(
    'master',
    0,
    1,
    Float32List.sublistView(master, 0, seam * 2),
  );
  await writer.part('master', 0, 2, Float32List.sublistView(master, seam * 2));
  await writer.part('input-0', 1, 1, input);

  await File('${to.path}/events.log').writeAsBytes(_eventLog(take));
  await writer.json('performance.json', _manifest(take, writer.parts));
  await writer.json('stems/stems.json', {
    'version': 1,
    'lanes': [
      for (final channel in take.tracks.indexed.map((track) => track.$1))
        {
          'channel': channel,
          'lane': 0,
          'dry': 'stems/dry/track$channel-lane0.wav',
          'wet': 'stems/wet/track$channel-lane0.wav',
        },
    ],
    'tracks': [
      for (final (channel, track) in take.tracks.indexed)
        if (track.hasPedals)
          {'channel': channel, 'heard': 'stems/heard/track$channel.wav'},
    ],
  });
}

/// The track at [channel] of [take] through [pedals] that [presses] switch, in
/// two channels. Without [muted] it is heard where it was muted too.
Float32List remakePretendTrack(
  PretendTake take,
  int channel, {
  required List<PretendPedal> pedals,
  required List<PedalPress> presses,
  required bool muted,
}) {
  final sound = Float32List(take.frames * 2);
  _mix(
    _heardOf(take, channel, pedals: pedals, presses: presses, muted: muted),
    into: sound,
    pan: take.tracks[channel].pan,
  );
  return sound;
}

Float32List _heardOf(
  PretendTake take,
  int channel, {
  required List<PretendPedal> pedals,
  required List<PedalPress> presses,
  required bool muted,
}) {
  final heard = playThrough(
    _dryOf(take, channel),
    pedals,
    presses: presses,
    sampleRate: take.sampleRate,
  );
  if (muted) {
    for (final pass in take.tracks[channel].muted) {
      final at = take.firstLoop + pass * take.loopFrames;
      heard.fillRange(at, at + take.loopFrames, 0);
    }
  }
  return heard;
}

/// What the track at [channel] plays, without pedals and mutes.
Float32List _dryOf(PretendTake take, int channel) {
  final loop = _loopOf(take, channel);
  final dry = Float32List(take.frames);
  for (final pass in take.tracks[channel].loops) {
    dry.setAll(take.firstLoop + pass * take.loopFrames, loop);
  }
  return dry;
}

/// One loop of [channel]: a note on each beat that dies away before the next
/// one, higher for a higher channel.
Float32List _loopOf(PretendTake take, int channel) {
  const steps = [1.0, 1.5, 1.25, 1.5];
  final beat = take._beatFrames;
  return Float32List.fromList([
    for (var frame = 0; frame < take.loopFrames; frame++)
      if ((frame ~/ beat, frame % beat) case (final note, final at))
        0.2 *
            math.exp(-8 * at / beat) *
            math.sin(
              2 *
                  math.pi *
                  110 *
                  (channel + 1) *
                  steps[note % steps.length] *
                  at /
                  take.sampleRate,
            ),
  ]);
}

/// Adds the mono [from] to the stereo [into], with the console's pan law: the
/// near side stays as it is.
void _mix(
  Float32List from, {
  required Float32List into,
  required double pan,
  double gain = 1,
}) {
  final far = math.cos(pan.abs() * math.pi / 2);
  final left = gain * (pan > 0 ? far : 1.0);
  final right = gain * (pan < 0 ? far : 1.0);
  for (var frame = 0; frame < from.length; frame++) {
    into[frame * 2] += from[frame] * left;
    into[frame * 2 + 1] += from[frame] * right;
  }
}

Map<String, Object?> _manifest(
  PretendTake take,
  List<Map<String, Object?>> parts,
) {
  List<Map<String, Object?>> tracks(String state) => [
    for (final (channel, track) in take.tracks.indexed)
      {
        'channel': channel,
        'name': track.name,
        'state': state,
        'solo': false,
        'lanes': [
          {'lane': 0, 'pan': track.pan, 'muted': false},
        ],
      },
  ];
  return {
    'slug': take.name,
    'take_id': take.id,
    'sample_rate': take.sampleRate,
    'capture_frames': take.frames,
    'channel_layout': {
      'captured_inputs': [0],
    },
    'encoding': 'f32',
    'overs': 0,
    'parts': parts,
    'layers': <Object?>[],
    'armSnapshot': {
      'capturedAt': take.at,
      'tempoBpm': take.bpm,
      'tracks': tracks('empty'),
      'inputs': [
        {'input': 0, 'name': 'Guitar'},
      ],
    },
    'disarmSnapshot': {'tempoBpm': take.bpm, 'tracks': tracks('stopped')},
    'finalized': true,
  };
}

/// `events.log` as the engine writes it
/// (`docs/formats/performance-event-log-format.md`), with what tells the loops
/// and the tracks.
Uint8List _eventLog(PretendTake take) {
  const version = 30;
  final log = BytesBuilder()
    ..add('PLEV'.codeUnits)
    ..add(
      _bytes(
        8,
        (data) => data
          ..setUint32(0, version, Endian.little)
          ..setInt32(4, take.sampleRate, Endian.little),
      ),
    );
  void entry(int frame, int code, ByteData Function(ByteData payload) fill) {
    log
      ..add(
        _bytes(
          12,
          (data) => data
            ..setUint64(0, frame, Endian.little)
            ..setInt32(8, code, Endian.little),
        ),
      )
      ..add(_bytes(16, fill));
  }

  void ints(int frame, int code, int a, int b, [int c = 0]) => entry(
    frame,
    code,
    (payload) => payload
      ..setInt32(0, a, Endian.little)
      ..setInt32(4, b, Endian.little)
      ..setInt32(8, c, Endian.little),
  );
  void runs(int frame, int channel, {required bool on}) =>
      ints(frame, _sourceTransport, channel, 0, on ? 3 : 4);

  ints(0, _perfArmed, 0, 0);
  ints(take.firstLoop, _loopLocked, take.loopFrames, 0);
  final recorded = <int>{};
  for (var pass = 0; pass <= take.loops; pass++) {
    final top = take.firstLoop + pass * take.loopFrames;
    for (final (channel, track) in take.tracks.indexed) {
      final muted = track.muted.contains(pass);
      if (muted != track.muted.contains(pass - 1)) {
        entry(
          top,
          _setLaneMute,
          (payload) => payload
            ..setInt32(0, channel, Endian.little)
            ..setFloat32(8, muted ? 1 : 0, Endian.little),
        );
      }
      final plays = track.loops.contains(pass);
      if (plays == track.loops.contains(pass - 1)) continue;
      if (plays && recorded.add(channel)) ints(top, _recordEnd, channel, 1);
      runs(top, channel, on: plays);
    }
    if (pass == take.loops) {
      ints(top, _transportHeld, 0, 0);
    } else {
      entry(
        top,
        _fxTempo,
        (payload) => payload
          ..setFloat32(8, 1 / take._beatFrames, Endian.little)
          ..setUint8(12, take.beats)
          ..setUint8(13, 4),
      );
    }
  }
  return log.takeBytes();
}

const int _setLaneMute = 29;
const int _recordEnd = 301;
const int _loopLocked = 302;
const int _perfArmed = 315;
const int _transportHeld = 316;
const int _sourceTransport = 323;
const int _fxTempo = 332;

Uint8List _bytes(int length, ByteData Function(ByteData data) fill) =>
    Uint8List.sublistView(fill(ByteData(length)));

/// Writes the files of a take and remembers its parts.
class _TakeWriter {
  new(this._to, this._take);

  final Directory _to;
  final PretendTake _take;

  /// The manifest's `parts`.
  final List<Map<String, Object?>> parts = [];

  Future<void> json(String name, Map<String, Object?> json) =>
      File('${_to.path}/$name')
          .writeAsString(const JsonEncoder.withIndent('  ').convert(json));

  Future<void> stem(String name, Float32List samples, {int channels = 1}) =>
      _wav(name, samples, channels: channels);

  /// A recorded part has the take's id, its stream and its place in it between
  /// the format and the samples.
  Future<void> part(
    String stream,
    int number,
    int index,
    Float32List samples,
  ) async {
    final name = '$stream-${'$index'.padLeft(3, '0')}.wav';
    final chunk = BytesBuilder()
      ..add('sgno'.codeUnits)
      ..add(_bytes(4, (data) => data..setUint32(0, 32, Endian.little)))
      ..add([
        for (var at = 0; at < 32; at += 2)
          int.parse(_take.id.substring(at, at + 2), radix: 16),
      ])
      ..add(
        _bytes(
          16,
          (data) => data
            ..setUint16(0, number, Endian.little)
            ..setUint16(2, index, Endian.little),
        ),
      );
    final bytes = await _wav(
      name,
      samples,
      channels: 2,
      chunk: chunk.takeBytes(),
    );
    parts.add({
      'stream': number,
      'index': index,
      'file': name,
      'frames': samples.length ~/ 2,
      'bytes': bytes,
      'overs': 0,
    });
  }

  /// Writes a WAV file of 32-bit floats, and says how long it is.
  Future<int> _wav(
    String name,
    Float32List samples, {
    required int channels,
    List<int> chunk = const [],
  }) async {
    final frame = channels * Float32List.bytesPerElement;
    final wav = BytesBuilder()
      ..add('RIFF'.codeUnits)
      ..add(
        _bytes(
          4,
          (data) => data
            ..setUint32(
              0,
              36 + chunk.length + samples.lengthInBytes,
              Endian.little,
            ),
        ),
      )
      ..add('WAVEfmt '.codeUnits)
      ..add(
        _bytes(
          20,
          (data) => data
            ..setUint32(0, 16, Endian.little)
            ..setUint16(4, 3, Endian.little)
            ..setUint16(6, channels, Endian.little)
            ..setUint32(8, _take.sampleRate, Endian.little)
            ..setUint32(12, _take.sampleRate * frame, Endian.little)
            ..setUint16(16, frame, Endian.little)
            ..setUint16(18, 32, Endian.little),
        ),
      )
      ..add(chunk)
      ..add('data'.codeUnits)
      ..add(
        _bytes(
          4,
          (data) => data..setUint32(0, samples.lengthInBytes, Endian.little),
        ),
      )
      ..add(Uint8List.sublistView(samples));
    final length = wav.length;
    await File('${_to.path}/$name').writeAsBytes(wav.takeBytes());
    return length;
  }
}
