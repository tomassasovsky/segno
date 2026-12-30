@Tags(['fuzz'])
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart';

/// A second of a quiet tone, in the float WAV a take is recorded in.
Uint8List _recording() {
  const frames = 48000;
  final file = ByteData(44 + frames * 8);
  void text(int at, String value) {
    for (var i = 0; i < value.length; i++) {
      file.setUint8(at + i, value.codeUnitAt(i));
    }
  }

  text(0, 'RIFF');
  text(8, 'WAVEfmt ');
  text(36, 'data');
  file
    ..setUint32(4, 36 + frames * 8, Endian.little)
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 3, Endian.little)
    ..setUint16(22, 2, Endian.little)
    ..setUint32(24, 48000, Endian.little)
    ..setUint32(28, 48000 * 8, Endian.little)
    ..setUint16(32, 8, Endian.little)
    ..setUint16(34, 32, Endian.little)
    ..setUint32(40, frames * 8, Endian.little);
  for (var i = 0; i < frames * 2; i++) {
    final x = 0.05 * math.sin(2 * math.pi * 1000 * (i ~/ 2) / 48000);
    file.setFloat32(44 + i * 4, x, Endian.little);
  }
  return file.buffer.asUint8List();
}

void main() {
  group('the listening copy of a take', () {
    late PumpedNativeEngine engine;
    late Directory take;

    setUp(() {
      engine = PumpedNativeEngine();
      take = Directory.systemTemp.createTempSync('listening_copy');
    });

    tearDown(() {
      engine.dispose();
      take.deleteSync(recursive: true);
    });

    Future<EngineResult> end() async {
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while (DateTime.now().isBefore(deadline)) {
        final result = engine.listeningCopyResult();
        if (result != null) return result;
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      return fail('the copy never ended');
    }

    test('has a file for each part, as long as the part', () async {
      const parts = ['master-001.wav', 'master-002.wav'];
      for (final part in parts) {
        File('${take.path}/$part').writeAsBytesSync(_recording());
      }

      expect(engine.listeningCopyBegin(take.path, parts), EngineResult.ok);
      expect(await end(), EngineResult.ok);

      for (final part in parts) {
        final copy = File('${take.path}/listening/$part');
        expect(copy.lengthSync(), 44 + 48000 * 2 * 3);
      }
    });

    test('does not appear when a part is missing', () async {
      expect(
        engine.listeningCopyBegin(take.path, const ['master-001.wav']),
        EngineResult.ok,
      );
      expect(await end(), EngineResult.invalid);
      expect(take.listSync(), isEmpty);
    });

    test('is refused without a part, and ok when none was begun', () {
      expect(
        engine.listeningCopyBegin(take.path, const []),
        EngineResult.invalid,
      );
      expect(engine.listeningCopyResult(), EngineResult.ok);
      engine.listeningCopyCancel();
      expect(engine.listeningCopyResult(), EngineResult.ok);
    });
  });
}
