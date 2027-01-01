import 'dart:typed_data';

import 'package:audio_values/audio_values.dart';
import 'package:test/test.dart';

void main() {
  test('RecordedSamples is one block of what it was given', () async {
    final samples = Float32List.fromList([1, 2, 3, 4]);
    expect(RecordedSamples(samples).frames, 4);
    final stereo = RecordedSamples(samples, channels: 2);
    expect(stereo.frames, 2);
    expect(await stereo.blocks().toList(), [samples]);
  });
}
