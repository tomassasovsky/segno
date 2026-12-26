import 'dart:async';
import 'dart:io';

import 'package:companion/edit/edit.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:console_repository/console_repository.dart';
import 'package:document_store_client/testing.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:share_client/testing.dart';
import 'package:take_player_client/testing.dart';
import 'package:takes_repository/takes_repository.dart';

class _MockConsoleRepository extends Mock implements ConsoleRepository;

/// The editor over a take of the pretend console, with its files on the disk
/// and only the player pretended.
void main() {
  group(EditCubit, () {
    /// Keys, which are muted in the sixth loop.
    const takeId = '5e60a7e0000000000000000000000003';
    const access = ConsoleAccess(
      address: ConsoleAddress.pretend,
      token: 'pretend',
    );

    late Directory folder;
    late FakeDocumentStore documents;
    late FakeTakePlayer player;
    late TakesRepository takes;
    late ConsoleRepository console;

    setUp(() async {
      folder = await Directory.systemTemp.createTemp('edit');
      documents = FakeDocumentStore(root: folder.path);
      player = FakeTakePlayer(lengths: {});
      takes = TakesRepository(
        link: PretendConsoleLinkClient(),
        documents: documents,
        player: player,
        sharing: FakeShareClient(),
      );
      console = _MockConsoleRepository();
      when(() => console.access).thenReturn(access);
      await takes.get(
        takeId,
        access: access,
        files: TakeFiles.everyTrack,
        name: 'Rehearsal at home',
        at: null,
      );
    });

    tearDown(() => folder.delete(recursive: true));

    /// The player can open what is on the disk.
    void findFiles() {
      for (final file in folder.listSync(recursive: true)) {
        player.lengths[file.path] = const Duration(seconds: 21);
      }
    }

    EditReady ready(EditCubit cubit) => cubit.state as EditReady;

    /// Opens the take as an app that was just started does.
    Future<EditCubit> open() async {
      findFiles();
      final cubit = EditCubit(
        takeId: takeId,
        takes: takes,
        edits: EditRepository(documents: documents, player: player),
        console: console,
      );
      unawaited(cubit.open());
      await cubit.stream.firstWhere(
        (state) => state is EditReady && state.pictures.length > 3,
      );
      return cubit;
    }

    test('hands the player its voices in the turn of the tap', () async {
      final cubit = await open();
      player.voices.clear();

      unawaited(cubit.play(from: 0));
      // The next turn. Everything until then belongs to the tap.
      await Future<void>(() {});

      expect(player.voices, isNotEmpty);
      await cubit.close();
    });

    test('opens as it was after the last step of an app that was '
        'killed', () async {
      final killed = await open();
      final square = (column: ready(killed).edit.columns.length - 2, track: 0);
      killed
        ..change((edit) => edit.setGain(square, EditScope.everywhere, .5))
        ..change((edit) => edit.takeOut(square, EditScope.here));
      final last = ready(killed).edit;
      await pumpEventQueue();

      final again = await open();

      expect(ready(again).edit, last);
      expect(ready(again).history.canUndo, isFalse);
      await killed.close();
      await again.close();
    });

    test(
      'gets the sound of a track that was muted, and brings it in',
      () async {
        final cubit = await open();
        final edit = ready(cubit).edit;
        final track = edit.tracks.indexWhere((track) => track.name == 'Keys');
        final column = edit.columns.indexWhere(
          (column) => column.roundLength != null && column.cells[track].dry,
          // The first loops are from before it was recorded.
          3,
        );
        final square = (column: column, track: track);

        cubit.tapSquare(square);
        final done = await cubit.stream.firstWhere(
          (state) =>
              state is EditReady &&
              state.pictures.containsKey((track: track, dry: true)),
        );

        done as EditReady;
        expect(done.edit.columns[column].cells[track].on, isTrue);
        expect(done.notice, isNull);
        expect(done.fetch, isNull);
        // It was played, though it was not heard.
        expect(done.isBlank(square), isFalse);
        await cubit.close();
      },
    );
  });
}
