import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:document_store_client/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_client/testing.dart';
import 'package:take_player_client/testing.dart';
import 'package:takes_repository/takes_repository.dart';

import '../helpers/quick_timers.dart';
import '../helpers/take_console.dart';

const _access = ConsoleAccess(
  address: ConsoleAddress('segno.local', 7346),
  consoleId: 'console-1',
  token: 'secret-token',
);

/// A take of 50.75 seconds at 800 Hz, so a remade sound has three pieces.
const _second = 800;
const int _pieceFrames = 20 * _second;

void main() {
  group(TakesRepository, () {
    late Directory root;
    late TakeConsole console;
    late TakesRepository takes;

    TakesRepository over(ConsoleLinkClient link) => TakesRepository(
      link: link,
      documents: FakeDocumentStore(root: '${root.path}/device'),
      player: FakeTakePlayer(),
      sharing: FakeShareClient(),
    );

    setUp(() async {
      root = Directory.systemTemp.createTempSync('remade');
      console = await TakeConsole.at('${root.path}/console', loops: 24);
      takes = over(console);
      await takes.get(
        'take-1',
        access: _access,
        files: TakeFiles.mix,
        name: 'Paper Lanterns',
        at: null,
      );
    });

    tearDown(() => root.deleteSync(recursive: true));

    Future<String> folder() async => (await takes.local.first)
        .firstWhere((take) => take.folder != null)
        .folder!
        .path;

    /// The files in the remade sounds of the take, by their path in it.
    Future<List<String>> remadeFiles() async {
      final path = await folder();
      final remade = Directory('$path/remade');
      if (!remade.existsSync()) return const [];
      return [
        for (final file in remade.listSync(recursive: true).whereType<File>())
          file.path.substring(path.length + 1),
      ]..sort();
    }

    RemadeFetch fetch({
      String takeId = 'take-1',
      String track = 'track:0',
      String name = 'a1',
      int frame = 0,
      ConsoleAccess? access = _access,
    }) => takes.fetchRemade(
      takeId,
      access: access,
      track: track,
      name: name,
      frame: frame,
    );

    /// Everything a fetch says, and how long it would have waited.
    Future<(List<RemadeProgress>, List<Duration>)> all(
      RemadeFetch fetch,
    ) async {
      var said = <RemadeProgress>[];
      final waits = await withQuickTimers(
        () async => said = await fetch.progress.toList(),
      );
      return (said, waits.where((wait) => wait > Duration.zero).toList());
    }

    const whole = RemadeProgress(RemadeStep.whole, here: 3, total: 3);
    RemadeProgress coming(int here) =>
        RemadeProgress(RemadeStep.coming, here: here, total: 3);
    RemadeProgress at(RemadeStep step, {int here = 0}) =>
        RemadeProgress(step, here: here, total: 3);

    group('pedals', () {
      const board = TakeBoard(
        board: BoardInfo(sound: BoardSound(changed: false), runs: []),
        knobs: KnobsInfo({}),
        sound: RemadeNames(played: 'a1', unmuted: 'a2'),
      );

      Future<Map<String, TakeBoard>?> pedals() =>
          takes.pedals('take-1', access: _access, language: 'en');
      Future<TakeBoard?> change(String track) => takes.changePedals(
        'take-1',
        access: _access,
        track: track,
        chains: const {},
        language: 'en',
      );

      setUp(() => console.pedals = const TakePedalsReply({'track:0': board}));

      test('come from the console, and change there', () async {
        expect(await pedals(), {'track:0': board});
        expect(await change('track:0'), board);
      });

      test('are refused when the console cannot have them', () async {
        final refused = throwsA(isA<PedalsRefusedException>());
        await expectLater(change('track:9'), refused);
        console.refusal = const BadReply();
        await expectLater(change('track:0'), refused);
        expect('${const PedalsRefusedException()}', 'PedalsRefusedException');
      });

      test('are null when the console cannot be asked', () async {
        console.refusal = const NoConsole();
        expect(await pedals(), isNull);
        expect(await change('track:0'), isNull);
      });
    });

    group('fetchRemade', () {
      test('brings every piece as a sound file of its own', () async {
        final (said, _) = await all(fetch());

        expect(said, [coming(0), coming(1), coming(2), whole]);
        expect(console.remadesAsked, ['track:0/a1']);
        expect(await remadeFiles(), [
          'remade/track-0/a1/0000.wav',
          'remade/track-0/a1/0001.wav',
          'remade/track-0/a1/0002.wav',
        ]);
        for (var piece = 0; piece < 3; piece++) {
          final samples = console.bytesOfPiece(piece);
          final bytes = File(
            '${await folder()}/remade/track-0/a1/000$piece.wav',
          ).readAsBytesSync();
          final header = ByteData.sublistView(bytes);
          expect(header.getUint16(20, Endian.little), 3, reason: 'floats');
          expect(header.getUint16(22, Endian.little), 2, reason: 'channels');
          expect(header.getUint32(24, Endian.little), _second);
          expect(header.getUint32(40, Endian.little), samples.length);
          expect(bytes.sublist(44), samples);
        }
      });

      test('begins with the piece that is heard, and ends before it', () async {
        await all(fetch(frame: _pieceFrames));

        expect(console.pieces, [1, 2, 0]);
      });

      test('begins at an end for a place outside the take', () async {
        await all(fetch(frame: 100 * _pieceFrames));
        await all(fetch(name: 'a2', frame: -1));

        expect(console.pieces, [2, 0, 1, 0, 1, 2]);
      });

      test('goes on with the piece at a new place', () async {
        final remade = fetch();
        console.onPiece = (piece) {
          if (piece == 0) remade.frame = 2 * _pieceFrames;
        };

        await all(remade);

        expect(console.pieces, [0, 2, 1]);
        expect(console.piecesEnded, isEmpty);
      });

      test('brings only the pieces that are not here', () async {
        await all(fetch());
        File('${await folder()}/remade/track-0/a1/0001.wav').deleteSync();
        console.pieces.clear();

        final (said, _) = await all(fetch());

        expect(said, [coming(2), whole]);
        expect(console.pieces, [1]);
      });

      test('says without the console that all of it is here', () async {
        await all(fetch());
        console.remadesAsked.clear();

        final (said, _) = await all(fetch(access: null));

        expect(said, [whole]);
        expect(console.remadesAsked, isEmpty);
      });

      test('brings each piece as soon as it is made', () async {
        console.remades = [
          const RemadeReply(.waiting),
          const RemadeReply(.making),
          console.remadeAt(_pieceFrames - 1),
          console.remadeAt(_pieceFrames),
          console.remadeAt(_pieceFrames),
          ...console.remades,
        ];

        // The piece that is heard is not made yet, so another one comes first.
        final (said, waits) = await all(fetch(frame: _pieceFrames));

        expect(said, [
          at(RemadeStep.waiting),
          coming(0),
          coming(1),
          coming(2),
          whole,
        ]);
        expect(console.pieces, [0, 1, 2]);
        expect(waits, List.filled(4, const Duration(milliseconds: 300)));
      });

      test('waits while the console records', () async {
        console
          ..remades = [const TakeRunning(), ...console.remades]
          ..pieceFailures[1] = [const TakeRunning()];

        final (said, waits) = await all(fetch());

        expect(said, [
          at(RemadeStep.recording),
          coming(0),
          coming(1),
          at(RemadeStep.recording, here: 1),
          coming(1),
          coming(2),
          whole,
        ]);
        expect(waits, List.filled(2, const Duration(seconds: 5)));
        expect(await remadeFiles(), hasLength(3));
      });

      test('says why nothing comes any more', () async {
        final silent = console.remades.single;
        for (final (reply, step) in [
          (const RemadeReply(.unknown), RemadeStep.unknown),
          (const RemadeReply(.failed), RemadeStep.failed),
          (const RemadeReply(.noRoom), RemadeStep.noRoomOnConsole),
          (const NoConsole(), RemadeStep.notConnected),
          (const NotFound(), RemadeStep.notConnected),
          // A sound of another take.
          (
            const RemadeReply(.ready, frames: 9, total: 9, sampleRate: _second),
            RemadeStep.failed,
          ),
        ]) {
          console.remades = [reply];
          final (said, waits) = await all(fetch());
          expect(said, [at(step)], reason: '$reply');
          expect(waits, isEmpty);
          expect(step.isLast, isTrue);
        }
        console.remades = [silent];

        final (said, _) = await all(fetch(access: null));
        expect(said, [at(RemadeStep.notConnected)]);
        expect(console.pieces, isEmpty);
      });

      test('gets a piece again that was cut or is too short', () async {
        console
          ..pieceFailures[0] = [const NoConsole()]
          ..shortPieces.add(1);
        console.onPiece = (piece) async {
          if (console.pieces.where((other) => other == 1).length == 2) {
            console.shortPieces.clear();
          }
        };

        final (said, _) = await all(fetch());

        expect(said, [coming(0), coming(1), coming(2), whole]);
        expect(console.pieces, [0, 0, 1, 1, 2]);
        // It asks how the sound is before it tries again.
        expect(console.remadesAsked, hasLength(3));
        expect(await remadeFiles(), hasLength(3));
      });

      test('gives up when a piece is cut again and again', () async {
        console.pieceFailures[1] = List.filled(3, const NoConsole()).toList();

        final (said, _) = await all(fetch());

        expect(said.last, at(RemadeStep.notConnected, here: 1));
        expect(console.pieces, [0, 1, 1, 1]);
        expect(await remadeFiles(), ['remade/track-0/a1/0000.wav']);
      });

      test('says that a cut was a recording', () async {
        console
          ..pieceFailures[0] = [const NoConsole()]
          ..remades = [
            console.remades.single,
            const TakeRunning(),
            console.remades.single,
          ];

        final (said, _) = await all(fetch());

        expect(said.take(3), [coming(0), at(RemadeStep.recording), coming(0)]);
        expect(said.last, whole);
      });

      test('says that this device has no room', () async {
        // Nothing can be written where a file is in place of the folder.
        File('${await folder()}/remade').writeAsStringSync('');

        final (said, _) = await all(fetch());

        expect(said, [coming(0), at(RemadeStep.noRoomHere)]);
      });

      test('ends in the middle of a piece, and leaves no part of it', () async {
        console.stuckPieces.add(1);
        final asked = Completer<void>();
        console.onPiece = (piece) {
          if (piece == 1) asked.complete();
        };
        final hearing = fetch().progress.listen(null);
        await asked.future;
        while (!(await remadeFiles()).any((name) => name.endsWith('.part'))) {}

        await hearing.cancel();

        expect(console.piecesEnded, [1]);
        expect(await remadeFiles(), ['remade/track-0/a1/0000.wav']);

        // And another one goes on from there.
        console
          ..stuckPieces.clear()
          ..onPiece = null;
        expect((await all(fetch())).$1, [coming(1), coming(2), whole]);
      });

      test('ends while it waits', () async {
        console.remades = [const TakeRunning()];
        final waiting = Completer<void>();
        final hearing = fetch().progress.listen((_) => waiting.complete());
        await waiting.future;
        await pumpEventQueue();

        await hearing.cancel();
        await pumpEventQueue();

        expect(console.remadesAsked, hasLength(1));
      });

      test('gets one piece at a time, though two sounds are wanted', () async {
        final ended = await Future.wait([
          fetch().progress.last,
          fetch(name: 'a2').progress.last,
          fetch(track: 'loop:1:0').progress.last,
          // The same one again, which finds the pieces of the first.
          fetch().progress.last,
        ]);

        expect(ended, everyElement(whole));
        expect(console.mostAtOnce, 1);
        expect(console.pieces, hasLength(9));
        expect(await remadeFiles(), hasLength(9));
        expect(await remadeFiles(), contains('remade/loop-1-0/a1/0000.wav'));
      });

      test('says nothing of a take that is not here', () async {
        expect(await fetch(takeId: 'take-2').progress.toList(), isEmpty);
      });

      test('makes no path of a name or a track that is none', () async {
        for (final (track, name) in [
          ('track:0', '../a1'),
          ('track:0', ''),
          ('../track:0', 'a1'),
        ]) {
          expect((await all(fetch(track: track, name: name))).$1, [
            const RemadeProgress(RemadeStep.failed),
          ]);
        }
        expect(console.remadesAsked, isEmpty);
        expect(await remadeFiles(), isEmpty);
      });
    });

    group('keepRemade', () {
      test('removes the other sounds of every track', () async {
        await all(fetch());
        await all(fetch(name: 'a2'));
        await all(fetch(track: 'track:1', name: 'b1'));

        await takes.keepRemade('take-1', {'a2'});

        expect(
          await remadeFiles(),
          everyElement(startsWith('remade/track-0/a2/')),
        );
        expect(await remadeFiles(), hasLength(3));
        final path = await folder();
        expect(Directory('$path/remade/track-1').existsSync(), isFalse);
        expect(await takes.isWhole('take-1'), isTrue);
      });

      test('does nothing without remade sounds', () async {
        await takes.keepRemade('take-1', {});
        await takes.keepRemade('take-2', {});

        expect(await remadeFiles(), isEmpty);
      });
    });

    test('fetches a changed track of the pretend console', () async {
      final pretend = PretendConsoleLinkClient();
      const access = ConsoleAccess(
        address: ConsoleAddress.pretend,
        consoleId: 'pretend',
        token: 'token',
      );
      takes = over(pretend);
      const id = '5e60a7e0000000000000000000000003';
      await takes.get(
        id,
        access: access,
        files: TakeFiles.mix,
        name: 'Pretend',
        at: null,
      );
      final boards = (await takes.pedals(id, access: access, language: 'en'))!;
      final MapEntry(key: track, value: board) = boards.entries.first;

      final changed = await takes.changePedals(
        id,
        access: access,
        track: track,
        chains: {
          for (final chain in board.board.runs.single.chains) chain: const [],
        },
        language: 'en',
      );
      final RemadeProgress(:step, :here, :total) = await takes
          .fetchRemade(
            id,
            access: access,
            track: track,
            name: changed!.sound!.played,
            frame: 0,
          )
          .progress
          .last;

      expect(step, RemadeStep.whole);
      expect((here, total), (2, 2));
    });
  });
}
