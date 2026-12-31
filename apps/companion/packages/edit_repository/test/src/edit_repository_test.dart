import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:document_store_client/document_store_client.dart';
import 'package:document_store_client/testing.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:take_player_client/testing.dart';

import '../helpers/grid.dart';
import '../helpers/remade.dart';
import '../helpers/takes.dart';

class _MockDocumentStore extends Mock implements DocumentStore;

void main() {
  group(EditRepository, () {
    late FakeDocumentStore documents;
    late EditRepository edits;

    setUp(() {
      documents = FakeDocumentStore();
      edits = EditRepository(documents: documents, player: FakeTakePlayer());
    });

    final notThere = throwsA(isA<EditSourceException>());

    group('read', () {
      test('gives the loops and the files of a take', () async {
        final take = await edits.read(await writeTake());

        expect(take.timeline.loops, hasLength(4));
        expect(take.mix, ['master-001.wav', 'master-002.wav']);
        expect(take.inputs, {
          0: ['input-0-001.wav'],
        });
        expect(take.tracks[1]!.heard, isNull);
        expect(take.tracks[1]!.lanes, const [
          EditLane(
            files: ['stems/wet/track1-lane0.wav'],
            dry: 'stems/dry/track1-lane0.wav',
            pan: 0.5,
          ),
        ]);
      });

      test('gives what was heard of a track with pedals of its own, whose '
          'lanes need not be here', () async {
        final source = await writeTake(pedalsTake);
        Directory('${source.folder}/stems/wet').deleteSync(recursive: true);

        final take = await edits.read(source);

        expect(take.tracks[0]!.heard, 'stems/heard/track0.wav');
        final track = asPlayed(take).tracks.first;
        // Its place is in the file, and that of the dry lane beside it.
        expect(track.pan, 0);
        expect(track.lanes.single.pan, -0.5);
      });

      test('has no track whose file with its pedals is not here', () async {
        final source = await writeTake(pedalsTake);
        Directory('${source.folder}/stems/heard').deleteSync(recursive: true);

        expect((await edits.read(source)).tracks, isEmpty);
      });

      test('has no tracks when only the mix is here', () async {
        final source = await writeTake();
        Directory('${source.folder}/stems/wet').deleteSync(recursive: true);

        final take = await edits.read(source);

        expect(take.tracks, isEmpty);
        expect(mixOf(take).length, pretendTake.frames);
      });

      test('takes no path from a console but that of a stem', () async {
        final source = await writeTake();
        File('${source.folder}/stems/stems.json').writeAsStringSync('''
{"lanes": [
  {"channel": 0, "lane": 0, "wet": "../secret.wav"},
  {"channel": 1, "lane": 0, "wet": "stems/wet/track1-lane0.wav",
    "dry": "/etc/passwd"},
  "no lane"
]}''');

        final take = await edits.read(source);

        expect(take.tracks.keys, [1]);
        expect(take.tracks[1]!.lanes.single.dry, isNull);
      });

      test('has no tracks without a readable list of stems', () async {
        final source = await writeTake();
        final index = File('${source.folder}/stems/stems.json')
          ..writeAsStringSync('{');

        expect((await edits.read(source)).tracks, isEmpty);
        index.deleteSync();
        expect((await edits.read(source)).tracks, isEmpty);
      });

      test('says when there is no take', () {
        expect(edits.read(gridSource), notThere);
      });
    });

    group('open and save', () {
      test('give back every change, without the folder', () async {
        final edit =
            gridEdit(['XX.'], live: ['XXX'], areRemade: true, parts: 'ABB')
                .mixTrack(0, level: 0.5, pan: -0.25, late: 12, muted: true)
                .mixTrack(1, alone: true)
                .setGain((column: 0, track: 0), EditScope.here, 0.7)
                .fade((column: 1, track: 0), EditScope.here, EditFade.fadeIn)
                .fade((column: 0, track: 1), EditScope.here, EditFade.fadeOut)
                .playBar(
                  (column: 0, track: 0),
                  EditScope.here,
                  bar: 1,
                  source: EditCell.silentBar,
                )
                .withCell(
                  2,
                  const EditCell(on: false, from: 4, dry: true, ringing: true),
                )
                .namePart(0, 'Verse');

        await edits.save(edit);

        expect(await edits.open(gridSource), edit);
        expect(documents.documents['edit-take-1'], isNot(contains('/takes/')));
        const moved = EditSource(takeId: 'take-1', folder: '/elsewhere');
        expect((await edits.open(moved))!.source, moved);
      });

      test('give back a track with pedals of its own', () async {
        final edit = asPlayed(await edits.read(await writeTake(pedalsTake)));

        await edits.save(edit);

        final opened = await edits.open(edit.source);
        expect(opened, edit);
        expect(opened!.tracks.first.heard, 'stems/heard/track0.wav');
      });

      test('give back changed pedals', () async {
        final chains = {
          'loop:0:0': const [
            EditPedal('a', on: false, values: {0: 0.25, 11: 1}),
            EditPedal('b'),
          ],
          'loop:0:1': const <EditPedal>[],
          'track:0': const [EditPedal('new-1', look: 'Spring reverb')],
        };
        final named = asPlayed(await edits.read(await writeTake()))
            .remadeAs(['first', 'second'], track: 1);

        for (final edit in [
          named,
          // The console has not said yet how they sound.
          named.setPedals(1, chains),
        ]) {
          await edits.save(edit);

          expect(await edits.open(edit.source), edit);
        }
      });

      test('know whether there is one', () async {
        expect(await edits.hasEdit('take-1'), isFalse);
        expect(await edits.open(gridSource), isNull);

        await edits.save(gridEdit(['X']));

        expect(await edits.hasEdit('take-1'), isTrue);
      });

      test('stay in their own document, whatever the take is called', () async {
        final edit = gridEdit(['X']);
        const source = EditSource(takeId: 'x/../takes', folder: '/takes/x');

        await edits.save(
          TakeEdit(
            source: source,
            sampleRate: edit.sampleRate,
            frames: edit.frames,
            tracks: edit.tracks,
            columns: edit.columns,
          ),
        );

        expect(
          documents.documents.keys.single,
          matches(RegExp(r'^edit-[A-Za-z0-9_-]+$')),
        );
        expect(await edits.hasEdit('x/../takes'), isTrue);
      });

      test('set aside what cannot be read, and say so once', () async {
        for (final broken in [
          '{',
          '{"version": 1}',
          '{"version": 2, "tracks": [], "columns": "none"}',
          '{"version": 2, "tracks": [], "columns": []}',
          '''
{"version": 2, "columns": [], "tracks": [{
  "name": "", "channel": 0, "level": 1, "pan": 0, "remadePan": 0, "late": 0,
  "muted": false, "alone": false, "lanes": [],
  "pedals": {
    "chains": {"track:0": [{"slot": "a", "values": {"b": 1}}]}, "before": []
  }
}]}''',
        ]) {
          documents.documents['edit-take-1'] = broken;

          await expectLater(
            edits.open(gridSource),
            throwsA(isA<EditDocumentException>()),
          );
          expect(documents.aside['edit-take-1'], broken);
          expect(await edits.open(gridSource), isNull);
        }
      });

      test('say when the store does not work', () async {
        final store = _MockDocumentStore();
        const failure = DocumentStoreException('edit-take-1');
        when(() => store.read(any())).thenThrow(failure);
        when(() => store.setAside(any())).thenThrow(failure);
        when(() => store.write(any(), any())).thenThrow(failure);
        final edits = EditRepository(
          documents: store,
          player: FakeTakePlayer(),
        );

        expect(await edits.hasEdit('take-1'), isFalse);
        await expectLater(
          edits.open(gridSource),
          throwsA(isA<EditDocumentException>()),
        );
        await expectLater(
          edits.save(gridEdit(['X'])),
          throwsA(isA<EditDocumentException>()),
        );
      });

      test('write one after the other, and the last one last', () async {
        final store = _MockDocumentStore();
        final levels = <Object?>[];
        final writes = <Completer<void>>[];
        when(() => store.write(any(), any())).thenAnswer((call) {
          final json = call.positionalArguments[1] as Map<String, Object?>;
          final track = (json['tracks']! as List<Object?>).first;
          levels.add((track! as Map<String, Object?>)['level']);
          writes.add(Completer());
          return writes.last.future;
        });
        final edits = EditRepository(
          documents: store,
          player: FakeTakePlayer(),
        );

        TakeEdit leveled(double level) =>
            gridEdit(['X']).mixTrack(0, level: level);
        final saved = [
          for (final level in [0.1, 0.2, 0.3]) edits.save(leveled(level)),
        ];
        expect(levels, [0.1]);
        writes.first.complete();
        await pumpEventQueue();
        expect(levels, [0.1, 0.3]);
        writes.last.complete();

        await saved.wait;
        expect(levels, [0.1, 0.3]);
      });

      test('open waits for the change that is being written', () async {
        final store = _MockDocumentStore();
        final written = Completer<void>();
        Map<String, Object?>? kept;
        when(() => store.read(any())).thenAnswer((_) async => kept);
        when(() => store.write(any(), any())).thenAnswer((call) async {
          await written.future;
          kept = call.positionalArguments[1] as Map<String, Object?>;
        });
        final edits = EditRepository(
          documents: store,
          player: FakeTakePlayer(),
        );
        final edit = gridEdit(['X']);

        final saved = edits.save(edit);
        final opened = edits.open(gridSource);
        final has = edits.hasEdit('take-1');
        await pumpEventQueue();
        written.complete();

        expect(await opened, edit);
        expect(await has, isTrue);
        await saved;
      });

      test('open gives the one before when a change cannot be '
          'written', () async {
        final store = _MockDocumentStore();
        when(() => store.read(any())).thenAnswer((_) async => null);
        when(() => store.write(any(), any())).thenAnswer((_) async {
          throw const DocumentStoreException('edit-take-1');
        });
        final edits = EditRepository(
          documents: store,
          player: FakeTakePlayer(),
        );

        final saved = expectLater(
          edits.save(gridEdit(['X'])),
          throwsA(isA<EditDocumentException>()),
        );
        expect(await edits.open(gridSource), isNull);
        await saved;
      });
    });

    group('picture', () {
      test('has the peaks of the stem', () async {
        final source = await writeTake();
        final edit = asPlayed(await edits.read(source));

        final picture = await edits.picture(edit, track: 1);

        final stem = Wav.recorded('${source.folder}/stems/wet/track1-lane0.wav')
            .samples;
        expect(picture.framesPerPeak, 80);
        expect(picture.peaks, hasLength((edit.frames / 80).ceil()));
        expect(picture.peaks, [
          for (var at = 0; at < stem.length; at += 80)
            (stem
                        .sublist(at, math.min(at + 80, stem.length))
                        .map((sample) => sample.abs())
                        .reduce(math.max) *
                    255)
                .round(),
        ]);
      });

      test('has the peaks of a track through its pedals', () async {
        final source = await writeTake(pedalsTake);
        final edit = asPlayed(await edits.read(source));
        // A take that was fetched has no stems of such a track's lanes.
        await Directory('${source.folder}/stems/wet').delete(recursive: true);

        final picture = await edits.picture(edit, track: 0);

        final heard = Wav.recorded('${source.folder}/stems/heard/track0.wav')
            .samples;
        expect(picture.peaks, [
          for (var at = 0; at < heard.length; at += 160)
            (heard
                        .sublist(at, math.min(at + 160, heard.length))
                        .map((sample) => sample.abs())
                        .reduce(math.max) *
                    255)
                .round(),
        ]);
        expect(picture.peaks.reduce(math.max), greaterThan(20));
      });

      test('has what was muted from the dry stem', () async {
        final edit = asPlayed(await edits.read(await writeTake()));
        final muted = edit.columns[3];
        expect(muted.cells[1].dry, isTrue);

        int highest(EditPicture picture) => picture.peaks
            .sublist(
              muted.start ~/ picture.framesPerPeak + 1,
              (muted.start + muted.length) ~/ picture.framesPerPeak,
            )
            .reduce(math.max);

        expect(highest(await edits.picture(edit, track: 1)), 0);
        expect(
          highest(await edits.picture(edit, track: 1, dry: true)),
          greaterThan(20),
        );
      });

      test('says when a file is not there', () async {
        final edit = asPlayed(await edits.read(await writeTake()));

        expect(edits.picture(gridEdit(['X']), track: 0), notThere);
        // An input has no dry stem.
        expect(edits.picture(edit, track: 2, dry: true), notThere);
      });
    });
  });
}
