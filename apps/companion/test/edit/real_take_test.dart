import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:companion/edit/checks/edit_checks.dart';
import 'package:companion/edit/edit.dart';
import 'package:companion/edit/pedals/track_boards.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:console_repository/console_repository.dart';
import 'package:document_store_client/testing.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:share_client/testing.dart';
import 'package:take_player_client/testing.dart';
import 'package:takes_repository/takes_repository.dart';
import 'package:wav_codec/wav_codec.dart';

class _MockConsoleRepository extends Mock implements ConsoleRepository;

/// What [player] has to play while [cubit] plays [edit] to its end: the voices
/// that it is given, added up with their levels and at their places.
Future<List<double>> _playedBy(
  FakeTakePlayer player,
  EditCubit cubit,
  TakeEdit edit,
) async {
  final rate = edit.sampleRate;
  int frameOf(Duration time) =>
      (time.inMicroseconds * rate / Duration.microsecondsPerSecond).round();
  await cubit.play(from: 0);
  // It forgets its voices at the end.
  for (var frame = 0; frame < edit.length - 200; frame += rate ~/ 10) {
    player.moveTo(
      Duration(microseconds: frame * Duration.microsecondsPerSecond ~/ rate),
    );
  }
  final played = List<double>.filled(edit.length * 2, 0);
  final files = <String, WavData>{};
  for (final (:source, :plan) in player.voices) {
    final WavData(:samples, :channels) = files[source.path] ??=
        WavCodec.decodeFloat32(File(source.path).readAsBytesSync());
    final far = math.cos(plan.pan.abs() * math.pi / 2);
    final run = EditRun(
      at: frameOf(plan.at),
      from: frameOf(plan.from),
      length: frameOf(plan.length),
      levels: [
        for (final level in plan.levels)
          (at: frameOf(level.at), gain: level.gain),
      ],
    );
    for (var frame = 0; frame < run.length; frame++) {
      final gain = run.gainAt(frame);
      // The voice that starts the clock is silent.
      if (gain == 0) continue;
      final from = (run.from + frame) * channels;
      final at = (run.at + frame) * 2;
      played[at] += samples[from] * gain * (plan.pan > 0 ? far : 1);
      played[at + 1] +=
          samples[from + channels - 1] * gain * (plan.pan < 0 ? far : 1);
    }
  }
  return played;
}

/// The editor over a take of the pretend console, with its files on the disk
/// and only the player pretended.
void main() {
  group(EditCubit, () {
    /// Keys, which are muted in the sixth loop.
    const takeId = '5e60a7e0000000000000000000000003';
    const access = ConsoleAccess(
      address: ConsoleAddress.pretend,
      consoleId: 'pretend',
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
      when(() => console.state).thenReturn(const ConsoleState());
      when(() => console.states).thenAnswer((_) => const Stream.empty());
      when(() => console.watchValue<ShelfInfo>(StateKeys.shelf))
          .thenAnswer((_) => const Stream.empty());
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
        language: 'en',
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

    test('moving the bar lines changes nothing in what is written, and what is '
        'written is what played', () async {
      final cubit = await open();
      final edits = EditRepository(documents: documents, player: player);
      cubit
        ..change(
          (edit) => edit
              .fade((column: 1, track: 0), EditScope.here, EditFade.fadeOut)
              .mixTrack(0, late: 500, pan: -.4)
              .mixTrack(1, level: .5, pan: .7)
              .playPartTwice(1),
        )
        ..change(fadeEnd);
      final edit = ready(cubit).edit;

      Future<String> write(TakeEdit edit, String name) async =>
          (await edits
                  .render(
                    edit,
                    to: folder.path,
                    name: name,
                    kind: MixdownKind.song,
                  )
                  .last)
              .files
              .single;
      final written = File(await write(edit, 'Song')).readAsBytesSync();
      final reread = edit.readAs(bars: 7, beats: 5);
      expect(reread.bpm, isNot(edit.bpm));
      expect(File(await write(reread, 'Again')).readAsBytesSync(), written);

      final played = await _playedBy(player, cubit, edit);
      final data = ByteData.sublistView(written);
      expect(written.length, 44 + played.length * 3);
      var worst = 0.0;
      for (final (index, sample) in played.indexed) {
        final at = 44 + index * 3;
        final heard =
            (written[at] | written[at + 1] << 8 | data.getInt8(at + 2) << 16) /
            (1 << 23);
        worst = math.max(worst, (heard - sample).abs());
      }
      // The last bit of 16.
      expect(worst, lessThan(1 / (1 << 15)));
      expect(played.fold<double>(0, math.max), greaterThan(.01));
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

    test('hears changed pedals in what comes from the console', () async {
      when(() => console.state)
          .thenReturn(const ConsoleState(link: ConsoleLinkStatus.online));
      final cubit = await open();
      if (!ready(cubit).pedals.isConnected) {
        await cubit.stream.firstWhere(
          (state) => (state as EditReady).pedals.isConnected,
        );
      }
      final edit = ready(cubit).edit;
      final known = ready(cubit).pedals.known;
      final track = edit.tracks.indexWhere(
        (track) =>
            known.chainsOf(track)?.values.any((it) => it.isNotEmpty) ?? false,
      );
      final slot = known
          .chainsOf(edit.tracks[track])!
          .values
          .expand((pedals) => pedals)
          .first
          .slot;
      cubit.removePedal(track, slot);
      await cubit.stream.firstWhere(
        (state) =>
            (state as EditReady).edit.tracks[track].pedals?.sound != null &&
            state.pedals.coming.isNotEmpty,
      );
      final done = await cubit.stream.firstWhere(
        (state) => (state as EditReady).pedals.coming.isEmpty,
      );

      final changed = (done as EditReady).edit;
      final edits = EditRepository(documents: documents, player: player);
      expect(await edits.missingSounds(changed), isEmpty);
      final heard = await edits.picture(changed, track: track);
      expect(heard.peaks, isNotEmpty);
      expect(
        heard.peaks,
        isNot((await edits.picture(edit, track: track)).peaks),
      );
      await cubit.close();
    });
  });
}
