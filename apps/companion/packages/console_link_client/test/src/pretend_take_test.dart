import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:console_link_client/console_link_client.dart';
import 'package:daw_export/daw_export.dart';
import 'package:test/test.dart';
import 'package:wav_codec/wav_codec.dart';

/// [PretendTake.sample] with fewer samples.
const _take = PretendTake(
  id: '5e60a7e0000000000000000000000001',
  name: 'Paper Lanterns',
  at: '2026-12-20T21:14:00.000Z',
  bpm: 96,
  loops: 7,
  sampleRate: 8000,
  tracks: [
    PretendTrack('Drums', loops: {0, 1, 2, 3, 5, 6}),
    PretendTrack(
      'Bass',
      loops: {1, 2, 3, 4, 5, 6},
      pan: -0.25,
      hasPedals: true,
    ),
    PretendTrack('Keys', loops: {2, 3, 4, 5, 6}, muted: {5}, pan: 0.5),
  ],
);

Map<String, Uint8List> _filesIn(Directory folder) => {
  for (final file in folder.listSync(recursive: true).whereType<File>())
    file.path.substring(folder.path.length + 1): file.readAsBytesSync(),
};

Map<String, Object?> _json(Uint8List bytes) =>
    jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;

Float32List _samples(Uint8List wav, {required int header}) =>
    Uint8List.fromList(Uint8List.sublistView(wav, header)).buffer
        .asFloat32List();

void main() {
  group(writePretendTake, () {
    late Directory folder;

    setUp(() async {
      folder = await Directory.systemTemp.createTemp('pretend_take');
      await writePretendTake(folder, _take);
    });

    tearDown(() => folder.delete(recursive: true));

    test('writes a take whose columns $TakeTimelineReader finds', () {
      final timeline = TakeTimelineReader.read(folder.path)!;

      expect(timeline.frames, _take.frames);
      expect(timeline.noLoops, isNull);
      expect(
        [for (final loop in timeline.loops) (loop.start, loop.length)],
        [
          for (var i = 0; i < 7; i++)
            (_take.firstLoop + i * _take.loopFrames, _take.loopFrames),
        ],
      );
      for (final loop in timeline.loops) {
        expect(loop.bpm, closeTo(96, 0.001));
        expect((loop.num, loop.den, loop.bars), (4, 4, 1));
      }
      expect(timeline.inputs.single.name, 'Guitar');
    });

    test('writes a take whose tracks play in the loops they were given', () {
      final timeline = TakeTimelineReader.read(folder.path)!;

      expect(
        [for (final track in timeline.tracks) track.name],
        ['Drums', 'Bass', 'Keys'],
      );
      for (final (channel, track) in timeline.tracks.indexed) {
        Set<int> loopsIn(List<FrameRange> ranges) => {
          for (final (index, loop) in timeline.loops.indexed)
            if (ranges.any(
              (range) =>
                  range.from <= loop.start &&
                  range.to >= loop.start + loop.length,
            ))
              index,
        };
        final given = _take.tracks[channel];
        expect(track.lanes.single.pan, given.pan);
        expect(loopsIn(track.playing), given.loops);
        expect(loopsIn(track.sounding), given.loops.difference(given.muted));
      }
    });

    test('leaves a muted loop only in the dry stem', () {
      final files = _filesIn(folder);
      final at = _take.firstLoop + 5 * _take.loopFrames;
      double loudest(String kind) => _samples(
        files['stems/$kind/track2-lane0.wav']!,
        header: 44,
      ).sublist(at, at + _take.loopFrames).reduce(math.max);

      expect(loudest('wet'), 0);
      expect(loudest('dry'), greaterThan(0.1));
    });

    test('plays its pedals in the wet stem, and switches them on the '
        'loop', () async {
      const take = PretendTake(
        id: '5e60a7e0000000000000000000000003',
        name: 'Pedals',
        at: '2026-12-20T21:14:00.000Z',
        bpm: 96,
        loops: 4,
        sampleRate: 8000,
        tracks: [
          PretendTrack(
            'Keys',
            loops: {0, 1, 2, 3},
            muted: {3},
            pedals: 'overdrive tremolo',
            presses: [
              (loop: 1, pedal: 0, on: false),
              (loop: 1, pedal: 1, on: false),
              (loop: 2, pedal: 1, on: true),
            ],
          ),
        ],
      );
      final other = await Directory('${folder.path}/pedals').create();
      await writePretendTake(other, take);
      final files = _filesIn(other);
      List<double> loop(String kind, int pass) {
        final at = take.firstLoop + pass * take.loopFrames;
        return _samples(
          files['stems/$kind/track0-lane0.wav']!,
          header: 44,
        ).sublist(at, at + take.loopFrames);
      }

      expect(loop('wet', 0), isNot(loop('dry', 0)));
      expect(loop('wet', 1), loop('dry', 1));
      expect(loop('wet', 2), isNot(loop('dry', 2)));
      expect(loop('wet', 2), isNot(loop('wet', 0)));
      expect(loop('wet', 3), everyElement(0));
    });

    test('writes what was heard of a track with pedals, half as loud', () {
      final files = _filesIn(folder);
      final heard = _samples(files['stems/heard/track1.wav']!, header: 44);
      final wet = _samples(files['stems/wet/track1-lane0.wav']!, header: 44);
      double loudest(Iterable<double> samples) => samples.reduce(math.max);

      expect(heard, hasLength(wet.length * 2));
      final [left, right] = [
        for (final side in [0, 1])
          loudest([for (var i = side; i < heard.length; i += 2) heard[i]]),
      ];
      expect(left, greaterThan(right));
      expect(left, inInclusiveRange(loudest(wet) / 4, loudest(wet) * 0.75));
    });

    test('writes a take without columns when no loop goes round', () async {
      final empty = await Directory('${folder.path}/empty').create();
      await writePretendTake(
        empty,
        const PretendTake(
          id: '5e60a7e0000000000000000000000002',
          name: 'Voice memo',
          at: '2026-12-20T21:14:00.000Z',
          bpm: 96,
          loops: 0,
          sampleRate: 8000,
          tracks: [],
        ),
      );

      final timeline = TakeTimelineReader.read(empty.path)!;
      expect(timeline.loops, isEmpty);
      expect(timeline.noLoops, NoLoopsReason.noLoop);
      expect(timeline.inputs, hasLength(1));
    });

    test('writes each file that the manifest and the stems list', () {
      final files = _filesIn(folder);
      final manifest = _json(files['performance.json']!);
      final parts = (manifest['parts']! as List).cast<Map<String, Object?>>();
      final stems = (_json(files['stems/stems.json']!)['lanes']! as List)
          .cast<Map<String, Object?>>();

      expect(
        files.keys,
        unorderedEquals([
          'performance.json',
          'events.log',
          'stems/stems.json',
          for (final part in parts) part['file'],
          for (final lane in stems) ...[lane['wet'], lane['dry']],
          'stems/heard/track1.wav',
        ]),
      );
      expect(parts, hasLength(3));
      expect(stems, hasLength(3));
      for (final part in parts) {
        final bytes = files[part['file']]!;
        final header = RecordedPartHeader.decode(bytes);
        expect(header.stream, part['stream']);
        expect(header.partIndex, part['index']);
        expect(header.dataBytes, bytes.length - 84);
        expect(part['bytes'], bytes.length);
        expect(part['frames'], header.dataBytes ~/ 8);
      }
    });

    test('mixes the master from the stems and the input, across its seam', () {
      final files = _filesIn(folder);
      final master = [
        ..._samples(files['master-001.wav']!, header: 84),
        ..._samples(files['master-002.wav']!, header: 84),
      ];
      final input = _samples(files['input-0-001.wav']!, header: 84);
      final stems = [
        for (var channel = 0; channel < 3; channel++)
          _samples(files['stems/wet/track$channel-lane0.wav']!, header: 44),
      ];

      expect(master, hasLength(_take.frames * 2));
      expect(stems.first, hasLength(_take.frames));
      // The second has pedals, which make it half as loud.
      final far = [1.0, math.cos(math.pi / 8) / 2, 1.0];
      for (var frame = 0; frame < _take.frames; frame += 97) {
        final right =
            input[frame * 2 + 1] +
            [
              for (final (channel, stem) in stems.indexed)
                stem[frame] * far[channel],
            ].reduce((a, b) => a + b);
        expect(master[frame * 2 + 1], closeTo(right, 1e-6));
      }
      expect(
        master.map((sample) => sample.abs()).reduce(math.max),
        lessThan(1),
      );
      expect(input.any((sample) => sample != 0), isTrue);
    });

    test('writes the same bytes each time', () async {
      final again = await Directory.systemTemp.createTemp('pretend_take');
      addTearDown(() => again.delete(recursive: true));
      await writePretendTake(again, _take);

      expect(_filesIn(again), _filesIn(folder));
    });

    test('writes 21 seconds of 48 kHz for ${PretendTake.sample.name}', () {
      const sample = PretendTake.sample;

      expect(sample.sampleRate, 48000);
      expect(sample.frames / sample.sampleRate, closeTo(21, 1));
    });
  });
}
