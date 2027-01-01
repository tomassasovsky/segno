import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:wav_codec/wav_codec.dart';

void main() {
  group('WavCodec', () {
    test('writes a valid 32-bit float WAV header', () {
      final samples = Float32List.fromList([0, 0.5, -0.5, 1]);
      final bytes = WavCodec.encodeFloat32(
        samples: samples,
        sampleRate: 48000,
        channels: 2,
      );
      final bd = ByteData.view(bytes.buffer);

      expect(String.fromCharCodes(bytes, 0, 4), 'RIFF');
      expect(String.fromCharCodes(bytes, 8, 12), 'WAVE');
      expect(String.fromCharCodes(bytes, 12, 16), 'fmt ');
      expect(String.fromCharCodes(bytes, 36, 40), 'data');
      expect(bd.getUint16(20, Endian.little), 3); // IEEE float
      expect(bd.getUint16(22, Endian.little), 2); // channels
      expect(bd.getUint32(24, Endian.little), 48000);
      expect(bd.getUint16(34, Endian.little), 32); // bits per sample
      expect(bytes.length, 44 + samples.length * 4);
    });

    test('round-trips samples losslessly', () {
      final samples = Float32List.fromList([0, 0.25, -0.75, 1, -1, 0.123456]);
      final decoded = WavCodec.decodeFloat32(
        WavCodec.encodeFloat32(
          samples: samples,
          sampleRate: 44100,
          channels: 1,
        ),
      );
      expect(decoded.sampleRate, 44100);
      expect(decoded.channels, 1);
      expect(decoded.frames, 6);
      expect(decoded.samples, samples);
    });

    test('rejects non-WAVE bytes', () {
      expect(() => WavCodec.decodeFloat32(Uint8List(8)), throwsFormatException);
    });

    test('rejects a non-float (PCM16) format', () {
      final bytes = WavCodec.encodeFloat32(
        samples: Float32List.fromList([0, 0]),
        sampleRate: 48000,
        channels: 1,
      );
      ByteData.view(bytes.buffer).setUint16(20, 1, Endian.little); // PCM int
      expect(() => WavCodec.decodeFloat32(bytes), throwsFormatException);
    });

    test('rejects a file cut short', () {
      final bytes = WavCodec.encodeFloat32(
        samples: Float32List.fromList([0, 0]),
        sampleRate: 48000,
        channels: 1,
      );
      expect(
        () => WavCodec.decodeFloat32(bytes.sublist(0, bytes.length - 1)),
        throwsFormatException,
      );
    });

    test('rejects a WAVE with no data chunk', () {
      final header = Uint8List(12)
        ..setRange(0, 4, 'RIFF'.codeUnits)
        ..setRange(8, 12, 'WAVE'.codeUnits);
      expect(() => WavCodec.decodeFloat32(header), throwsFormatException);
    });

    group('readFloat32Format', () {
      late Directory dir;
      setUp(() => dir = Directory.systemTemp.createTempSync('wav_codec'));
      tearDown(() => dir.deleteSync(recursive: true));

      Future<WavFormat> formatOf(List<int> bytes) => WavCodec.readFloat32Format(
        File('${dir.path}/loop.wav')..writeAsBytesSync(bytes),
      );
      final wav = WavCodec.encodeFloat32(
        samples: Float32List.fromList([0, 0.5, -0.5, 1, 0, 0.25]),
        sampleRate: 44100,
        channels: 2,
      );

      test('says what the file holds and where', () async {
        expect(await formatOf(wav), (
          sampleRate: 44100,
          channels: 2,
          frames: 3,
          offset: 44,
        ));
      });

      test('leaves no file open', () async {
        int open() => Directory('/dev/fd').listSync().length;
        final before = open();
        for (var i = 0; i < 20; i++) {
          await formatOf(wav);
          await expectLater(
            formatOf(wav.sublist(0, 50)),
            throwsFormatException,
          );
        }
        expect(open(), lessThan(before + 10));
      }, testOn: '!windows');

      test('passes over chunks it does not know', () async {
        final extra = [...'note'.codeUnits, 3, 0, 0, 0, 1, 2, 3, 0];
        final bytes = [...wav.take(36), ...extra, ...wav.skip(36)];
        expect((await formatOf(bytes)).offset, 44 + extra.length);
        expect(
          WavCodec.decodeFloat32(Uint8List.fromList(bytes)).samples,
          WavCodec.decodeFloat32(wav).samples,
        );
      });

      test('refuses what decodeFloat32 refuses', () {
        expect(formatOf(const []), throwsFormatException);
        expect(formatOf(Uint8List(40)), throwsFormatException);
        expect(formatOf(wav.take(36).toList()), throwsFormatException);
        expect(formatOf(wav.take(60).toList()), throwsFormatException);
      });
    });

    test('writeFloat32 writes in parts what encodeFloat32 does', () async {
      final dir = Directory.systemTemp.createTempSync('wav_codec');
      addTearDown(() => dir.deleteSync(recursive: true));
      final samples = Float32List.fromList([0, 0.5, -0.5, 1, -1, 0.25]);
      final file = File('${dir.path}/loop.wav');

      final result = await WavCodec.writeFloat32(
        file,
        (to) async {
          await to.writeFrom(Uint8List.sublistView(samples, 0, 4));
          await to.writeFrom(Uint8List.sublistView(samples, 4));
          return 'done';
        },
        frames: 3,
        sampleRate: 48000,
        channels: 2,
      );

      expect(result, 'done');
      expect(
        file.readAsBytesSync(),
        WavCodec.encodeFloat32(
          samples: samples,
          sampleRate: 48000,
          channels: 2,
        ),
      );
    });

    group('encodeFloat32 chunk size guard', () {
      test('accepts dataBytes exactly at the 32-bit chunk size boundary', () {
        expect(() => WavCodec.checkDataSize(0xFFFFFFFF - 36), returnsNormally);
      });

      test(
        'rejects dataBytes one byte past the 32-bit chunk size boundary',
        () {
          expect(
            () => WavCodec.checkDataSize(0xFFFFFFFF - 35),
            throwsA(
              isA<ArgumentError>().having(
                (e) => e.message,
                'message',
                contains('32-bit'),
              ),
            ),
          );
        },
      );
    });
  });
}
