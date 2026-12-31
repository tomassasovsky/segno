import 'dart:io';
import 'dart:math' as math;

import 'package:console_link_client/console_link_client.dart';
import 'package:document_store_client/testing.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:take_player_client/testing.dart';

import '../helpers/grid.dart';
import '../helpers/takes.dart';

void main() {
  group(EditRepository, () {
    late EditRepository edits;
    late Directory out;

    setUp(() async {
      edits = EditRepository(
        documents: FakeDocumentStore(),
        player: FakeTakePlayer(),
      );
      out = await temporaryFolder();
    });

    Future<List<String>> render(
      TakeEdit edit, {
      MixdownKind kind = MixdownKind.song,
      String name = 'Song',
      bool replace = false,
    }) async {
      final last = await edits
          .render(edit, to: out.path, name: name, kind: kind, replace: replace)
          .last;
      expect(last.progress, 1);
      return last.files;
    }

    /// An edit of the one file [samples], with a mono track of it.
    Future<TakeEdit> editOf(List<double> samples) async {
      final folder = await temporaryFolder();
      writeWav('${folder.path}/stem.wav', samples);
      return TakeEdit(
        source: EditSource(takeId: 'take-1', folder: folder.path),
        sampleRate: 8000,
        frames: samples.length,
        tracks: const [
          EditTrack(
            name: 'Bass',
            channel: 0,
            lanes: [
              EditLane(files: ['stem.wav']),
            ],
          ),
        ],
        columns: [
          EditColumn(
            part: 0,
            name: '',
            start: 0,
            length: samples.length,
            cells: const [EditCell(on: true, from: 0)],
          ),
        ],
      );
    }

    group('render of an edit that nobody changed', () {
      test('has every stem and input, sample for sample', () async {
        final source = await writeTake();
        final edit = asPlayed(await edits.read(source));

        final files = await render(edit, kind: MixdownKind.everyTrack);

        expect(files, [
          '${out.path}/Song - Drums.wav',
          '${out.path}/Song - Keys.wav',
          '${out.path}/Song - Guitar.wav',
        ]);
        for (final (index, name) in [
          'stems/wet/track0-lane0.wav',
          'stems/wet/track1-lane0.wav',
          'input-0-001.wav',
        ].indexed) {
          final written = Wav.mixdown(files[index]);
          final recorded = Wav.recorded('${source.folder}/$name');
          expect(written.sampleRate, 8000);
          expect(written.channels, recorded.channels);
          expectSamples(written.samples, recorded.samples);
        }
        // Nothing else is left there.
        expect(out.listSync(), hasLength(3));
      });

      test('is the mix of the console, with every pan', () async {
        final source = await writeTake();
        final take = await edits.read(source);
        final recorded = [
          for (final name in take.mix)
            ...Wav.recorded('${source.folder}/$name').samples,
        ];

        final [song] = await render(asPlayed(take));
        final [mix] = await render(mixOf(take), name: 'Mix');

        expectSamples(Wav.mixdown(song).samples, recorded, slack: 1e-6);
        // Two parts, without a seam.
        expectSamples(Wav.mixdown(mix).samples, recorded);
      });
    });

    test('render has a track through the pedals it had as a whole', () async {
      final source = await writeTake(pedalsTake);
      final take = await edits.read(source);
      final edit = asPlayed(take);

      final [song] = await render(edit);
      final [bass, _] = await render(edit, kind: MixdownKind.everyTrack);

      expectSamples(Wav.mixdown(song).samples, [
        for (final name in take.mix)
          ...Wav.recorded('${source.folder}/$name').samples,
      ], slack: 1e-6);
      expectSamples(
        Wav.mixdown(bass).samples,
        Wav.recorded('${source.folder}/stems/heard/track0.wav').samples,
      );
    });

    test('render brings in what was muted at its place, beside what was '
        'heard', () async {
      final source = await writeTake(pedalsTake);
      final played = asPlayed(await edits.read(source));
      final column = played.columns.lastIndexWhere(
        (column) => column.roundLength != null,
      );
      final edit = played.bringIn((column: column, track: 0), EditScope.here);
      expect(edit.columns[column].cells.first.dry, isTrue);

      final dry = Wav.recorded('${source.folder}/stems/dry/track0-lane0.wav')
          .samples;
      final EditColumn(:start, :length) = edit.columns[column];
      final far = math.cos(math.pi / 4);
      for (final kind in MixdownKind.values) {
        final [file, ...] = await render(edit, kind: kind);

        final written = Wav.mixdown(file).samples;
        expectSamples(written.sublist((start + 40) * 2, (start + length) * 2), [
          for (final sample in dry.sublist(start + 40, start + length)) ...[
            sample,
            sample * far,
          ],
        ], slack: 1e-6);
      }
    });

    test('render has the trim and the gains of a take without loops', () async {
      final source = await writeTake(
        const PretendTake(
          id: '5e60a7e0000000000000000000000002',
          name: 'Free',
          at: '2026-12-20T21:14:00.000Z',
          bpm: 120,
          loops: 0,
          sampleRate: 8000,
          tracks: [PretendTrack('Drums', loops: {})],
        ),
      );
      final take = await edits.read(source);
      expect(take.timeline.loops, isEmpty);

      const trim = (from: 3000, to: 15000);
      final edit = asPlayed(take, trim: trim, inputGains: {0: 0.5});
      final [song] = await render(edit);

      final input = Wav.recorded('${source.folder}/input-0-001.wav').samples;
      final written = Wav.mixdown(song);
      expect(written.frames, 12000);
      // Without the 5 ms at each end.
      expectSamples(written.samples.sublist(80, 23920), [
        for (final sample in input.sublist(6080, 29920)) sample / 2,
      ]);
      expect(written.samples.first, 0);
      expect(written.samples.last.abs(), lessThan(0.01));
    });

    test('render brings in what was muted from the dry stem', () async {
      final source = await writeTake();
      final edit = asPlayed(await edits.read(source))
          .bringIn((column: 3, track: 1), EditScope.here);

      final files = await render(edit, kind: MixdownKind.everyTrack);

      final dry = Wav.recorded('${source.folder}/stems/dry/track1-lane0.wav')
          .samples;
      final EditColumn(:start, :length) = edit.columns[3];
      expectSamples(
        Wav.mixdown(files[1]).samples.sublist(start + 40, start + length),
        dry.sublist(start + 40, start + length),
      );
    });

    test('render makes all of it quieter where it is too loud', () async {
      final loud = await editOf([
        for (var frame = 0; frame < 20000; frame++)
          math.sin(frame / 10) * (frame > 10000 ? 1.6 : 0.4),
      ]);

      final [song] = await render(loud);

      final samples = Wav.mixdown(song).samples;
      final highest = samples.map((sample) => sample.abs()).reduce(math.max);
      expect(highest, closeTo(1, 1e-6));
      // The quiet half went down by as much.
      expect(samples[16 * 2], closeTo(math.sin(1.6) * 0.4 / 1.6, 1e-3));
    });

    test(
      'render gives all tracks the same level where one is too loud',
      () async {
        final folder = await temporaryFolder();
        final one = await editOf(List.filled(100, 2));
        for (final name in ['loud', 'soft']) {
          writeWav(
            '${folder.path}/$name.wav',
            List.filled(100, name == 'loud' ? 2 : 0.5),
          );
        }
        final edit = TakeEdit(
          source: EditSource(takeId: 'take-1', folder: folder.path),
          sampleRate: 8000,
          frames: 100,
          tracks: const [
            EditTrack(
              name: 'Bass',
              channel: 0,
              lanes: [
                EditLane(files: ['loud.wav']),
              ],
            ),
            EditTrack(
              name: 'bass',
              channel: 1,
              lanes: [
                EditLane(files: ['soft.wav']),
              ],
            ),
          ],
          columns: [
            one.columns.single.copyWith(
              cells: const [
                EditCell(on: true, from: 0),
                EditCell(on: true, from: 0),
              ],
            ),
          ],
        );

        final files = await render(edit, kind: MixdownKind.everyTrack);

        // Two of one name.
        expect(files.last, endsWith('Song - bass 2.wav'));
        expect(Wav.mixdown(files[0]).samples.first, closeTo(1, 1e-6));
        expect(Wav.mixdown(files[1]).samples.first, closeTo(0.25, 1e-6));
      },
    );

    test('render places a track left or right as the console does', () async {
      final edit = await editOf(List.filled(100, 0.5));

      final [right] = await render(edit.mixTrack(0, pan: 0.5));
      final [left] = await render(edit.mixTrack(0, pan: -1), name: 'Left');

      final far = 0.5 * math.cos(math.pi / 4);
      expect(Wav.mixdown(right).samples.first, closeTo(far, 1e-6));
      expect(Wav.mixdown(right).samples[1], closeTo(0.5, 1e-6));
      expect(Wav.mixdown(left).samples.take(2), [0.5, closeTo(0, 1e-6)]);
    });

    test('render takes an odd number of samples', () async {
      final edit = await editOf(List.filled(101, 0.5));

      final [file] = await render(edit, kind: MixdownKind.everyTrack);

      expect(Wav.mixdown(file).frames, 101);
      expect(File(file).lengthSync().isEven, isTrue);
    });

    test('render never has a whole recording in memory', () async {
      // An hour, at this rate.
      const frames = 8000 * 3600;
      final short = await editOf([0]);
      final stem = File('${short.source.folder}/stem.wav');
      stem.openSync(mode: FileMode.append)
        ..truncateSync(stem.lengthSync() + (frames - 1) * 4)
        // Without a size it goes on to the end of the file.
        ..setPositionSync(40)
        ..writeFromSync([0, 0, 0, 0])
        ..closeSync();
      final edit = short.copyWith(
        columns: [
          EditColumn(
            part: 0,
            name: '',
            start: 0,
            length: frames,
            cells: short.columns.single.cells,
          ),
        ],
      );
      final before = ProcessInfo.maxRss;

      final [file] = await render(edit, kind: MixdownKind.everyTrack);

      expect(File(file).lengthSync(), 44 + frames * 3);
      // The stem alone is 110 MB.
      expect(ProcessInfo.maxRss - before, lessThan(60 << 20));
    });

    test('render makes a file name of any name', () async {
      final edit = await editOf([0.5]);

      final [file] = await render(edit, name: 'AC/DC: "live"? ');

      expect(file, '${out.path}/AC-DC- -live--.wav');
    });

    test('render says how far it is', () async {
      final edit = await editOf(List.filled(40000, 0.5));

      final progress = await edits
          .render(edit, to: out.path, name: 'Song', kind: MixdownKind.song)
          .map((mixdown) => mixdown.progress)
          .toList();

      expect(progress.length, greaterThan(4));
      expect(progress, [...progress]..sort());
      expect(progress.last, 1);
    });

    test('render writes over nothing without being told', () async {
      final edit = await editOf([0.5]);
      final [file] = await render(edit);
      final louder = edit.mixTrack(0, level: 1.5);

      await expectLater(render(louder), throwsA(isA<MixdownExistsException>()));
      expect(Wav.mixdown(file).samples.first, 0.5);

      await render(louder, replace: true);
      expect(Wav.mixdown(file).samples.first, 0.75);
    });

    test('render leaves nothing when it is cancelled', () async {
      final edit = await editOf(List.filled(8000 * 60, 0.5));

      final subscription = edits
          .render(edit, to: out.path, name: 'Song', kind: MixdownKind.song)
          .listen(null);
      while (out.listSync().isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      await subscription.cancel();

      expect(out.listSync(), isEmpty);
    });

    test('render says when a file is not there, and leaves nothing', () async {
      final edit = await editOf([0.5]);
      final cell = edit.columns.single.cells.single;

      for (final broken in [
        gridEdit(['X']),
        edit.withCell(0, EditCell(on: cell.on, from: 0, dry: true)),
      ]) {
        await expectLater(render(broken), throwsA(isA<EditSourceException>()));
      }
      File('${edit.source.folder}/stem.wav').writeAsStringSync('not a WAV');
      await expectLater(render(edit), throwsA(isA<EditSourceException>()));
      expect(out.listSync(), isEmpty);
    });

    test('render says when it cannot write', () async {
      final edit = await editOf([0.5]);
      File('${out.path}/taken').writeAsStringSync('');

      await expectLater(
        edits
            .render(
              edit,
              to: '${out.path}/taken',
              name: 'Song',
              kind: MixdownKind.song,
            )
            .last,
        throwsA(isA<MixdownException>()),
      );
    });

    test('render says when the disk is full', () async {
      final edit = await editOf([0.5]);
      Link('${out.path}/Song.wav.part').createSync('/dev/full');

      await expectLater(render(edit), throwsA(isA<MixdownException>()));
      expect(File('${out.path}/Song.wav').existsSync(), isFalse);
    }, testOn: 'linux');

    test('render says when a folder is in the way', () async {
      final edit = await editOf([0.5]);
      Directory('${out.path}/Song.wav').createSync();

      await expectLater(render(edit), throwsA(isA<MixdownException>()));
      expect(out.listSync(), hasLength(1));
    });

    test('render says when it did not get to the end', () async {
      final edit = await editOf([0.5]);
      // An edit that no move makes: a track without its cells.
      final broken = edit.copyWith(
        columns: [edit.columns.single.copyWith(cells: const [])],
      );

      await expectLater(render(broken), throwsA(isA<MixdownException>()));
      expect(out.listSync(), isEmpty);
    });

    test('render says when it is too long for a WAV file', () async {
      final edit = await editOf([0.5]);

      final long = edit.copyWith(
        columns: [
          EditColumn(
            part: 0,
            name: '',
            start: 0,
            // Eight hours in stereo.
            length: 48000 * 3600 * 8,
            cells: edit.columns.single.cells,
          ),
        ],
      );

      await expectLater(render(long), throwsA(isA<MixdownException>()));
    });
  });
}
