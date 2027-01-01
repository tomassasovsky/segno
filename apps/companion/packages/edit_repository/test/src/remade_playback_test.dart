import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:document_store_client/testing.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/grid.dart';
import '../helpers/remade.dart';
import '../helpers/takes.dart';

void main() {
  group('EditRepository with changed pedals', () {
    late DiskPlayer player;
    late EditRepository edits;

    /// Three pieces of a remade sound: two whole ones and half of one.
    late TakeEdit take;

    setUp(() async {
      player = DiskPlayer();
      edits = EditRepository(documents: FakeDocumentStore(), player: player);
      take = gridEdit(['X' * 25]).movedTo((await temporaryFolder()).path);
    });

    tearDown(() => expect(player.closedEarly, isEmpty));

    /// Plays all of [edit] but its last moment, which forgets the voices.
    Future<List<double>> playAll(TakeEdit edit) async {
      await edits.play(edit, fromColumn: 0);
      await player.run(0, edit.length - 40);
      return player.heard(edit.length);
    }

    test('play has the pieces that are here, and the take between them, joined '
        'within the pieces', () async {
      final edit = take.remadeAs(['new']);
      final wet = edit.writeStems().wet;
      final remade = edit.writeSound('new', pieces: {0, 2});

      final heard = await playAll(edit);

      // 5 ms before the end of the first piece, and after the start of the
      // last.
      double shareAt(int frame) => switch (frame) {
        < piece - join => 1,
        < piece => (piece - frame) / join,
        < 2 * piece => 0,
        < 2 * piece + join => (frame - 2 * piece) / join,
        _ => 1,
      };
      expectSamples(heard, [
        for (var at = 0; at < heard.length; at++)
          remade[at] * shareAt(at ~/ 2) + wet[at ~/ 2] * (1 - shareAt(at ~/ 2)),
      ], slack: 1e-6);
    });

    test('play has the sound from before where the last one is not here, and '
        'the take where neither is', () async {
      final edit = take.remadeAs(['old', 'new']);
      final wet = edit.writeStems().wet;
      final old = edit.writeSound('old', pieces: {0, 1});
      final last = edit.writeSound('new', pieces: {1});

      final heard = await playAll(edit);

      // A moment of the take is between two of them.
      for (final (sound, column) in [(old, 5), (last, 15)]) {
        final from = column * round * 2;
        expectSamples(
          heard.sublist(from, from + 2000),
          sound.sublist(from, from + 2000),
          slack: 1e-6,
        );
      }
      expect(heard[piece * 2], closeTo(wet[piece], 1e-6));
      expect(heard[piece * 4 + 100], closeTo(wet[piece * 2 + 50], 1e-6));
    });

    test('play is as loud as it was through every change, also when pieces '
        'come while it plays', () async {
      final edit = take
          .remadeAs(['old', 'new'])
          .fade((column: 9, track: 0), EditScope.here, EditFade.fadeOut);
      final whole = edit.writeStems(sample: 0.25).wet;
      double even(int _) => 0.25;
      edit
        ..writeSound('old', pieces: {0}, sample: even)
        ..writeSound('new', pieces: {1}, sample: even);

      await edits.play(edit, fromColumn: 0);
      await player.run(0, 15000);
      edit.writeSound('new', pieces: {0, 1}, sample: even);
      await edits.piecesChanged();
      await player.run(15000, piece + 9000);
      edit.writeSound('new', sample: even);
      await edits.piecesChanged();
      await player.run(piece + 9000, edit.length - 40);

      expect(player.changes, hasLength(2));
      expectSamples(
        player.heard(edit.length),
        [
          for (final (frame, sample) in whole.indexed)
            for (var side = 0; side < 2; side++)
              sample *
                  switch (frame - 9 * round) {
                    < 0 || >= round => 1,
                    final into => 1 - into / round,
                  },
        ].indexed.map((entry) {
          // The fade ends in silence, and the next square rises from it.
          final into = entry.$1 ~/ 2 - 10 * round;
          return into >= 0 && into < join ? entry.$2 * into / join : entry.$2;
        }).toList(),
        slack: 1e-6,
      );
    });

    test('a piece that comes is heard where it plays', () async {
      final edit = take.remadeAs(['new']);
      final wet = edit.writeStems().wet;
      await edits.play(edit, fromColumn: 0);
      await player.run(0, 1000);

      final remade = edit.writeSound('new', pieces: {0});
      await edits.piecesChanged();
      await player.run(1000, 4000);

      final heard = player.heard(3000);
      final change = frameOf(player.changes.single);
      expectSamples(heard.take(change * 2).toList(), [
        for (final sample in wet.take(change)) ...[sample, sample],
      ], slack: 1e-6);
      expectSamples(
        heard.sublist((change + 40) * 2),
        remade.sublist((change + 40) * 2, 6000),
        slack: 1e-6,
      );
    });

    test('a piece that is of nothing in the edit changes nothing', () async {
      final edit = take.remadeAs(['new'])..writeStems();
      await edits.piecesChanged();
      await edits.play(edit, fromColumn: 0);
      await player.run(0, 1000);

      edit.writeSound('other');
      await edits.piecesChanged();

      expect(player.changes, isEmpty);
    });

    test('a piece that comes while files are opened is heard too', () async {
      final edit = take.remadeAs(['new'])..writeStems();
      final stem = '${edit.source.folder}/${edit.tracks[0].lanes[0].files[0]}';
      final wait = player.waits[stem] = Completer();
      final started = edits.play(edit, fromColumn: 0);
      await pumpEventQueue();

      final remade = edit.writeSound('new', pieces: {0});
      await edits.piecesChanged();
      wait.complete();
      await started;

      expectSamples(player.heard(1000), remade.sublist(0, 2000), slack: 1e-6);
    });

    test('only the pieces are open that are heard soon, and no file of the '
        'take once all are here', () async {
      final edit = take.remadeAs(['new']);
      final remade = edit.writeSound('new');
      await edits.prepare(edit);
      expect(player.open, {edit.pathOf('new', 0)});

      await edits.play(edit, fromColumn: 5);
      expect(player.open, {edit.pathOf('new', 0)});
      await player.run(0, 5 * round - 3900);
      expect(player.open, {edit.pathOf('new', 0), edit.pathOf('new', 1)});
      await player.run(5 * round - 3900, 5 * round + 100);
      expect(player.open, {edit.pathOf('new', 1)});

      // Back, to one that was closed.
      await edits.play(edit, fromColumn: 1);
      await player.run(5 * round + 100, 5 * round + 2000);
      expect(player.open, {edit.pathOf('new', 0)});
      final change = frameOf(player.changes.single);
      final heard = player.heard(change + 1000);
      expectSamples(
        heard.sublist(join * 2, change * 2),
        remade.sublist((5 * round + join) * 2, (5 * round + change) * 2),
        slack: 1e-6,
      );
      expectSamples(
        heard.sublist((change + 40) * 2),
        remade.sublist((round + 40) * 2, (round + 1000) * 2),
        slack: 1e-6,
      );
    });

    test('a piece opens again right after it was closed', () async {
      final edit = take.remadeAs(['new']);
      final remade = edit.writeSound('new');
      await edits.play(edit, fromColumn: 9);
      await player.run(0, round - 100);

      // With this the first piece is over.
      player.moveTo(timeOf(round + 100));
      expect(player.open, {edit.pathOf('new', 1)});
      await edits.play(edit, fromColumn: 0);

      final change = frameOf(player.changes.single);
      expectSamples(
        player.heard(change + 1000).sublist((change + 40) * 2),
        remade.sublist(40 * 2, 1000 * 2),
        slack: 1e-6,
      );
    });

    test('the pieces of a change stay open until all of them are', () async {
      final edit = take.remadeAs(['old', 'new'])..writeSound('old');
      final remade = edit.writeSound('new');
      await edits.play(take.remadeAs(['old']), fromColumn: 9);
      await player.run(0, 1000);

      final wait = player.waits[edit.pathOf('new', 1)] = Completer();
      final changed = edits.change(edit);
      await player.run(1000, 1500);
      expect(player.changes, isEmpty);
      wait.complete();
      await changed;
      await player.run(1500, round + 1000);

      final from = frameOf(player.changes.single) + 40;
      expectSamples(
        player.heard(round + 1000).sublist(from * 2),
        remade.sublist((9 * round + from) * 2, (10 * round + 1000) * 2),
        slack: 1e-6,
      );
    });

    test('the clock starts also when silence is first', () async {
      final edit = gridEdit(['..${'X' * 23}'])
          .movedTo(take.source.folder)
          .remadeAs(['new']);
      final remade = edit.writeSound('new');

      final heard = await playAll(edit);

      expect(heard.take(2 * round * 2), everyElement(0));
      expectSamples(
        heard.sublist((2 * round + join) * 2),
        remade.sublist((2 * round + join) * 2),
        slack: 1e-6,
      );
    });

    test('a piece that does not open sounds as before', () async {
      final edit = take.remadeAs(['new']);
      final wet = edit.writeStems().wet;
      edit.writeSound('new');
      for (final index in [0, 1]) {
        File(edit.pathOf('new', index)).writeAsStringSync('');
      }

      // The first one is found at the start, and the other on the way.
      final heard = await playAll(edit);

      expectSamples(heard.sublist(0, piece * 4), [
        for (final sample in wet.take(piece * 2)) ...[sample, sample],
      ], slack: 1e-6);
    });

    group('a square that was muted', () {
      const muted = 3 * round;
      late TakeEdit edit;

      setUp(() {
        edit = take
            .withCell(3, const EditCell(on: true, from: muted, dry: true))
            .remadeAs(['new']);
      });

      test('is of the sound without its mutes', () async {
        final played = edit.writeSound('new');
        final unmuted = edit.writeSound('new-unmuted');

        final heard = await playAll(edit);

        for (final (from, to, sound) in [
          (0, muted, played),
          (muted + join, muted + round, unmuted),
          (muted + round + join, edit.frames, played),
        ]) {
          expectSamples(
            heard.sublist(from * 2, to * 2),
            sound.sublist(from * 2, to * 2),
            slack: 1e-6,
          );
        }
      });

      test('is of the dry stem until that is here, and silent without '
          'one', () async {
        final dry = edit.writeStems().dry;
        edit.writeSound('new');
        await edits.play(edit, fromColumn: 3.5);
        expectSamples(
          player.heard(1000),
          [
            for (final sample in dry.skip(muted + round ~/ 2).take(1000)) ...[
              sample,
              sample,
            ],
          ].indexed.map((entry) {
            // It is cut in there, so it rises.
            return entry.$2 * math.min(1, entry.$1 ~/ 2 / join);
          }).toList(),
          slack: 1e-6,
        );
        await edits.stop();
        player.planned.clear();

        File('${edit.source.folder}/${edit.tracks[0].lanes[0].dry}')
            .deleteSync();
        await edits.play(edit, fromColumn: 3.5);
        expect(player.heard(1000), everyElement(0));
      });
    });

    test('play and render place a sound, or move it beside where it is when '
        'its places are in it', () async {
      TakeEdit placed(double pan, {required double remadePan}) => take
          .copyWith(
            tracks: [
              EditTrack(
                name: 'Bass',
                channel: 0,
                lanes: take.tracks[0].lanes,
                pan: 0.5,
                remadePan: remadePan,
              ),
            ],
          )
          .remadeAs(['new'])
          .mixTrack(0, pan: pan, level: 0.5, late: 7);
      final out = await temporaryFolder();
      final remade = take.writeSound('new');

      final half = math.cos(math.pi / 4);
      for (final (pan, remadePan, left, right) in [
        // As the recorded sound.
        (0.5, 0.0, half, 1.0),
        (0.0, 0.0, 1.0, 1.0),
        (-0.5, 0.0, 1.0, half),
        // The track was there already.
        (0.5, -0.5, 1.0, 1.0),
        (0.0, -0.5, 1.0, half),
      ]) {
        final edit = placed(pan, remadePan: remadePan);
        player.planned.clear();
        final heard = await playAll(edit);
        await edits.stop();
        final mixdown = await edits
            .render(
              edit,
              to: out.path,
              name: 'Song $pan $remadePan',
              kind: MixdownKind.song,
            )
            .last;

        expectSamples(heard.sublist(14, 2014), [
          for (final (at, sample) in remade.take(2000).indexed)
            sample / 2 * (at.isOdd ? right : left),
        ], slack: 1e-6);
        expectSamples(
          Wav.mixdown(mixdown.files.single).samples,
          heard,
          slack: 1e-6,
        );
      }
    });
  });
}
