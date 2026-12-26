import 'dart:io';
import 'dart:typed_data';

/// What the header of a WAV file says of its sound.
typedef WavHeader = ({int sampleRate, int frames});

/// Reads the header of the WAV file at [path], or null when it is none.
///
/// The data can begin anywhere: the parts of a take have a chunk of their own
/// before it, and its stems do not.
///
/// Throws: a [FileSystemException] when the file cannot be read.
Future<WavHeader?> readWavHeader(String path) async {
  final file = await File(path).open();
  try {
    final length = await file.length();
    final riff = await file.read(12);
    if (riff.length < 12 ||
        _text(riff, 0) != 'RIFF' ||
        _text(riff, 8) != 'WAVE') {
      return null;
    }
    int? sampleRate;
    int? frameBytes;
    var at = riff.length;
    while (at + 8 <= length) {
      await file.setPosition(at);
      final chunk = await file.read(8);
      final size = ByteData.sublistView(chunk).getUint32(4, Endian.little);
      at += chunk.length;
      switch (_text(chunk, 0)) {
        case 'fmt ' when size >= 16 && at + size <= length:
          final format = ByteData.sublistView(await file.read(16));
          sampleRate = format.getUint32(4, Endian.little);
          frameBytes = format.getUint16(12, Endian.little);
        case 'data':
          if ((sampleRate ?? 0) == 0 || (frameBytes ?? 0) == 0) return null;
          // A recording that was cut short did not write its size.
          final there = length - at;
          final bytes = size == 0 || size > there ? there : size;
          return (sampleRate: sampleRate!, frames: bytes ~/ frameBytes!);
      }
      at += size + size % 2;
    }
    return null;
  } finally {
    await file.close();
  }
}

String _text(Uint8List bytes, int at) =>
    String.fromCharCodes(bytes, at, at + 4);
