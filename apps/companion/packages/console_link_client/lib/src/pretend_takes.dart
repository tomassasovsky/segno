import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/src/link_exception.dart';
import 'package:console_link_client/src/pretend_take.dart';

/// The takes of the pretend console, the newest first. Their rate is low, so
/// that a phone makes one in a moment.
const List<PretendTake> kPretendTakes = [
  PretendTake(
    id: '5e60a7e0000000000000000000000003',
    name: 'Rehearsal at home',
    at: '2026-12-22T19:40:00.000Z',
    bpm: 96,
    loops: 7,
    sampleRate: _rate,
    tracks: [
      PretendTrack('Drums', loops: {0, 1, 2, 3, 5, 6}, pedals: 'comp eq'),
      PretendTrack(
        'Bass',
        loops: {1, 2, 3, 4, 5, 6},
        pan: -0.25,
        pedals: 'overdrive',
      ),
      PretendTrack(
        'Keys',
        loops: {2, 3, 4, 5, 6},
        muted: {5},
        pan: 0.5,
        pedals: 'tremolo reverb',
        presses: [
          (loop: 3, pedal: 0, on: false),
          (loop: 6, pedal: 0, on: true),
        ],
      ),
    ],
  ),
  PretendTake(
    id: '5e60a7e0000000000000000000000002',
    name: 'Open mic, Harbour Bar',
    at: '2026-12-12T22:05:00.000Z',
    bpm: 118,
    loops: 10,
    sampleRate: _rate,
    tracks: [
      PretendTrack('Bass', loops: {0, 1, 2, 3, 4, 5, 8, 9}, pedals: 'comp'),
      PretendTrack('Drums', loops: {2, 3, 4, 5, 6, 7, 8, 9}),
      PretendTrack(
        'Lead',
        loops: {4, 5, 8},
        pan: 0.3,
        pedals: 'overdrive delay',
        presses: [(loop: 8, pedal: 1, on: true)],
      ),
    ],
  ),
  PretendTake(
    id: '5e60a7e0000000000000000000000001',
    name: 'Just playing',
    at: '2026-12-06T16:20:00.000Z',
    bpm: 104,
    loops: 8,
    sampleRate: _rate,
    tracks: [
      PretendTrack(
        'Guitar',
        loops: {0, 1, 2, 3, 4, 5, 6, 7},
        pedals: 'overdrive spring',
      ),
      PretendTrack(
        'Voice',
        loops: {2, 3, 6},
        muted: {6},
        pedals: 'gate reverb',
      ),
    ],
  ),
];

const int _rate = 24000;

/// What the console lists of [kPretendTakes].
final TakesInfo kPretendTakeList = TakesInfo([
  for (final take in kPretendTakes)
    TakeItem(
      id: take.id,
      name: take.name,
      at: DateTime.parse(take.at),
      seconds: take.frames / take.sampleRate,
      stems: StemsStatus.ready,
      // Its audio: the master and the input in two channels, the stems in one.
      // The rest is a few kilobytes.
      bytes:
          take.frames *
          Float32List.bytesPerElement *
          (4 + 2 * take.tracks.length),
    ),
]);

/// Makes the files of [kPretendTakes], and keeps those of the last one that was
/// asked for.
class PretendTakeFiles {
  String? _id;
  Future<Map<String, Uint8List>>? _files;

  /// The files of the take [id], by their names.
  ///
  /// Throws: a [NotFound] when there is no such take, a [NoSpace] when it
  /// cannot be made here.
  Future<Map<String, Uint8List>> of(String id) async {
    final take = kPretendTakes.where((take) => take.id == id).firstOrNull;
    if (take == null) throw const NotFound();
    if (_id != id) {
      _id = id;
      _files = _make(take);
    }
    try {
      return await _files!;
    } on FileSystemException {
      _id = null;
      throw const NoSpace();
    }
  }

  static Future<Map<String, Uint8List>> _make(PretendTake take) async {
    final folder = await Directory.systemTemp.createTemp('segno-take');
    try {
      final path = folder.path;
      // Not on the isolate that draws.
      return await Isolate.run(() => _write(take, path));
    } finally {
      await folder.delete(recursive: true);
    }
  }

  static Future<Map<String, Uint8List>> _write(
    PretendTake take,
    String path,
  ) async {
    final folder = Directory(path);
    await writePretendTake(folder, take);
    return {
      await for (final file in folder.list(recursive: true))
        if (file is File)
          file.path.substring(path.length + 1): await file.readAsBytes(),
    };
  }
}

/// What the console says of the file [name] with [bytes].
TakeFileInfo pretendFileInfo(String name, Uint8List bytes) => TakeFileInfo(
  name: name,
  bytes: bytes.length,
  etag: '"${bytes.length}-1"',
  frames: name.endsWith('.wav') ? _samplesOf(bytes).frames : null,
);

/// The picture of a take from its [files]: the highest sample of the master in
/// each of [kPeakCount] stretches.
Uint8List pretendPeaks(Map<String, Uint8List> files) {
  final masters = [
    for (final name in files.keys.toList()..sort())
      if (name.startsWith('master-')) _samplesOf(files[name]!),
  ];
  final frames = masters.fold(0, (sum, part) => sum + part.frames);
  final peaks = Float64List(kPeakCount);
  var frame = 0;
  for (final part in masters) {
    for (var at = 0; at < part.frames; at++, frame++) {
      final peak = frame * kPeakCount ~/ frames;
      for (var channel = 0; channel < part.channels; channel++) {
        final sample = part.sample(at * part.channels + channel).abs();
        peaks[peak] = math.max(peaks[peak], sample);
      }
    }
  }
  return Uint8List.fromList([
    for (final peak in peaks) math.min(255, (peak * 255).round()),
  ]);
}

/// The samples of a [wav] of 32-bit floats, which are its last chunk.
({int channels, int frames, double Function(int index) sample}) _samplesOf(
  Uint8List wav,
) {
  final data = ByteData.sublistView(wav);
  var chunk = 12;
  int length() => data.getUint32(chunk + 4, Endian.little);
  while (String.fromCharCodes(wav, chunk, chunk + 4) != 'data') {
    chunk += 8 + length();
  }
  final channels = data.getUint16(22, Endian.little);
  final start = chunk + 8;
  return (
    channels: channels,
    frames: length() ~/ (4 * channels),
    sample: (index) => data.getFloat32(start + index * 4, Endian.little),
  );
}
