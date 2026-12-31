@Tags(['fuzz'])
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart';

const _frames = 70000;

/// A mono float WAV of [samples].
Uint8List _wav(List<double> samples) {
  final file = ByteData(44 + samples.length * 4);
  void text(int at, String value) =>
      Uint8List.sublistView(file).setAll(at, value.codeUnits);
  text(0, 'RIFF');
  text(8, 'WAVEfmt ');
  text(36, 'data');
  file
    ..setUint32(4, 36 + samples.length * 4, Endian.little)
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 3, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, 48000, Endian.little)
    ..setUint32(28, 48000 * 4, Endian.little)
    ..setUint16(32, 4, Endian.little)
    ..setUint16(34, 32, Endian.little)
    ..setUint32(40, samples.length * 4, Endian.little);
  for (final (index, sample) in samples.indexed) {
    file.setFloat32(44 + index * 4, sample, Endian.little);
  }
  return Uint8List.sublistView(file);
}

const _spec = '{"channel":0,"lanes":[{"lane":0}]}';

void main() {
  group('the remake of a track', () {
    late PumpedNativeEngine engine;
    late Directory take;

    setUp(() {
      engine = PumpedNativeEngine();
      take = Directory.systemTemp.createTempSync('remake');
      // One loop of four samples that played when the recording began.
      File('${take.path}/loop.wav')
          .writeAsBytesSync(_wav([0.1, 0.2, 0.3, 0.4]));
      File('${take.path}/performance.json').writeAsStringSync(
        '{"sample_rate":48000,"capture_frames":$_frames,'
        '"armSnapshot":{"followOutput":false,"captureMask":3,"tracks":['
        '{"channel":0,"lanes":[{"lane":0,"deferred":false,'
        '"pcmRef":"loop.wav"}]}]},'
        '"disarmSnapshot":{"tracks":[]},"layers":[]}',
      );
    });

    tearDown(() {
      engine.dispose();
      take.deleteSync(recursive: true);
    });

    Future<EngineResult> end() async {
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while (DateTime.now().isBefore(deadline)) {
        final result = engine.remakeResult();
        if (result != null) return result;
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      return fail('the remake never ended');
    }

    test('is a stereo file as long as the take', () async {
      final out = '${take.path}/remade.wav';
      expect(engine.remakeResult(), EngineResult.ok);

      expect(
        engine.remakeBegin(take.path, spec: _spec, out: out),
        EngineResult.ok,
      );
      expect(await end(), EngineResult.ok);

      expect(engine.remakeFrames(), _frames);
      final file = File(out);
      expect(file.lengthSync(), 44 + _frames * 8);
      final samples = file.readAsBytesSync().sublist(44).buffer.asFloat32List();
      expect(samples.sublist(0, 8), [
        for (final sample in Float32List.fromList([0.1, 0.2, 0.3, 0.4])) ...[
          sample,
          sample,
        ],
      ]);
    });

    test('leaves nothing when it is stopped or cannot be made', () async {
      final out = '${take.path}/remade.wav';
      engine
        ..remakeBegin(take.path, spec: _spec, out: out)
        ..remakeCancel();
      // It may have been whole already.
      final result = await end();
      expect(result, anyOf(EngineResult.notReady, EngineResult.ok));
      expect(File(out).existsSync(), result == EngineResult.ok);
      expect(File('$out.part').existsSync(), isFalse);

      final other = '${take.path}/other.wav';
      engine.remakeBegin(take.path, spec: '{"channel":3}', out: other);
      expect(await end(), EngineResult.invalid);
      expect(File(other).existsSync(), isFalse);
    });
  });
}
