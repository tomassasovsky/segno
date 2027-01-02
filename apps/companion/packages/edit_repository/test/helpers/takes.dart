import 'dart:io';
import 'dart:typed_data';

import 'package:console_link_client/console_link_client.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wav_codec/wav_codec.dart';

/// Four loops of two seconds at a low rate: drums that are stopped once, keys
/// that are muted once, and a guitar beside them.
const pretendTake = PretendTake(
  id: '5e60a7e0000000000000000000000001',
  name: 'Paper Lanterns',
  at: '2026-12-20T21:14:00.000Z',
  bpm: 120,
  loops: 4,
  sampleRate: 8000,
  tracks: [
    PretendTrack('Drums', loops: {0, 1, 3}),
    PretendTrack('Keys', loops: {1, 2, 3}, muted: {2}, pan: 0.5),
  ],
);

/// Two loops of a bass with pedals of the whole track, left of the middle, that
/// is muted in the second one.
const pedalsTake = PretendTake(
  id: '5e60a7e0000000000000000000000003',
  name: 'Low',
  at: '2026-12-20T21:14:00.000Z',
  bpm: 120,
  loops: 2,
  sampleRate: 8000,
  tracks: [
    PretendTrack('Bass', loops: {0, 1}, muted: {1}, pan: -0.5, hasPedals: true),
  ],
);

/// A folder that is gone after the test.
Future<Directory> temporaryFolder() async {
  final folder = await Directory.systemTemp.createTemp('edit');
  addTearDown(() => folder.delete(recursive: true));
  return folder;
}

/// Writes [take] to a folder of its own.
Future<EditSource> writeTake([PretendTake take = pretendTake]) async {
  final folder = await temporaryFolder();
  await writePretendTake(folder, take);
  return EditSource(takeId: take.id, folder: folder.path);
}

/// The samples of a file, the channels one after the other in each frame.
class Wav {
  const new(this.channels, this.sampleRate, this.samples);

  /// Reads the 24 bits that a mixdown has.
  factory mixdown(String path) {
    final bytes = File(path).readAsBytesSync();
    final data = ByteData.sublistView(bytes);
    expect(String.fromCharCodes(bytes, 0, 4), 'RIFF');
    expect(data.getUint32(4, Endian.little), bytes.length - 8);
    expect(String.fromCharCodes(bytes, 8, 16), 'WAVEfmt ');
    expect(data.getUint16(20, Endian.little), 1, reason: 'not PCM');
    expect(data.getUint16(34, Endian.little), 24);
    expect(String.fromCharCodes(bytes, 36, 40), 'data');
    final size = data.getUint32(40, Endian.little);
    return Wav(
      data.getUint16(22, Endian.little),
      data.getUint32(24, Endian.little),
      [
        for (var at = 44; at < 44 + size; at += 3)
          (bytes[at] | bytes[at + 1] << 8 | data.getInt8(at + 2) << 16) /
              (1 << 23),
      ],
    );
  }

  /// Reads the floats that a take has.
  factory recorded(String path) {
    final bytes = File(path).readAsBytesSync();
    final data = ByteData.sublistView(bytes);
    // The parts of a take have a chunk of their own before the samples.
    final body = String.fromCharCodes(bytes, 36, 40) == 'data' ? 44 : 84;
    return Wav(
      data.getUint16(22, Endian.little),
      data.getUint32(24, Endian.little),
      [
        for (var at = body; at < bytes.length; at += 4)
          data.getFloat32(at, Endian.little),
      ],
    );
  }

  final int channels;
  final int sampleRate;
  final List<double> samples;

  int get frames => samples.length ~/ channels;
}

/// Writes [samples] to a file of a take.
void writeWav(
  String path,
  List<double> samples, {
  int channels = 1,
  int sampleRate = 8000,
}) => File(path)
  ..parent.createSync(recursive: true)
  ..writeAsBytesSync(
    WavCodec.encodeFloat32(
      samples: Float32List.fromList(samples),
      sampleRate: sampleRate,
      channels: channels,
    ),
  );

/// Expects [actual] to be [expected] within [slack] in each sample.
void expectSamples(
  List<double> actual,
  List<double> expected, {
  double slack = 1 / (1 << 23),
}) {
  expect(actual, hasLength(expected.length));
  for (var at = 0; at < actual.length; at++) {
    if ((actual[at] - expected[at]).abs() > slack) {
      fail('Sample $at is ${actual[at]}, not ${expected[at]}');
    }
  }
}
