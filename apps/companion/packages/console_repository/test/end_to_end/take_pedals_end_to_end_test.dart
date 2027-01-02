import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/both_ends.dart';

const int _pieceBytes = kRemadePieceSeconds * 48000 * 8;

void main() {
  group('The pedals of a take', () {
    late BothEnds ends;
    late Device tablet;
    late ConsoleAccess access;
    late Directory folder;
    late Uint8List sound;

    const board = TakeBoard(
      board: BoardInfo(sound: BoardSound(changed: false), runs: []),
      knobs: KnobsInfo({}),
      presses: [PedalPress(frame: 48000, slot: 'ñ', on: false)],
      sound: RemadeNames(played: 'a1', unmuted: 'a2'),
    );

    Stream<List<int>> piece(int piece) => tablet.client.remadePiece(
      access,
      'take-1',
      track: 'track:0',
      name: 'a1',
      piece: piece,
    );

    Future<List<int>> bytesOf(Stream<List<int>> piece) async =>
        await piece.expand((bytes) => bytes).toList();

    setUp(() async {
      ends = await BothEnds.start();
      tablet = await ends.linked('tablet');
      access = tablet.app.access!;
      folder = await Directory.systemTemp.createTemp('segno-end-to-end-');
      addTearDown(() => folder.delete(recursive: true));

      // A sound of a piece and a quarter.
      final random = Random(7);
      sound = Uint8List.fromList([
        for (var i = 0; i < _pieceBytes * 5 ~/ 4; i++) random.nextInt(256),
      ]);
      final file = File('${folder.path}/a1.part')..writeAsBytesSync(sound);
      ends.console
        ..takes['take-1'] = ServedTake(
          files: [
            ServedFile(
              name: 'performance.wav',
              path: file.path,
              bytes: sound.length,
              etag: '"1"',
            ),
          ],
          sampleRate: 48000,
        )
        ..remadeFile = file
        ..remadeReply = RemadeReply(
          .ready,
          frames: sound.length ~/ 8,
          total: sound.length ~/ 8,
          sampleRate: 48000,
        );
    });

    test('are read and changed', () async {
      const pedals = TakePedalsReply({'track:0': board});
      const ask = PedalsAsk({
        'track:0': [
          TakePedal('ñ', on: true, values: {2: 0.25}),
        ],
      });
      ends.console
        ..pedals = pedals
        ..board = board;

      expect(
        await tablet.client.takePedals(access, 'take-1', language: 'es'),
        pedals,
      );
      expect(
        await tablet.client.setTakePedals(
          access,
          'take-1',
          track: 'track:0',
          ask: ask,
          language: 'es',
        ),
        board,
      );
      expect(ends.console.pedalAsks.single, ask);
      expect(
        await tablet.client.remade(
          access,
          'take-1',
          track: 'track:0',
          name: 'a1',
        ),
        ends.console.remadeReply,
      );
    });

    test('have a sound that comes beside the download of the take', () async {
      final [file] = (await tablet.client.takeFiles(access, 'take-1')).files;
      final here = '${folder.path}/here.wav';

      final results = await Future.wait<Object>([
        tablet.client
            .download(access, takeId: 'take-1', file: file, to: here)
            .last,
        bytesOf(piece(0)),
      ]);

      expect(File(here).readAsBytesSync(), sound);
      expect(results.last, sound.sublist(0, _pieceBytes));
      expect(await bytesOf(piece(1)), sound.sublist(_pieceBytes));
      await expectLater(bytesOf(piece(2)), throwsA(isA<NotFound>()));
    });

    test('have a piece again that the network cut', () async {
      ends.network.cutAfter = 1024 * 1024;

      await expectLater(bytesOf(piece(0)), throwsA(isA<NoConsole>()));

      expect(await bytesOf(piece(0)), sound.sublist(0, _pieceBytes));
      await tablet.online();
      await ends.expectSame([tablet]);
    });

    test('have no sound while the console records', () async {
      var came = 0;
      await expectLater(
        piece(0).forEach((bytes) {
          came += bytes.length;
          ends.console.armed = true;
        }),
        throwsA(isA<NoConsole>()),
      );
      expect(came, inExclusiveRange(0, _pieceBytes));

      await expectLater(bytesOf(piece(0)), throwsA(isA<TakeRunning>()));
      await expectLater(
        tablet.client.remade(access, 'take-1', track: 'track:0', name: 'a1'),
        throwsA(isA<TakeRunning>()),
      );

      ends.console.armed = false;
      await pumpEventQueue();
      expect(await bytesOf(piece(0)), hasLength(_pieceBytes));
    });
  });
}
