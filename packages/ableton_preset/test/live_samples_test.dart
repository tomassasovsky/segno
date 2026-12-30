import 'dart:io';
import 'dart:typed_data';

import 'package:ableton_preset/ableton_preset.dart';
import 'package:test/test.dart';

import 'helpers/analysis_file.dart';

/// One chunk: its id, its size and its body, padded to an even length.
List<int> _chunk(String id, List<int> body, {int? size}) {
  final head = ByteData(8)..setUint32(4, size ?? body.length);
  final bytes = [...id.codeUnits, ...head.buffer.asUint8List(4, 4), ...body];
  return [...bytes, if (body.length.isOdd) 0];
}

/// A chunk with its size little-endian, as RIFF keeps it.
List<int> _riffChunk(String id, List<int> body, {int? size}) {
  final out = _chunk(id, body, size: size);
  final n = size ?? body.length;
  out.setRange(
    4,
    8,
    (ByteData(4)..setUint32(0, n, Endian.little)).buffer.asUint8List(),
  );
  return out;
}

List<int> _fmt(int format, int channels, int bits, {int rate = 44100}) =>
    (ByteData(16)
          ..setUint16(0, format, Endian.little)
          ..setUint16(2, channels, Endian.little)
          ..setUint32(4, rate, Endian.little)
          ..setUint16(14, bits, Endian.little))
        .buffer
        .asUint8List();

Uint8List _wav(List<List<int>> chunks) => Uint8List.fromList([
  ...'RIFF'.codeUnits,
  0, 0, 0, 0, // size, not read
  ...'WAVE'.codeUnits,
  for (final chunk in chunks) ...chunk,
]);

Uint8List _le16(List<int> samples) {
  final data = ByteData(samples.length * 2);
  for (final (i, v) in samples.indexed) {
    data.setInt16(i * 2, v, Endian.little);
  }
  return data.buffer.asUint8List();
}

/// 44100 as an 80-bit extended number.
const _rate44100 = [0x40, 0x0E, 0xAC, 0x44, 0, 0, 0, 0, 0, 0];

List<int> _comm(
  int channels,
  int frames,
  int bits, {
  List<int> rate = _rate44100,
  String? compression,
}) => [
  ...(ByteData(8)
        ..setUint16(0, channels)
        ..setUint32(2, frames)
        ..setUint16(6, bits))
      .buffer
      .asUint8List(),
  ...rate,
  if (compression != null) ...[...compression.codeUnits, 0, 0],
];

List<int> _ssnd(List<int> samples, {int offset = 0}) => [
  ...(ByteData(8)..setUint32(0, offset)).buffer.asUint8List(),
  ...List.filled(offset, 0),
  ...samples,
];

Uint8List _aiff(List<List<int>> chunks, {String form = 'AIFF'}) =>
    Uint8List.fromList([
      ...'FORM'.codeUnits,
      0,
      0,
      0,
      0,
      ...form.codeUnits,
      for (final chunk in chunks) ...chunk,
    ]);

/// An analysis file: a version byte, the byte order, a count and the
/// markers.
Uint8List _analysis(List<int> markers, {Endian endian = Endian.little}) {
  final data = ByteData(6 + 4 * markers.length)
    ..setUint8(0, 6)
    ..setUint8(1, endian == Endian.little ? 0x49 : 0x4d)
    ..setUint32(2, markers.length, endian);
  for (final (i, m) in markers.indexed) {
    data.setInt32(6 + 4 * i, m, endian);
  }
  return data.buffer.asUint8List();
}

void main() {
  group('markersOf', () {
    test('reads the markers in either byte order', () {
      expect(LiveSamples.markersOf(_analysis([0, 5, 9, 12]), 12), [
        0,
        5,
        9,
        12,
      ]);
      expect(
        LiveSamples.markersOf(_analysis([0, 3, 3, 8], endian: Endian.big), 8),
        [0, 3, 3, 8],
      );
    });

    test('reads none from a file it does not take', () {
      expect(LiveSamples.markersOf(Uint8List(5), 12), isEmpty);
      expect(
        LiveSamples.markersOf(_analysis([0, 12])..[1] = 0x58, 12),
        isEmpty,
      );
      expect(LiveSamples.markersOf(_analysis([12]), 12), isEmpty);
      final cut = _analysis([0, 6, 12]);
      expect(
        LiveSamples.markersOf(cut.sublist(0, cut.length - 1), 12),
        isEmpty,
      );
      expect(LiveSamples.markersOf(_analysis([0, 7, 6, 12]), 12), isEmpty);
      expect(LiveSamples.markersOf(_analysis([0, 13]), 12), isEmpty);
      expect(LiveSamples.markersOf(_analysis([0, 6, 11]), 12), isEmpty);
    });
  });

  group('partsOf', () {
    test('takes a place under Samples/ naming a sample file', () {
      expect(LiveSamples.partsOf('Samples/Drums/Kick.aif'), [
        'Samples',
        'Drums',
        'Kick.aif',
      ]);
      expect(LiveSamples.partsOf('Samples/a.WAV'), isNotNull);
      expect(LiveSamples.partsOf('Samples/a.aiff'), isNotNull);
    });

    test('refuses any other place', () {
      for (final place in [
        'Samples',
        'Other/a.wav',
        'Samples//a.wav',
        'Samples/./a.wav',
        'Samples/../a.wav',
        r'Samples/a\b.wav',
        'Samples/a\x00.wav',
        'Samples/a.mp3',
      ]) {
        expect(LiveSamples.partsOf(place), isNull, reason: place);
      }
    });
  });

  group('decode', () {
    test('16-bit WAV keeps its integers', () {
      final sample = LiveSamples.decode(
        _wav([
          _riffChunk('fmt ', _fmt(1, 2, 16, rate: 48000)),
          _riffChunk('LIST', [1, 2, 3]),
          _riffChunk('data', _le16([1, -2, 3, -4])),
        ]),
      )!;
      expect(sample.channels, 2);
      expect(sample.sampleRate, 48000);
      expect(sample.int16, [1, -2, 3, -4]);
      expect(sample.float32, isNull);
      expect(sample.frames, 2);
    });

    test('24-bit WAV reads as -1..1', () {
      final sample = LiveSamples.decode(
        _wav([
          _riffChunk('fmt ', _fmt(1, 1, 24)),
          _riffChunk('data', [0, 0, 0x40, 0, 0, 0xC0]),
        ]),
      )!;
      expect(sample.float32, [0.5, -0.5]);
      expect(sample.frames, 2);
    });

    test('32-bit float WAV, extensible, reads as it is', () {
      final fmt = [
        ..._fmt(0xFFFE, 1, 32),
        22, 0, 32, 0, 0, 0, 0, 0, // cbSize, bits, channel mask
        3, 0, // the sub-format: float
        ...List.filled(14, 0),
      ];
      final data = Float32List.fromList([0.25, -1]).buffer.asUint8List();
      final sample = LiveSamples.decode(
        _wav([_riffChunk('fmt ', fmt), _riffChunk('data', data)]),
      )!;
      expect(sample.float32, [0.25, -1]);
    });

    test('a WAV it does not read is null', () {
      final data = _riffChunk('data', _le16([1]));
      // No format; 8-bit; three channels; no rate; no frames.
      expect(LiveSamples.decode(_wav([data])), isNull);
      expect(
        LiveSamples.decode(_wav([_riffChunk('fmt ', _fmt(1, 1, 8)), data])),
        isNull,
      );
      expect(
        LiveSamples.decode(_wav([_riffChunk('fmt ', _fmt(1, 3, 16)), data])),
        isNull,
      );
      expect(
        LiveSamples.decode(
          _wav([_riffChunk('fmt ', _fmt(1, 1, 16, rate: 0)), data]),
        ),
        isNull,
      );
      expect(
        LiveSamples.decode(
          _wav([_riffChunk('fmt ', _fmt(1, 1, 16)), _riffChunk('data', [])]),
        ),
        isNull,
      );
      // A chunk that runs past the end hides what follows.
      expect(
        LiveSamples.decode(
          _wav([
            _riffChunk('fmt ', _fmt(1, 1, 16)),
            _riffChunk('junk', [0, 0], size: 100),
            data,
          ]),
        ),
        isNull,
      );
    });

    test('AIFF reads big-endian 16 and 24 bits', () {
      final s16 = LiveSamples.decode(
        _aiff([
          _chunk('COMM', _comm(1, 2, 16)),
          _chunk('SSND', _ssnd([0x01, 0x00, 0xFF, 0xFE], offset: 2)),
        ]),
      )!;
      expect(s16.sampleRate, 44100);
      expect(s16.int16, [256, -2]);
      final s24 = LiveSamples.decode(
        _aiff([
          _chunk('COMM', _comm(1, 1, 24)),
          _chunk('SSND', _ssnd([0xC0, 0, 0, 0x77])),
        ]),
      )!;
      // The frame count stops the read before the stray byte.
      expect(s24.float32, [-0.5]);
    });

    test('AIFF-C reads little-endian and float', () {
      final sowt16 = LiveSamples.decode(
        _aiff(form: 'AIFC', [
          _chunk('COMM', _comm(1, 1, 16, compression: 'sowt')),
          _chunk('SSND', _ssnd([0x01, 0x00])),
        ]),
      )!;
      expect(sowt16.int16, [1]);
      final sowt24 = LiveSamples.decode(
        _aiff(form: 'AIFC', [
          _chunk('COMM', _comm(1, 1, 24, compression: 'sowt')),
          _chunk('SSND', _ssnd([0, 0, 0x40])),
        ]),
      )!;
      expect(sowt24.float32, [0.5]);
      for (final name in ['fl32', 'FL32']) {
        final float = LiveSamples.decode(
          _aiff(form: 'AIFC', [
            _chunk('COMM', _comm(1, 1, 32, compression: name)),
            _chunk('SSND', _ssnd([0x3E, 0x80, 0, 0])),
          ]),
        )!;
        expect(float.float32, [0.25]);
      }
      // AIFF ignores a compression name it has no room for.
      final plain = LiveSamples.decode(
        _aiff([
          _chunk('COMM', _comm(1, 1, 16, compression: 'sowt')),
          _chunk('SSND', _ssnd([0x01, 0x00])),
        ]),
      )!;
      expect(plain.int16, [256]);
    });

    test('an AIFF it does not read is null', () {
      final ssnd = _chunk('SSND', _ssnd([0, 1]));
      expect(LiveSamples.decode(_aiff([ssnd])), isNull);
      expect(
        LiveSamples.decode(_aiff([_chunk('COMM', _comm(1, 1, 16))])),
        isNull,
      );
      expect(
        LiveSamples.decode(_aiff([_chunk('COMM', _comm(1, 1, 12)), ssnd])),
        isNull,
      );
      expect(
        LiveSamples.decode(
          _aiff(form: 'AIFC', [
            _chunk('COMM', _comm(1, 1, 16, compression: 'ulaw')),
            ssnd,
          ]),
        ),
        isNull,
      );
      // A zero rate; a negative one.
      expect(
        LiveSamples.decode(
          _aiff([
            _chunk('COMM', _comm(1, 1, 16, rate: List.filled(10, 0))),
            ssnd,
          ]),
        ),
        isNull,
      );
      expect(
        LiveSamples.decode(
          _aiff([
            _chunk(
              'COMM',
              _comm(1, 1, 16, rate: [0xC0, 0x0E, 0xAC, 0x44, 0, 0, 0, 0, 0, 0]),
            ),
            ssnd,
          ]),
        ),
        isNull,
      );
      // An offset past the chunk.
      expect(
        LiveSamples.decode(
          _aiff([
            _chunk('COMM', _comm(1, 1, 16)),
            _chunk('SSND', [0, 0, 0, 9, 0, 0, 0, 0]),
          ]),
        ),
        isNull,
      );
    });

    test('anything else is null', () {
      expect(LiveSamples.decode(Uint8List(4)), isNull);
      expect(
        LiveSamples.decode(Uint8List.fromList('RIFF0000AVI '.codeUnits)),
        isNull,
      );
      expect(
        LiveSamples.decode(Uint8List.fromList('FORM0000ILBM'.codeUnits)),
        isNull,
      );
    });
  });

  group('keep and read', () {
    late Directory dir;
    late LiveSamples kept;
    late File source;
    const place = 'Samples/One Shots/Kick.wav';

    setUp(() {
      dir = Directory.systemTemp.createTempSync('live_samples');
      kept = LiveSamples(Directory('${dir.path}/kept'));
      source = File('${dir.path}/Kick.wav')
        ..writeAsBytesSync(
          _wav([
            _riffChunk('fmt ', _fmt(1, 1, 16)),
            _riffChunk('data', _le16([7, 8])),
          ]),
        );
    });

    tearDown(() => dir.deleteSync(recursive: true));

    test('copies a sample to its place, once, and reads it back', () async {
      expect(await kept.keep(source, place), isTrue);
      final copy = File('${kept.folder.path}/$place');
      expect(copy.existsSync(), isTrue);
      final stamp = copy.lastModifiedSync();
      expect(await kept.keep(source, place), isTrue);
      expect(copy.lastModifiedSync(), stamp);
      expect((await kept.read(place))!.int16, [7, 8]);
    });

    test("keeps a sample's analysis file and reads its markers", () async {
      final analysis = LiveSamples.analysisOf(source)
        ..writeAsBytesSync(_analysis([0, 1, 2]));
      expect(await kept.keep(source, place), isTrue);
      final copy = File('${kept.folder.path}/$place.asd');
      expect(copy.readAsBytesSync(), analysis.readAsBytesSync());
      expect((await kept.read(place))!.markers, [0, 1, 2]);
      // a copy already kept is not written again
      final stamp = copy.lastModifiedSync();
      expect(await kept.keep(source, place), isTrue);
      expect(copy.lastModifiedSync(), stamp);
      // markers that do not fit the sample are left out
      copy.writeAsBytesSync(_analysis([0, 1, 3]));
      final sample = (await kept.read(place))!;
      expect(sample.markers, isEmpty);
      expect(sample.int16, [7, 8]);
    });

    test("reads a sample's onsets beside its markers", () async {
      LiveSamples.analysisOf(source)
          .writeAsBytesSync(analysisWithOnsets([0, 1, 2], [0, 1]));
      expect(await kept.keep(source, place), isTrue);
      final sample = (await kept.read(place))!;
      expect(sample.markers, [0, 1, 2]);
      expect(sample.onsets, [0, 1]);
    });

    test('reads no markers from an analysis file over the limit', () async {
      expect(await kept.keep(source, place), isTrue);
      File('${kept.folder.path}/$place.asd').openSync(mode: FileMode.write)
        ..setPositionSync(LiveSamples.maxFileBytes)
        ..writeByteSync(0)
        ..closeSync();
      expect((await kept.read(place))!.markers, isEmpty);
    });

    test('reads nothing from a kept file it cannot decode', () async {
      final junk = File('${dir.path}/Junk.wav')..writeAsBytesSync([1, 2, 3]);
      expect(await kept.keep(junk, place), isTrue);
      expect(await kept.read(place), isNull);
    });

    test('keeps and reads nothing at a place a preset may not name', () async {
      expect(await kept.keep(source, '../Kick.wav'), isFalse);
      expect(await kept.read('../Kick.wav'), isNull);
    });

    test('keeps nothing it cannot reach, reads nothing missing', () async {
      expect(await kept.keep(File('${dir.path}/none.wav'), place), isFalse);
      expect(await kept.read(place), isNull);
    });

    test('a copy that cannot be put in place leaves no partial file', () async {
      // A folder stands where the sample goes, so the copy cannot replace it.
      Directory('${kept.folder.path}/$place/inside')
          .createSync(recursive: true);
      expect(await kept.keep(source, place), isFalse);
      expect(File('${kept.folder.path}/$place.part').existsSync(), isFalse);
    });

    test('keeps and reads no file larger than the limit', () async {
      final big = File('${dir.path}/Big.wav');
      big.openSync(mode: FileMode.write)
        ..setPositionSync(LiveSamples.maxFileBytes)
        ..writeByteSync(0)
        ..closeSync();
      expect(await kept.keep(big, place), isFalse);
      final at = File('${kept.folder.path}/$place')
        ..parent.createSync(recursive: true);
      big.copySync(at.path);
      expect(await kept.read(place), isNull);
    });
  });
}
