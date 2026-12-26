import 'dart:io';

import 'package:console_link_client/console_link_client.dart';
import 'package:daw_export/daw_export.dart';
import 'package:document_store_client/testing.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:take_player_client/testing.dart';

const _source = EditSource(takeId: 'take-1', folder: '/takes/take-1');

const _lanes = [
  EditLane(files: ['wet.wav'], dry: 'dry.wav'),
];

TakeEdit _edit({EditCell cell = const EditCell(on: true, from: 0)}) => TakeEdit(
  source: _source,
  sampleRate: 48000,
  tracks: const [EditTrack(name: 'Drums', lanes: _lanes, channel: 0)],
  columns: [
    EditColumn(part: 1, name: 'A', length: 96000, cells: [cell]),
  ],
);

void main() {
  group(TakeEdit, () {
    test('is another one when one square differs', () {
      expect(_edit(), _edit());
      for (final cell in const [
        EditCell(on: false, from: 0),
        EditCell(on: true, from: 0, fadeTo: 0),
        EditCell(on: true, from: 0, barMap: [0, -1]),
        EditCell(on: true, from: 0, dry: true),
      ]) {
        expect(_edit(), isNot(_edit(cell: cell)));
      }
    });
  });

  group(EditTrack, () {
    test('is another one when it is nudged', () {
      const track = EditTrack(name: 'Drums', lanes: _lanes);

      expect(
        const EditTrack(name: 'Drums', lanes: _lanes, late: 480),
        isNot(track),
      );
    });
  });

  group(EditLane, () {
    test('is another one when it is beside its track', () {
      expect(
        const EditLane(files: ['wet.wav'], dry: 'dry.wav', pan: 0.5),
        isNot(_lanes.single),
      );
    });
  });

  group(EditSource, () {
    test('is another one for another take', () {
      expect(
        const EditSource(takeId: 'take-2', folder: '/takes/take-1'),
        isNot(_source),
      );
    });
  });

  group(EditLoop, () {
    test('is another one when it ends elsewhere', () {
      expect(
        const EditLoop(from: 0, to: 2),
        isNot(const EditLoop(from: 0, to: 1)),
      );
    });
  });

  group(EditRun, () {
    test('is another one when it starts elsewhere in the recording', () {
      EditRun run({int from = 0, bool dry = false}) => EditRun(
        at: 0,
        from: from,
        length: 480,
        levels: const [(at: 0, gain: 1)],
        dry: dry,
      );

      expect(run(), run());
      expect(run(), isNot(run(from: 1)));
      expect(run(), isNot(run(dry: true)));
    });
  });

  group(EditPicture, () {
    test('is another one when its peaks differ', () {
      EditPicture picture(List<int> peaks) =>
          EditPicture(framesPerPeak: 480, peaks: peaks);

      expect(picture([0, 255]), picture([0, 255]));
      expect(picture([0, 255]), isNot(picture([0, 128])));
    });
  });

  group(Mixdown, () {
    test('is another one once its files are there', () {
      expect(
        const Mixdown(progress: 1, files: ['/out/Paper Lanterns.wav']),
        isNot(const Mixdown(progress: 1)),
      );
    });
  });

  group(MixdownExistsException, () {
    test('says which file is there', () {
      expect(
        '${const MixdownExistsException('/out/Paper Lanterns.wav')}',
        contains('/out/Paper Lanterns.wav'),
      );
    });
  });

  group(EditRepository, () {
    late FakeTakePlayer player;
    late FakeDocumentStore documents;
    late EditRepository edits;

    setUp(() {
      player = FakeTakePlayer();
      documents = FakeDocumentStore();
      edits = EditRepository(documents: documents, player: player);
    });

    test('can lay out no take for now, and says which', () {
      final refusal = throwsA(
        isA<EditSourceException>().having(
          (e) => '$e',
          'text',
          contains('take-1'),
        ),
      );

      expect(edits.read(_source), refusal);
      expect(edits.picture(_edit(), track: 0), refusal);
      expect(
        edits
            .render(
              _edit(),
              to: '/out',
              name: 'Paper Lanterns',
              kind: MixdownKind.song,
            )
            .last,
        refusal,
      );
    });

    test('plays and keeps nothing for now', () async {
      await edits.save(_edit());
      await edits.play(
        _edit(),
        fromColumn: 0,
        loop: const EditLoop(from: 0, to: 1),
      );
      await edits.stop();

      await expectLater(edits.column, emitsDone);
      expect(player.voices, isEmpty);
      expect(documents.documents, isEmpty);
      expect(await edits.open(_source), isNull);
      expect(await edits.hasEdit('take-1'), isFalse);
    });
  });

  group('asPlayed and mixOf', () {
    test('keep the take and its rate, and have no column for now', () async {
      const take = PretendTake(
        id: '5e60a7e0000000000000000000000001',
        name: 'Paper Lanterns',
        at: '2026-12-20T21:14:00.000Z',
        bpm: 120,
        loops: 2,
        sampleRate: 8000,
        tracks: [
          PretendTrack('Drums', loops: {0, 1}),
        ],
      );
      final folder = await Directory.systemTemp.createTemp('edit');
      addTearDown(() => folder.delete(recursive: true));
      await writePretendTake(folder, take);
      final source = EditSource(takeId: take.id, folder: folder.path);

      final timeline = TakeTimelineReader.read(folder.path)!;
      final played = EditTake(
        source: source,
        timeline: timeline,
        mix: const ['master-001.wav', 'master-002.wav'],
        tracks: const {0: _lanes},
        inputs: const {
          0: ['input-0-001.wav'],
        },
      );

      for (final edit in [asPlayed(played), mixOf(played)]) {
        expect(edit.source, source);
        expect(edit.sampleRate, 8000);
        expect(edit.columns, isEmpty);
        expect(runsOf(edit, 0), isEmpty);
      }
    });
  });
}
