import 'dart:io';
import 'dart:typed_data';

import 'package:edit_repository/edit_repository.dart';
import 'package:edit_repository/src/recording.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/takes.dart';

void main() {
  group(Recording, () {
    late EditSource source;
    late TakeEdit edit;

    setUp(() async {
      final folder = await temporaryFolder();
      source = EditSource(takeId: 'take-1', folder: folder.path);
      edit = TakeEdit(
        source: source,
        sampleRate: 8000,
        frames: 4,
        tracks: const [],
        columns: const [],
      );
      writeWav('${folder.path}/a.wav', [0.1, 0.2]);
      writeWav('${folder.path}/b.wav', [0.3, -0.3, 0.4, -0.4], channels: 2);
    });

    test('read goes over its files, with silence around them', () {
      final recording = Recording.open(edit, ['a.wav', 'b.wav']);
      addTearDown(recording.close);
      final left = Float64List(6);
      final right = Float64List(6);

      recording.read(-1, 6, left, right);

      expectSamples(left, [0, 0.1, 0.2, 0.3, 0.4, 0]);
      expectSamples(right, [0, 0.1, 0.2, -0.3, -0.4, 0]);
      expect(recording.isMono, isFalse);
    });

    test('read takes the 24-bit numbers of a finished mix', () {
      // A WAV of two channels and two frames: the ends of the scale, and one
      // step to each side of zero.
      const samples = [
        ...[0xFF, 0xFF, 0x7F, 0x00, 0x00, 0x80],
        ...[0x01, 0x00, 0x00, 0xFF, 0xFF, 0xFF],
      ];
      final header = ByteData(44)
        ..setUint32(16, 16, Endian.little)
        ..setUint16(20, 1, Endian.little)
        ..setUint16(22, 2, Endian.little)
        ..setUint32(24, 8000, Endian.little)
        ..setUint16(32, 6, Endian.little)
        ..setUint16(34, 24, Endian.little)
        ..setUint32(40, samples.length, Endian.little);
      final bytes = header.buffer.asUint8List()
        ..setAll(0, 'RIFF'.codeUnits)
        ..setAll(8, 'WAVEfmt '.codeUnits)
        ..setAll(36, 'data'.codeUnits);
      File('${source.folder}/mix.wav').writeAsBytesSync([...bytes, ...samples]);
      final recording = Recording.open(edit, ['mix.wav', 'a.wav']);
      addTearDown(recording.close);
      final left = Float64List(4);
      final right = Float64List(4);

      recording.read(0, 4, left, right);

      const step = 1 / 0x800000;
      expectSamples(left, [1 - step, step, 0.1, 0.2], slack: step / 4);
      expectSamples(right, [-1, -step, 0.1, 0.2], slack: step / 4);
    });

    test('read says when a file cannot be read any more', () {
      final recording = Recording.open(edit, ['a.wav'])..close();

      expect(
        () => recording.read(0, 2, Float64List(2), Float64List(2)),
        throwsA(isA<EditSourceException>()),
      );
    });
  });
}
