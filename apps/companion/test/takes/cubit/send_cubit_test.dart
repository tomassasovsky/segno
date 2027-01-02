import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:companion/takes/cubit/send_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:screen_client/testing.dart';
import 'package:screen_repository/screen_repository.dart';
import 'package:takes_repository/takes_repository.dart';

import '../drawn_files.dart';
import '../scripted_takes.dart';

void main() {
  group(SendCubit, () {
    late TakesConsole console;
    late ScriptedTakes takes;
    late WritingEdits edits;
    late FakeScreenClient screen;

    setUp(() {
      console = TakesConsole([item('a')]);
      takes = ScriptedTakes()..bytes = 92000000;
      edits = WritingEdits(take: drawnFiles());
      screen = FakeScreenClient();
    });

    Future<SendCubit> open({TakeEdit? edit}) async {
      final cubit = SendCubit(
        takeId: 'a',
        name: 'Paper Lanterns',
        at: null,
        console: console,
        takes: takes,
        edits: edits,
        screen: ScreenRepository(screen: screen),
        edit: edit,
      );
      addTearDown(cubit.close);
      await pumpEventQueue();
      return cubit;
    }

    Future<void> send(SendCubit cubit, [MixdownKind? kind]) async {
      if (kind != null) cubit.choose(kind);
      // It goes on until everything it needs is here.
      unawaited(cubit.send());
      await pumpEventQueue();
    }

    test('writes the mix as it came out, and hands it over', () async {
      takes.keep([
        localTake('a', trim: const TakeStretch(from: 48000, to: 96000)),
      ]);
      final cubit = await open();
      await send(cubit);
      final (:edit, :to, :name, :kind) = edits.written.single;
      expect(edit.tracks.single.lanes.single.files, [
        'master-1.wav',
        'master-2.wav',
      ]);
      expect(edit.length, 48000);
      expect((to, name, kind), ('/send', 'Paper Lanterns', MixdownKind.song));

      edits.writing!.add(const Mixdown(progress: .4));
      await pumpEventQueue();
      expect(cubit.state.step, SendStep.writing);
      expect(cubit.state.progress, .4);

      edits.writing!.add(const Mixdown(progress: 1, files: ['/send/x.wav']));
      await pumpEventQueue();
      expect(takes.shared, ['/send/x.wav']);
      expect(cubit.state.step, SendStep.done);
    });

    test('mixes the tracks when their balance was changed', () async {
      takes.keep([
        localTake(
          'a',
          files: TakeFiles.everyTrack,
          balance: const TakeBalance(tracks: {1: .5}, inputs: {3: 2}),
        ),
      ]);
      await send(await open());
      final EditTrack(:level) = edits.written.single.edit.tracks[1];
      expect(level, .5);
      expect(edits.written.single.edit.tracks.last.level, 2);
    });

    test('writes every track also when nobody changed them', () async {
      takes.keep([localTake('a', files: TakeFiles.everyTrack)]);
      await send(await open(), MixdownKind.everyTrack);
      expect(edits.written.single.kind, MixdownKind.everyTrack);
      expect(edits.written.single.edit.tracks, hasLength(8));
    });

    group('an edit', () {
      final edit = asPlayed(drawnFiles()).cutPart(0);

      test('is written as it is, whatever was changed in Takes', () async {
        takes.keep([
          localTake(
            'a',
            files: TakeFiles.everyTrack,
            trim: const TakeStretch(from: 0, to: 48000),
          ),
        ]);
        final cubit = await open(edit: edit);
        await send(cubit);
        expect(edits.written.single.edit, edit);
        await send(cubit, MixdownKind.everyTrack);
        expect(edits.written, hasLength(1));
      });

      for (final kind in MixdownKind.values) {
        test('without a track that is heard is not written as ${kind.name}, '
            'and it says so', () async {
          var muted = edit;
          for (var track = 0; track < edit.tracks.length; track++) {
            muted = muted.mixTrack(track, muted: true);
          }
          final cubit = await open(edit: muted);
          await send(cubit, kind);
          expect(edits.written, isEmpty);
          expect(cubit.state.trouble, SendTrouble.silent);
          expect(cubit.state.isBusy, isFalse);
        });
      }
    });

    group('an edit with changed pedals', () {
      const chains = {
        'track:1': [EditPedal('delay', on: false)],
      };
      final edit = asPlayed(drawnFiles()).setPedals(1, chains);

      TakeBoard boardWith(RemadeNames? sound) => TakeBoard(
        board: const BoardInfo(sound: BoardSound(changed: false), runs: []),
        knobs: const KnobsInfo({}),
        sound: sound,
      );

      setUp(() {
        takes
          ..keep([localTake('a', files: TakeFiles.everyTrack)])
          ..board = boardWith(const RemadeNames(played: 'new', unmuted: 'un'));
      });

      SendCubit build({TakeEdit? of}) => SendCubit(
        takeId: 'a',
        name: 'Paper Lanterns',
        at: null,
        console: console,
        takes: takes,
        edits: edits,
        screen: ScreenRepository(screen: screen),
        edit: of ?? edit,
      );

      const writing = SendState(step: SendStep.writing, isThere: true);
      SendState failed(SendTrouble trouble) =>
          SendState(trouble: trouble, isThere: true);

      blocTest<SendCubit, SendState>(
        'gets the sound that is not here first, and says how far all of it is',
        build: build,
        act: (cubit) async {
          await send(cubit);
          expect(edits.written, isEmpty);
          takes.fetches.single
            ..at(RemadeStep.recording, total: 2)
            ..at(RemadeStep.coming, here: 1, total: 2)
            ..at(RemadeStep.whole, here: 2, total: 2);
          await pumpEventQueue();
          edits.writing!.add(const Mixdown(progress: .5));
          await pumpEventQueue();
        },
        expect: () => const [
          writing,
          SendState(step: SendStep.writing, isThere: true, isWaiting: true),
          SendState(step: SendStep.writing, isThere: true, progress: .25),
          SendState(step: SendStep.writing, isThere: true, progress: .5),
          SendState(step: SendStep.writing, isThere: true, progress: .75),
        ],
        verify: (_) {
          expect(takes.calls, contains('changePedals track:1'));
          final fetch = takes.fetches.single;
          expect((fetch.track, fetch.name), ('track:1', 'new'));
          final written = edits.written.single.edit;
          expect(written.tracks[1].pedals?.sound?.played, 'new');
        },
      );

      blocTest<SendCubit, SendState>(
        'needs nothing for a track that nobody hears',
        build: () => build(of: edit.mixTrack(1, muted: true)),
        act: send,
        expect: () => const [writing],
        verify: (_) {
          expect(takes.fetches, isEmpty);
          expect(edits.written, hasLength(1));
        },
      );

      blocTest<SendCubit, SendState>(
        'needs nothing when it sounds as it was played',
        setUp: () => takes.board = boardWith(null),
        build: build,
        act: send,
        expect: () => const [writing],
        verify: (_) {
          expect(takes.fetches, isEmpty);
          expect(edits.written.single.edit.tracks[1].pedals, isNull);
        },
      );

      for (final (step, trouble) in [
        (RemadeStep.notConnected, SendTrouble.pedalsNeedConsole),
        (RemadeStep.failed, SendTrouble.pedalsFailed),
        (RemadeStep.unknown, SendTrouble.pedalsFailed),
        (RemadeStep.noRoomOnConsole, SendTrouble.pedalsConsoleSpace),
        (RemadeStep.noRoomHere, SendTrouble.noRoom),
      ]) {
        blocTest<SendCubit, SendState>(
          'is not sent when its sound ends as ${step.name}',
          build: build,
          act: (cubit) async {
            await send(cubit);
            takes.fetches.single.at(step);
            await pumpEventQueue();
          },
          expect: () => [writing, failed(trouble)],
          verify: (_) => expect(edits.written, isEmpty),
        );
      }

      for (final (why, change, trouble) in [
        (
          'there is no console',
          () => console.access = null,
          SendTrouble.pedalsNeedConsole,
        ),
        (
          'the console does not answer',
          () => takes.board = null,
          SendTrouble.pedalsNeedConsole,
        ),
        (
          'the console refuses the pedals',
          () => takes.isRefused = true,
          SendTrouble.pedalsFailed,
        ),
      ]) {
        blocTest<SendCubit, SendState>(
          'is not sent when $why',
          setUp: change,
          build: build,
          act: send,
          expect: () => [writing, failed(trouble)],
          verify: (_) => expect(edits.written, isEmpty),
        );
      }

      blocTest<SendCubit, SendState>(
        'is not sent when a sound went away before it was written',
        setUp: () => takes.board = boardWith(null),
        build: build,
        act: (cubit) async {
          await send(cubit);
          edits.writing!.addError(const MissingSoundException([]));
          await pumpEventQueue();
        },
        expect: () => [writing, failed(SendTrouble.pedalsFailed)],
      );

      test('stops the sound when the player changes their mind', () async {
        final cubit = build();
        await pumpEventQueue();
        var isOver = false;
        unawaited(cubit.send().then((_) => isOver = true));
        await pumpEventQueue();
        await cubit.close();
        await pumpEventQueue();
        expect(takes.fetches.single.isStopped, isTrue);
        expect(isOver, isTrue);
        expect(edits.written, isEmpty);
      });
    });

    test(
      'knows whether the console is there, and keeps what it said',
      () async {
        takes
          ..keep([localTake('a')])
          ..noMenu = const ShareException();
        final cubit = await open();
        expect(cubit.state.isThere, isTrue);
        await send(cubit);
        edits.writing!.add(const Mixdown(progress: 1, files: ['/x.wav']));
        await pumpEventQueue();
        console.link(ConsoleLinkStatus.lost);
        await pumpEventQueue();
        expect(cubit.state.isThere, isFalse);
        expect(cubit.state.trouble, SendTrouble.noMenu);
      },
    );

    group('a take that is only on the console', () {
      test('comes first, and is sent then', () async {
        final cubit = await open();
        expect(cubit.state.bytes, 92000000);
        await send(cubit);
        expect(takes.calls, ['get a mix Paper Lanterns']);
        expect(cubit.state.step, SendStep.fetching);

        takes
          ..come(comingTake('a'))
          ..keep([localTake('a')])
          ..come(null);
        await pumpEventQueue();
        expect(cubit.state.step, SendStep.writing);
        expect(edits.written, hasLength(1));
      });

      for (final (why, download) in [
        ('it does not fit', comingTake('a', halt: DownloadHalt.space)),
        ('the console deleted it', comingTake('a', halt: DownloadHalt.gone)),
        ('another one comes instead', comingTake('b')),
      ]) {
        test('is not waited for any more when $why', () async {
          final cubit = await open();
          await send(cubit);
          takes.come(comingTake('a'));
          await pumpEventQueue();
          takes.come(download);
          await pumpEventQueue();
          expect(cubit.state.step, SendStep.choosing);
        });
      }

      test('does not come when the player changes their mind', () async {
        final cubit = await open();
        await send(cubit);
        takes.come(comingTake('a'));
        await pumpEventQueue();
        await cubit.close();
        expect(takes.calls.last, 'stopDownload');
      });
    });

    group('says why it was not sent', () {
      setUp(() => takes.keep([localTake('a')]));

      test('when the files cannot be read', () async {
        edits = WritingEdits();
        final cubit = await open();
        await send(cubit);
        expect(cubit.state.trouble, SendTrouble.unreadable);
        expect(cubit.state.isBusy, isFalse);
      });

      for (final (error, trouble) in [
        (const MixdownException('/x.wav'), SendTrouble.noRoom),
        (const EditSourceException('a'), SendTrouble.unreadable),
      ]) {
        test('when writing fails with ${error.runtimeType}', () async {
          final cubit = await open();
          await send(cubit);
          edits.writing!.addError(error);
          await pumpEventQueue();
          expect(cubit.state.trouble, trouble);
        });
      }

      test('when the share menu does not open, and tries again', () async {
        takes.noMenu = const ShareException();
        final cubit = await open();
        await send(cubit);
        edits.writing!.add(const Mixdown(progress: 1, files: ['/x.wav']));
        await pumpEventQueue();
        expect(cubit.state.trouble, SendTrouble.noMenu);

        await send(cubit);
        expect(cubit.state.trouble, isNull);
        expect(edits.written, hasLength(2));
      });
    });

    test('gives up what is half written when it closes, and lets the screen '
        'go', () async {
      takes.keep([localTake('a')]);
      final cubit = await open();
      await send(cubit);
      expect(screen.calls, [true]);
      await cubit.close();
      expect(edits.isLeft, isTrue);
      expect(screen.calls, [true, false]);
    });

    test('does not start twice, nor change while it is under way', () async {
      takes.keep([localTake('a', files: TakeFiles.everyTrack)]);
      final cubit = await open();
      await send(cubit);
      await send(cubit, MixdownKind.everyTrack);
      expect(edits.written, hasLength(1));
      expect(cubit.state.kind, MixdownKind.song);
    });
  });
}
