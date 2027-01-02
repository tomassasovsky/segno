import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:companion/takes/cubit/edited_cubit.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:takes_repository/takes_repository.dart';

import '../drawn_files.dart';
import '../scripted_takes.dart';

void main() {
  group(EditedCubit, () {
    late ScriptedTakes takes;
    late WritingEdits edits;

    /// Eight parts, of which the first is one time round of ten seconds.
    final edit = asPlayed(drawnFiles()).cutPart(0);

    /// [edit] with the tracks at [tracks] heard without their pedals.
    TakeEdit withDry(TakeEdit edit, Set<int> tracks) => edit.copyWith(
      columns: [
        for (final column in edit.columns)
          column.copyWith(
            cells: [
              for (final (track, cell) in column.cells.indexed)
                EditCell(
                  on: cell.on,
                  from: cell.from,
                  dry: tracks.contains(track),
                ),
            ],
          ),
      ],
    );

    setUp(() {
      takes = ScriptedTakes()
        ..keep([localTake('a', files: TakeFiles.everyTrack)]);
      edits = WritingEdits(take: drawnFiles())..edit = edit;
    });

    EditedCubit build() => EditedCubit(takes: takes, edits: edits, takeId: 'a');

    blocTest<EditedCubit, EditedState>(
      'has the edit, and shows it',
      build: build,
      act: (_) => pumpEventQueue(),
      verify: (cubit) => expect(cubit.state.shown, edit),
    );

    blocTest<EditedCubit, EditedState>(
      'has none while the tracks are not here',
      setUp: () => takes.keep([localTake('a')]),
      build: build,
      act: (_) => pumpEventQueue(),
      expect: () => const <EditedState>[],
    );

    blocTest<EditedCubit, EditedState>(
      'finds what was changed in Edit, and begins at its start',
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        await cubit.play(from: const Duration(seconds: 30));
        await cubit.stop();
        expect(cubit.state.position, const Duration(seconds: 30));
        edits.edit = edit.cutPart(0);
        await cubit.refresh();
      },
      verify: (cubit) {
        expect(cubit.state.edit, edit.cutPart(0));
        expect(cubit.state.position, Duration.zero);
      },
    );

    blocTest<EditedCubit, EditedState>(
      'says that the edit cannot be read, and goes on without one',
      setUp: () => edits.isUnreadable = true,
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        // It was set aside.
        edits
          ..isUnreadable = false
          ..edit = null;
        await cubit.refresh();
      },
      expect: () => [const EditedState(trouble: EditedTrouble.unread)],
    );

    blocTest<EditedCubit, EditedState>(
      'says so also when it is read again meanwhile',
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        final reading = Completer<void>();
        var isFirst = true;
        edits.onOpen = () async {
          await reading.future;
          if (!isFirst) return;
          isFirst = false;
          // It is set aside then.
          edits.edit = null;
          throw const EditDocumentException('a');
        };
        final first = cubit.refresh();
        final second = cubit.refresh();
        reading.complete();
        await first;
        await second;
      },
      verify: (cubit) =>
          expect(cubit.state, const EditedState(trouble: EditedTrouble.unread)),
    );

    test('draws a track once its file came while another is drawn', () async {
      final drawing = Completer<void>();
      var isHere = false;
      edits =
          WritingEdits(
              take: drawnFiles(),
              pictureOf: (track, {required dry}) => track == 1 && !isHere
                  ? throw const EditSourceException('a')
                  : const EditPicture(framesPerPeak: 1, peaks: [200]),
            )
            ..edit = withDry(edit, {1, 2})
            ..onPicture = () => drawing.future;
      final cubit = build();
      addTearDown(cubit.close);
      await pumpEventQueue();
      isHere = true;
      await cubit.refresh();
      drawing.complete();
      await pumpEventQueue();
      expect(cubit.state.dry.keys, unorderedEquals([1, 2]));
    });

    blocTest<EditedCubit, EditedState>(
      'draws a track also without its effects where it is heard so',
      setUp: () => edits.edit = withDry(edit, {2}),
      build: build,
      act: (_) => pumpEventQueue(),
      verify: (cubit) {
        expect(cubit.state.dry.keys, [2]);
        expect(cubit.state.trouble, isNull);
      },
    );

    test('draws one track at a time, and each only once', () async {
      final drawing = Completer<void>();
      final drawn = <int>[];
      edits =
          WritingEdits(
              take: drawnFiles(),
              pictureOf: (track, {required dry}) {
                drawn.add(track);
                return const EditPicture(framesPerPeak: 1, peaks: [200]);
              },
            )
            ..edit = withDry(edit, {1})
            ..onPicture = () => drawing.future;
      final cubit = build();
      addTearDown(cubit.close);
      await pumpEventQueue();
      edits.edit = withDry(edit, {1, 2});
      unawaited(cubit.refresh());
      await pumpEventQueue();
      expect(drawn, [1]);

      drawing.complete();
      await pumpEventQueue();
      expect(drawn, [1, 2]);
      expect(cubit.state.dry.keys, [1, 2]);
    });

    group('play', () {
      blocTest<EditedCubit, EditedState>(
        'plays the edit in place of the take, and says where it is',
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          await cubit.play(from: const Duration(seconds: 15));
          expect(takes.calls.last, 'pause');
          expect(edits.played.single.from, 1.5);
          edits.heardAt(2.5);
          expect(cubit.state.position, const Duration(seconds: 25));
          expect(cubit.state.isPlaying, isTrue);
          edits.heardAt(null);
        },
        verify: (cubit) {
          expect(cubit.state.isPlaying, isFalse);
          expect(cubit.state.position, Duration.zero);
        },
      );

      blocTest<EditedCubit, EditedState>(
        'does not listen to what Edit plays',
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          edits.heardAt(3);
        },
        verify: (cubit) => expect(cubit.state.position, Duration.zero),
      );

      blocTest<EditedCubit, EditedState>(
        'stops when the tracks are gone',
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          await cubit.play();
          takes.keep([]);
          await pumpEventQueue();
          edits.heardAt(2);
        },
        verify: (cubit) {
          expect(cubit.state, const EditedState());
          expect(edits.stops, 1);
        },
      );

      blocTest<EditedCubit, EditedState>(
        'says that a file is missing',
        setUp: () => edits.isMissingFile = true,
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          await cubit.play();
        },
        verify: (cubit) {
          expect(cubit.state.trouble, EditedTrouble.noFile);
          expect(cubit.state.isPlaying, isFalse);
        },
      );
    });

    blocTest<EditedCubit, EditedState>(
      'stops when the take as it was played is chosen',
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        await cubit.play();
        await cubit.choose(edited: false);
      },
      verify: (cubit) {
        expect(cubit.state.shown, isNull);
        expect(cubit.state.isPlaying, isFalse);
        expect(edits.stops, greaterThan(0));
      },
    );

    group('turn', () {
      blocTest<EditedCubit, EditedState>(
        'is heard as the finger goes, and saved when it is lifted',
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          await cubit.play();
          cubit
            ..turn(1, .5)
            ..turn(1, .25);
          expect(edits.changed.map((it) => it.edit.tracks[1].level), [.5, .25]);
          expect(edits.saved, isEmpty);
          await cubit.release();
        },
        verify: (_) => expect(edits.saved.single, edit.mixTrack(1, level: .25)),
      );

      blocTest<EditedCubit, EditedState>(
        'says that it cannot be saved',
        setUp: () => edits.isFull = true,
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          cubit.turn(1, .5);
          await cubit.release();
        },
        verify: (cubit) => expect(cubit.state.trouble, EditedTrouble.unkept),
      );

      blocTest<EditedCubit, EditedState>(
        'says so no more once a later change is saved',
        setUp: () => edits.isFull = true,
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          cubit.turn(1, .5);
          await cubit.release();
          edits.isFull = false;
          cubit.turn(1, .25);
          await cubit.release();
        },
        verify: (cubit) => expect(cubit.state.trouble, isNull),
      );

      for (final (moment, isDown) in [('before', false), ('during', true)]) {
        blocTest<EditedCubit, EditedState>(
          'stays when the edit was read $moment it',
          build: build,
          act: (cubit) async {
            await pumpEventQueue();
            final reading = Completer<void>();
            edits.onOpen = () => reading.future;
            if (isDown) cubit.turn(1, .5);
            final refresh = cubit.refresh();
            if (!isDown) cubit.turn(1, .5);
            final release = cubit.release();
            reading.complete();
            await release;
            await refresh;
          },
          verify: (cubit) {
            expect(cubit.state.edit, edit.mixTrack(1, level: .5));
            expect(edits.saved, [cubit.state.edit]);
          },
        );

        blocTest<EditedCubit, EditedState>(
          'is put on what was just changed in Edit, when that is read $moment '
          'it',
          build: build,
          act: (cubit) async {
            await pumpEventQueue();
            final reading = Completer<void>();
            edits
              ..edit = edit.cutPart(0)
              ..onOpen = () => reading.future;
            if (isDown) cubit.turn(1, .5);
            final refresh = cubit.refresh();
            if (!isDown) cubit.turn(1, .5);
            final release = cubit.release();
            reading.complete();
            await release;
            await refresh;
          },
          verify: (cubit) {
            expect(cubit.state.edit, edit.cutPart(0).mixTrack(1, level: .5));
            expect(edits.saved, [cubit.state.edit]);
          },
        );
      }

      blocTest<EditedCubit, EditedState>(
        'is saved once, with all levels, when the finger is down again before '
        'the edit is read',
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          final reading = Completer<void>();
          edits.onOpen = () => reading.future;
          final refresh = cubit.refresh();
          cubit.turn(1, .5);
          final first = cubit.release();
          cubit.turn(2, .25);
          reading.complete();
          await first;
          await refresh;
          expect(edits.saved, isEmpty);
          await cubit.release();
        },
        verify: (_) => expect(
          edits.saved.single,
          edit.mixTrack(1, level: .5).mixTrack(2, level: .25),
        ),
      );

      test('is saved when the page closes under the finger', () async {
        final cubit = build();
        await pumpEventQueue();
        cubit.turn(1, .5);
        await cubit.close();
        expect(edits.saved, hasLength(1));
      });
    });
  });
}
