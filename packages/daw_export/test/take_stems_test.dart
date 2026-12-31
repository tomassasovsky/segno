import 'dart:io';

import 'package:daw_export/daw_export.dart';
import 'package:test/test.dart';

void main() {
  group(TakeStemsReader, () {
    late Directory take;

    setUp(() => take = Directory.systemTemp.createTempSync('stems'));

    tearDown(() => take.deleteSync(recursive: true));

    List<Object?> read(String index) {
      File('${take.path}/stems/stems.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(index);
      return [
        for (final TakeStems(:channel, :heard, :lanes) in TakeStemsReader.read(
          take.path,
        ))
          (
            channel,
            heard,
            [for (final LaneStems(:lane, :wet, :dry) in lanes) (lane, wet, dry)]
                .toString(),
          ),
      ];
    }

    test('gives the lanes of each track, and what was heard of one with '
        'effects of its own', () {
      expect(
        read('''
{"version": 1, "lanes": [
  {"channel": 0, "lane": 0, "dry": "stems/dry/track0-lane0.wav",
    "wet": "stems/wet/track0-lane0.wav"},
  {"channel": 0, "lane": 1, "wet": "stems/wet/track0-lane1.wav"},
  {"channel": 2, "lane": 0, "wet": "stems/wet/track2-lane0.wav"}
], "tracks": [{"channel": 2, "heard": "stems/heard/track2.wav"}]}'''),
        [
          (
            0,
            null,
            '[(0, stems/wet/track0-lane0.wav, stems/dry/track0-lane0.wav), '
                '(1, stems/wet/track0-lane1.wav, null)]',
          ),
          (
            2,
            'stems/heard/track2.wav',
            '[(0, stems/wet/track2-lane0.wav, null)]',
          ),
        ],
      );
    });

    test('takes no name but that of a stem', () {
      expect(
        read('''
{"lanes": [
  {"channel": 0, "lane": 0, "wet": "../secret.wav"},
  {"channel": 1, "lane": 0, "wet": "stems/wet/track1-lane0.wav",
    "dry": "/etc/passwd"},
  "no lane"
], "tracks": [{"channel": 1, "heard": "stems/heard/../../secret.wav"}, 3]}'''),
        [(1, null, '[(0, stems/wet/track1-lane0.wav, null)]')],
      );
    });

    test('gives none when the index is not there or does not read', () {
      expect(TakeStemsReader.read(take.path), isEmpty);
      expect(read('{'), isEmpty);
      expect(read('[]'), isEmpty);
      expect(read('{"lanes": 3}'), isEmpty);
    });
  });
}
