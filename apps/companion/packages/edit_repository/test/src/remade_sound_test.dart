import 'dart:io';
import 'dart:math' as math;

import 'package:document_store_client/testing.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:take_player_client/testing.dart';

import '../helpers/grid.dart';
import '../helpers/remade.dart';
import '../helpers/takes.dart';

void main() {
  group('TrackMoves', () {
    final edit = gridEdit(['XX', 'XX'], live: ['XX']);

    test('setPedals changes one track, which goes on as it was until the '
        'console names its sound', () {
      final changed = edit.setPedals(0, chainsWith(0.1));

      expect(changed.tracks[0].pedals, TrackPedals(chains: chainsWith(0.1)));
      expect(changed.tracks.skip(1), edit.tracks.skip(1));

      final first = soundNamed('first');
      final again = changed
          .nameSound(0, chainsWith(0.1), first)
          .mixTrack(0, level: 0.5)
          .setPedals(0, chainsWith(0.2));
      expect(
        again.tracks[0].pedals,
        TrackPedals(chains: chainsWith(0.2), before: [first]),
      );
      expect(again.tracks[0].level, 0.5);
    });

    test('setPedals changes what was played live when the console can make it '
        'again', () {
      final live = gridEdit(['XX'], live: ['XX'], areRemade: true);

      final track = live.setPedals(1, chainsWith(0.1)).tracks[1];
      expect(track.pedals, TrackPedals(chains: chainsWith(0.1)));
      expect((track.isLive, track.place), (true, 'input:0'));
    });

    test('setPedals does nothing for the same pedals, or to a track without a '
        'place', () {
      final named = edit.remadeAs(['first']);

      expect(named.setPedals(0, chainsWith(0)), named);
      expect(edit.setPedals(2, chainsWith(0)), edit);
    });

    test('setPedals remembers the last 60 sounds', () {
      final many = edit
          .remadeAs([for (var sound = 0; sound < 70; sound++) 'sound-$sound'])
          .setPedals(0, chainsWith(2));

      final before = many.tracks[0].pedals!.before;
      expect(before, hasLength(60));
      expect(before.first, soundNamed('sound-69'));
    });

    test('resetPedals puts back those of the take', () {
      expect(edit.remadeAs(['first', 'second']).resetPedals(0), edit);
    });

    test('nameSound leaves other pedals alone', () {
      final changed = edit.setPedals(0, chainsWith(0.1));

      expect(changed.nameSound(0, chainsWith(0.2), soundNamed('b')), changed);
      expect(edit.nameSound(0, chainsWith(0.2), soundNamed('b')), edit);
    });

    test('nameSound keeps the sound that had another name', () {
      final renamed = edit
          .remadeAs(['first'])
          .nameSound(0, chainsWith(0), soundNamed('second'));

      expect(
        renamed.tracks[0].pedals,
        TrackPedals(
          chains: chainsWith(0),
          sound: soundNamed('second'),
          before: [soundNamed('first')],
        ),
      );
    });
  });

  group(MissingSoundException, () {
    test('says which', () {
      const missing = MissingSound(track: 0, name: 'new', pieces: {0, 1, 2});
      expect(
        const MissingSoundException([missing]).toString(),
        'MissingSoundException: [MissingSound(0, new, {0, 1, 2})]',
      );
    });
  });

  group(EditHistory, () {
    test('undo and redo have the pedals, also with a name that came '
        'later', () {
      final edit = gridEdit(['XX']);
      final first = edit.setPedals(0, chainsWith(0.1));
      final history = EditHistory(edit)
          .change(first)
          .change(first.setPedals(0, chainsWith(0.2)))
          .undo()
          .nameSound(0, chainsWith(0.2), soundNamed('second'))
          .redo()
          .nameSound(0, chainsWith(0.1), soundNamed('first'));

      expect(history.edit.tracks[0].pedals!.sound, soundNamed('second'));
      final back = history.undo();
      expect(back.edit.tracks[0].pedals!.sound, soundNamed('first'));
      expect(back.canRedo, isTrue);
      expect(back.undo().edit, edit);
    });

    test('nameSound takes off pedals that sound as the take does', () {
      final edit = gridEdit(['XX']);
      final history = EditHistory(edit)
          .change(edit.setPedals(0, chainsWith(0.1)))
          .change(edit.setPedals(0, chainsWith(0.2)))
          .nameSound(0, chainsWith(0.2), null);

      expect(history.edit, edit);
      expect(history.undo().edit.tracks[0].pedals, isNotNull);
    });

    test('hearAs gives pedals to every step that has none, as no step', () {
      final edit = gridEdit(['XX']);
      final old = TrackPedals(
        chains: chainsWith(0.5),
        sound: soundNamed('old'),
      );
      final changed = edit.setPedals(0, chainsWith(0.1));
      final history = EditHistory(edit)
          .change(changed)
          .change(changed.resetPedals(0))
          .undo()
          .hearAs(0, old);

      expect(history.edit, changed);
      expect(history.redo().edit.tracks[0].pedals, old);
      final first = history.undo();
      expect(first.edit.tracks[0].pedals, old);
      expect(first.canUndo, isFalse);
    });
  });

  group(EditRepository, () {
    late EditRepository edits;
    late TakeEdit take;
    late Directory out;

    /// The square of the third column was muted.
    const muted = 2 * round;

    setUp(() async {
      edits = EditRepository(
        documents: FakeDocumentStore(),
        player: FakeTakePlayer(),
      );
      out = await temporaryFolder();
      take = gridEdit(['X' * 25])
          .withCell(2, const EditCell(on: false, from: muted, dry: true))
          .movedTo((await temporaryFolder()).path);
    });

    Future<List<double>> render(TakeEdit edit) async {
      final last = await edits
          .render(
            edit,
            to: out.path,
            name: 'Song',
            kind: MixdownKind.everyTrack,
            replace: true,
          )
          .last;
      return Wav.mixdown(last.files.single).samples;
    }

    TakeEdit broughtIn(TakeEdit edit) =>
        edit.bringIn((column: 2, track: 0), EditScope.here);

    test('needsUnmuted is for a square that was muted and sounds', () {
      expect(take.remadeAs(['new']).needsUnmuted(0), isFalse);
      expect(broughtIn(take).needsUnmuted(0), isFalse);
      expect(broughtIn(take.remadeAs(['new'])).needsUnmuted(0), isTrue);
    });

    test('missingSounds counts the pieces that are not here', () async {
      final edit = take.remadeAs(['old', 'new']);
      expect(await edits.missingSounds(take), isEmpty);
      expect(await edits.missingSounds(edit), const [
        MissingSound(track: 0, name: 'new', pieces: {0, 1, 2}),
      ]);

      edit
        ..writeSound('new', pieces: {1})
        ..writeSound('old');
      // Neither of these is a piece of it.
      File(edit.pathOf('new', 0).replaceFirst('.wav', '.wav.part'))
          .writeAsStringSync('');
      File(edit.pathOf('new', 7)).writeAsStringSync('');
      expect(await edits.missingSounds(broughtIn(edit)), const [
        MissingSound(track: 0, name: 'new', pieces: {0, 2}),
        MissingSound(track: 0, name: 'new-unmuted', pieces: {0, 1, 2}),
      ]);

      edit.writeSound('new');
      expect(await edits.missingSounds(edit), isEmpty);
      final unnamed = edit.setPedals(0, chainsWith(1));
      expect(await edits.missingSounds(broughtIn(unnamed)), const [
        MissingSound(track: 0, name: null, pieces: {0, 1, 2}),
      ]);
    });

    test('missingSounds looks nowhere but in the folder of the take', () async {
      final edit = take.remadeAs(['../../../elsewhere']);
      final outside = Directory('${edit.source.folder}/elsewhere')
        ..createSync();
      for (var index = 0; index < 3; index++) {
        File('${outside.path}/000$index.wav').writeAsStringSync('');
      }

      expect((await edits.missingSounds(edit)).single.pieces, {0, 1, 2});
    });

    test('soundNames has what the edit needs, and what sounds until that is '
        'here', () async {
      final edit = take.remadeAs(['oldest', 'older', 'old', 'new']);
      expect(await edits.soundNames(take), isEmpty);
      edit
        ..writeSound('oldest')
        ..writeSound('older')
        ..writeSound('new', pieces: {0});

      expect(await edits.soundNames(edit), {
        'track:0': {'new', 'older'},
      });
      expect(await edits.soundNames(edit.setPedals(0, chainsWith(1))), {
        'track:0': {'new', 'older'},
      });
      expect(await edits.soundNames(broughtIn(edit)), {
        'track:0': {'new', 'older', 'new-unmuted'},
      });

      edit.writeSound('new');
      expect(await edits.soundNames(edit), {
        'track:0': {'new'},
      });
    });

    test('render has the remade sound, and what was muted through its '
        'pedals', () async {
      final edit = take.remadeAs(['new']);
      final played = edit.writeSound('new');
      expectSamples(
        (await render(edit)).sublist(0, muted * 2),
        played.sublist(0, muted * 2),
      );
      expectSamples(
        (await render(edit)).sublist((muted + round + join) * 2),
        played.sublist((muted + round + join) * 2),
      );

      final unmuted = edit.writeSound('new-unmuted');
      final song = await render(broughtIn(edit));
      for (final (from, to, sound) in [
        (0, muted, played),
        (muted + join, muted + round, unmuted),
        (muted + round + join, edit.frames, played),
      ]) {
        expectSamples(
          song.sublist(from * 2, to * 2),
          sound.sublist(from * 2, to * 2),
        );
      }
    });

    test('render refuses while a piece is not here, and writes '
        'nothing', () async {
      final edit = broughtIn(take.remadeAs(['old', 'new']))
        ..writeStems()
        ..writeSound('old')
        ..writeSound('old-unmuted')
        ..writeSound('new')
        ..writeSound('new-unmuted', pieces: {0, 2});

      await expectLater(
        render(edit),
        throwsA(
          isA<MissingSoundException>().having(
            (error) => error.missing,
            'missing',
            const [
              MissingSound(track: 0, name: 'new-unmuted', pieces: {1}),
            ],
          ),
        ),
      );
      await expectLater(
        render(edit.setPedals(0, chainsWith(1))),
        throwsA(isA<MissingSoundException>()),
      );
      expect(out.listSync(), isEmpty);
    });

    test('render needs nothing of a track that is not heard', () async {
      final two = gridEdit(['X' * 25, 'X' * 25])
          .movedTo(take.source.folder)
          .remadeAs(['new'], track: 1);
      final wet = two.writeStems().wet;

      expectSamples(await render(two.mixTrack(1, muted: true)), wet);
    });

    test('picture is of the last sound that is whole, or of the '
        'take', () async {
      final edit = take.remadeAs(['old', 'new'])..writeStems(sample: 0.1);
      Future<int> highest({bool dry = false}) async {
        final picture = await edits.picture(edit, track: 0, dry: dry);
        expect(picture.peaks, hasLength(edit.frames ~/ 20));
        return picture.peaks.toSet().reduce(math.max);
      }

      expect(await highest(), (0.1 * 255).round());
      edit
        ..writeSound('old', sample: (_) => 0.3)
        ..writeSound('new', pieces: {0, 1}, sample: (_) => 0.6);
      expect(await highest(), (0.3 * 255).round());
      edit.writeSound('new', sample: (_) => 0.6);
      expect(await highest(), (0.6 * 255).round());

      expect(await highest(dry: true), (0.1 * 255).round());
      edit.writeSound('new-unmuted', sample: (_) => 0.8);
      expect(await highest(dry: true), (0.8 * 255).round());
    });
  });
}
