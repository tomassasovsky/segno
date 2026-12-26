import 'dart:io';
import 'dart:typed_data';

/// Writes a float WAV file of [frames], silent but for [hits]: a level for a
/// frame. With [ownChunk] it has one before its data, as the parts of a take
/// do.
String writeWav(
  Directory folder,
  String name, {
  required int frames,
  Map<int, double> hits = const {},
  double fill = 0,
  int sampleRate = 48000,
  bool ownChunk = false,
}) {
  final samples = Float32List(frames)..fillRange(0, frames, fill);
  hits.forEach((frame, level) => samples[frame] = level);
  return writeRiff(folder, name, [
    ('fmt ', formatChunk(sampleRate: sampleRate)),
    if (ownChunk) ('sgno', Uint8List(33)),
    ('data', samples.buffer.asUint8List()),
  ]);
}

/// The body of a `fmt ` chunk of one float channel.
Uint8List formatChunk({int sampleRate = 48000, int frameBytes = 4}) =>
    (ByteData(16)
          ..setUint16(0, 3, Endian.little)
          ..setUint16(2, 1, Endian.little)
          ..setUint32(4, sampleRate, Endian.little)
          ..setUint32(8, sampleRate * frameBytes, Endian.little)
          ..setUint16(12, frameBytes, Endian.little)
          ..setUint16(14, 32, Endian.little))
        .buffer
        .asUint8List();

/// Writes a RIFF file of [chunks]. A [dataSize] is written in place of the size
/// of the last one.
String writeRiff(
  Directory folder,
  String name,
  List<(String, Uint8List)> chunks, {
  String form = 'WAVE',
  int? dataSize,
}) {
  final body = BytesBuilder()..add(form.codeUnits);
  for (final (id, bytes) in chunks) {
    final size = id == 'data' ? dataSize ?? bytes.length : bytes.length;
    body
      ..add(id.codeUnits)
      ..add(_uint32(size))
      ..add(bytes)
      ..add(Uint8List(bytes.length % 2));
  }
  final file = File('${folder.path}/$name')
    ..writeAsBytesSync([
      ...'RIFF'.codeUnits,
      ..._uint32(body.length),
      ...body.takeBytes(),
    ]);
  return file.path;
}

Uint8List _uint32(int value) =>
    (ByteData(4)..setUint32(0, value, Endian.little)).buffer.asUint8List();
