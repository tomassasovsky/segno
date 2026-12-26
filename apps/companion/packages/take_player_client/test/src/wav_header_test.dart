import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:take_player_client/src/wav_header.dart';

import '../helpers/wav.dart';

void main() {
  group('readWavHeader', () {
    late Directory folder;

    setUp(() => folder = Directory.systemTemp.createTempSync('wav'));
    tearDown(() => folder.deleteSync(recursive: true));

    test('reads the rate and the length of a stem and of a part', () async {
      final stem = writeWav(folder, 'stem.wav', frames: 480);
      final part = writeWav(
        folder,
        'part.wav',
        frames: 441,
        sampleRate: 44100,
        ownChunk: true,
      );

      expect(await readWavHeader(stem), (sampleRate: 48000, frames: 480));
      expect(await readWavHeader(part), (sampleRate: 44100, frames: 441));
    });

    test('counts what is there when the size was never written', () async {
      final chunks = [('fmt ', formatChunk()), ('data', Uint8List(400))];
      final cut = writeRiff(folder, 'cut.wav', chunks, dataSize: 0);
      final long = writeRiff(folder, 'long.wav', chunks, dataSize: 4000);

      expect((await readWavHeader(cut))!.frames, 100);
      expect((await readWavHeader(long))!.frames, 100);
    });

    test('gives nothing for a file that is no sound', () async {
      final data = ('data', Uint8List(400));
      final files = [
        writeRiff(folder, 'short', [], form: ''),
        writeRiff(folder, 'image', [
          ('fmt ', formatChunk()),
          data,
        ], form: 'WEBP'),
        writeRiff(folder, 'without data', [('fmt ', formatChunk())]),
        writeRiff(folder, 'without format', [data]),
        writeRiff(folder, 'no rate', [
          ('fmt ', formatChunk(sampleRate: 0)),
          data,
        ]),
        writeRiff(folder, 'no frame', [
          ('fmt ', formatChunk(frameBytes: 0)),
          data,
        ]),
      ];

      for (final file in files) {
        expect(await readWavHeader(file), isNull, reason: file);
      }
    });
  });
}
