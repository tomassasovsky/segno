import 'dart:io';
import 'dart:typed_data';

import 'package:audio_values/audio_values.dart' show RecordedAudio;
import 'package:segno_engine/segno_engine.dart' show HeldImage;

/// The 32-bit float samples of the file at [path], from byte [offset] on.
class RecordedFile extends RecordedAudio {
  /// Creates a [RecordedFile].
  const new(
    this.path, {
    required this.offset,
    required super.frames,
    super.channels,
  });

  /// The file.
  final String path;

  /// Where its samples start.
  final int offset;

  /// Throws a [FileSystemException] when the file cannot be read to the end
  /// of the recording.
  @override
  Stream<Float32List> blocks() async* {
    final block = Float32List(HeldImage.blockSamples ~/ channels * channels);
    final file = await File(path).open();
    try {
      await file.setPosition(offset);
      var left = frames * channels;
      while (left > 0) {
        final count = left < block.length ? left : block.length;
        final samples = Float32List.sublistView(block, 0, count);
        final bytes = Uint8List.sublistView(samples);
        var at = 0;
        while (at < bytes.length) {
          final read = await file.readInto(bytes, at);
          if (read == 0) {
            throw FileSystemException('shorter than its recording', path);
          }
          at += read;
        }
        yield samples;
        left -= count;
      }
    } finally {
      await file.close();
    }
  }
}
