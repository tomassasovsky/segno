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

    test('read says when a file cannot be read any more', () {
      final recording = Recording.open(edit, ['a.wav'])..close();

      expect(
        () => recording.read(0, 2, Float64List(2), Float64List(2)),
        throwsA(isA<EditSourceException>()),
      );
    });
  });
}
