import 'dart:io';
import 'dart:typed_data';

import 'package:ableton_preset/ableton_preset.dart';
import 'package:test/test.dart';

/// A RIFF file: a `fmt ` chunk of [format], [channels] and [bits], and
/// [data] as its samples.
Uint8List _wave(int format, int channels, int bits, Uint8List data) {
  final out = ByteData(44 + data.length)
    ..setUint32(4, 36 + data.length, Endian.little)
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, format, Endian.little)
    ..setUint16(22, channels, Endian.little)
    ..setUint16(34, bits, Endian.little)
    ..setUint32(40, data.length, Endian.little);
  return out.buffer.asUint8List()
    ..setAll(0, 'RIFF'.codeUnits)
    ..setAll(8, 'WAVEfmt '.codeUnits)
    ..setAll(36, 'data'.codeUnits)
    ..setAll(44, data);
}

Uint8List _pcm16(List<int> samples) {
  final data = ByteData(samples.length * 2);
  for (final (i, v) in samples.indexed) {
    data.setInt16(i * 2, v, Endian.little);
  }
  return data.buffer.asUint8List();
}

void main() {
  test("a wavetable's name is the file's after its category", () {
    expect(
      LiveWavetables.nameOf('Vector_Sprite_Basics Basic Shapes.wav'),
      'Basic Shapes',
    );
    expect(LiveWavetables.nameOf('Basic Shapes.wav'), isNull);
    expect(LiveWavetables.nameOf('Vector_Sprite_Basics.wav'), isNull);
  });

  test('16-bit frames read as -1..1, stereo averaged', () {
    final mono = List.filled(liveWavetableFrame, 0)..[1] = 16384;
    expect(LiveWavetables.decode(_wave(1, 1, 16, _pcm16(mono)))![1], 0.5);
    final stereo = List.filled(liveWavetableFrame * 2, 0)
      ..[2] = 32767
      ..[3] = -32768;
    expect(
      LiveWavetables.decode(_wave(1, 2, 16, _pcm16(stereo)))![1],
      closeTo(0, 1e-4),
    );
  });

  test('32-bit float frames read as they are', () {
    final data = Float32List(liveWavetableFrame)..[3] = 0.25;
    expect(
      LiveWavetables.decode(_wave(3, 1, 32, data.buffer.asUint8List()))![3],
      0.25,
    );
  });

  test('what is not whole frames of a format it reads is refused', () {
    expect(LiveWavetables.decode(Uint8List(4)), isNull);
    expect(
      LiveWavetables.decode(_wave(1, 1, 16, _pcm16(List.filled(1000, 0)))),
      isNull,
    );
    expect(
      LiveWavetables.decode(_wave(1, 1, 24, Uint8List(liveWavetableFrame * 3))),
      isNull,
    );
    expect(
      LiveWavetables.decode(
        _wave(
          1,
          1,
          16,
          _pcm16(
            List.filled(liveWavetableFrame * (liveWavetableFramesMax + 1), 0),
          ),
        ),
      ),
      isNull,
    );
  });

  test('keep copies once, and read finds it by name', () async {
    final from = Directory.systemTemp.createTempSync('wt-from-');
    final into = Directory.systemTemp.createTempSync('wt-into-');
    addTearDown(() {
      from.deleteSync(recursive: true);
      into.deleteSync(recursive: true);
    });
    final file = File('${from.path}/Vector_Sprite_Retro Chip.wav')
      ..writeAsBytesSync(
        _wave(1, 1, 16, _pcm16(List.filled(liveWavetableFrame, 100))),
      );
    final tables = LiveWavetables(Directory('${into.path}/Wavetables'));
    expect(await tables.keep(file), isTrue);
    expect(await tables.keep(file), isTrue);
    expect(await tables.keep(File('${from.path}/Chip.wav')), isFalse);
    expect(await tables.read('Chip'), hasLength(liveWavetableFrame));
    expect(await tables.read('Missing'), isNull);
    expect(Directory('${into.path}/Wavetables').listSync(), hasLength(1));
  });

  test('reads an extensible header by its sub-format', () {
    final plain = _wave(3, 1, 32, Uint8List(liveWavetableFrame * 4));
    // The same file with a 40-byte `fmt ` chunk naming float as sub-format.
    final out = ByteData(plain.length + 24);
    out.buffer.asUint8List()
      ..setAll(0, plain.sublist(0, 36))
      ..setAll(60, plain.sublist(36));
    out
      ..setUint32(4, out.lengthInBytes - 8, Endian.little)
      ..setUint32(16, 40, Endian.little)
      ..setUint16(20, 0xFFFE, Endian.little)
      ..setUint16(44, 3, Endian.little);
    expect(
      LiveWavetables.decode(out.buffer.asUint8List()),
      hasLength(liveWavetableFrame),
    );
  });

  test('a folder or file it cannot reach keeps and reads nothing', () async {
    final into = Directory.systemTemp.createTempSync('wt-into-');
    addTearDown(() {
      Process.runSync('chmod', ['-R', 'u+rwx', into.path]);
      into.deleteSync(recursive: true);
    });
    final tables = LiveWavetables(Directory('${into.path}/Wavetables'));
    expect(await tables.read('Chip'), isNull);
    expect(
      await tables.keep(File('${into.path}/Vector_Sprite_Retro Chip.wav')),
      isFalse,
    );
    final folder = Directory('${into.path}/Wavetables')..createSync();
    final locked = File('${folder.path}/Vector_Sprite_Retro Chip.wav')
      ..writeAsBytesSync(
        _wave(1, 1, 16, _pcm16(List.filled(liveWavetableFrame, 100))),
      );
    Process.runSync('chmod', ['000', locked.path]);
    expect(await tables.read('Chip'), isNull);
  });
}
