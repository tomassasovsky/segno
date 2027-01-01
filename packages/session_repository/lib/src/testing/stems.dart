import 'dart:typed_data';

import 'package:audio_values/audio_values.dart' show RecordedAudio;

/// The audio of an opened bundle's [stems], read from its files: empty for an
/// image a layer does not have.
Future<Map<(int, int), List<Float32List>>> stemsOf(
  Map<(int, int), List<RecordedAudio?>> stems,
) async => {
  for (final MapEntry(:key, :value) in stems.entries)
    key: [for (final audio in value) await samplesOf(audio)],
};

/// The samples of [audio].
Future<Float32List> samplesOf(RecordedAudio? audio) async =>
    Float32List.fromList([
      if (audio != null)
        await for (final block in audio.blocks()) ...block,
    ]);
