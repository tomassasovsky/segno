import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:companion/edit/edit.dart';
import 'package:companion/edit/pedals/track_boards.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:takes_repository/takes_repository.dart';

import '../../playing/scripted_console.dart';
import '../../takes/drawn_files.dart' show drawnFiles;
import '../drawn_edit.dart';
import '../drawn_pedals.dart';
import '../scripted_edits.dart';

class _MockConsoleRepository extends Mock implements ConsoleRepository;

void main() {
  group(EditCubit, () {
    late ScriptedEdits edits;
    late ScriptedTakes takes;
    late ConsoleRepository console;

    setUp(() {
      edits = ScriptedEdits(edit: drawnEdit(), pictureOf: drawnPicture);
      takes = ScriptedTakes([drawnTake()]);
      console = _MockConsoleRepository();
      when(() => console.state).thenReturn(const ConsoleState());
      when(() => console.states).thenAnswer((_) => const Stream.empty());
      when(() => console.watchValue<ShelfInfo>(StateKeys.shelf))
          .thenAnswer((_) => const Stream.empty());
      when(() => console.access).thenReturn(
        const ConsoleAccess(
          address: ConsoleAddress.pretend,
          consoleId: 'pretend',
          token: 'token',
        ),
      );
    });

    EditCubit build() => EditCubit(
      takeId: 'take-1',
      takes: takes,
      edits: edits,
      console: console,
      language: 'en',
    );

    EditReady ready(EditCubit cubit) => cubit.state as EditReady;

    EditCell cellOf(EditCubit cubit, EditSquare square) =>
        ready(cubit).edit.columns[square.column].cells[square.track];

    /// Opens the take and waits for all of its pictures.
    Future<void> open(EditCubit cubit) async {
      await cubit.open();
      await pumpEventQueue();
    }

    group('open', () {
      blocTest<EditCubit, EditState>(
        'has the player to itself, and shows the saved edit and the pictures',
        build: build,
        act: open,
        verify: (cubit) {
          expect(takes.pauses, 1);
          expect(ready(cubit).name, 'Paper Lanterns');
          expect(ready(cubit).edit, drawnEdit());
          expect(ready(cubit).pictures.keys, [
            for (var track = 0; track < 8; track++) (track: track, dry: false),
          ]);
        },
      );

      blocTest<EditCubit, EditState>(
        'says so when only the mix is here, and opens it once every track is',
        setUp: () => takes = ScriptedTakes([drawnTake(files: TakeFiles.mix)]),
        build: build,
        act: (cubit) async {
          await open(cubit);
          expect(cubit.state, const EditUnavailable(EditHindrance.notHere));
          takes.have([drawnTake()]);
          await pumpEventQueue();
        },
        verify: (cubit) => expect(cubit.state, isA<EditReady>()),
      );

      blocTest<EditCubit, EditState>(
        'says so when the files do not tell what the take is',
        setUp: () => edits.edit = null,
        build: build,
        act: open,
        expect: () => [const EditUnavailable(EditHindrance.broken)],
      );

      blocTest<EditCubit, EditState>(
        'says so when neither the saved edit nor the files can be read',
        setUp: () => edits.isUnreadable = true,
        build: build,
        act: open,
        expect: () => [const EditUnavailable(EditHindrance.broken)],
      );

      blocTest<EditCubit, EditState>(
        'opens without the pictures and the sound of a file that is missing',
        setUp: () => edits = ScriptedEdits(
          edit: drawnEdit(),
          pictureOf: (_, {required dry}) =>
              throw const EditSourceException('take-1'),
        )..isMissingFile = true,
        build: build,
        act: open,
        verify: (cubit) {
          expect(ready(cubit).notice, isNull);
          expect(ready(cubit).pictures, hasLength(8));
          // Nobody knows whether something was played there.
          expect(ready(cubit).isBlank((column: 1, track: drums)), isFalse);
          expect(takes.lacking, isEmpty);
        },
      );

      group('when a file is not whole', () {
        void tell({StemsStatus? stems, bool isOnline = true}) {
          when(() => console.state).thenReturn(
            ConsoleState(
              link: isOnline
                  ? ConsoleLinkStatus.online
                  : ConsoleLinkStatus.lost,
            ),
          );
          when(() => console.value<TakesInfo>(StateKeys.takes)).thenReturn(
            TakesInfo([
              if (stems != null)
                TakeItem(
                  id: 'take-1',
                  name: 'Paper Lanterns',
                  seconds: 130,
                  stems: stems,
                  bytes: 1,
                ),
            ]),
          );
        }

        setUp(() => takes.areWhole = false);

        blocTest<EditCubit, EditState>(
          'lets Takes get the tracks again, and opens it once they are here',
          setUp: () => tell(stems: StemsStatus.ready),
          build: build,
          act: (cubit) async {
            await open(cubit);
            expect(takes.lacking, ['take-1']);
            expect(cubit.state, const EditUnavailable(EditHindrance.notHere));
            takes
              ..areWhole = true
              ..have([drawnTake()]);
            await pumpEventQueue();
          },
          verify: (cubit) => expect(cubit.state, isA<EditReady>()),
        );

        blocTest<EditCubit, EditState>(
          'opens the saved edit all the same while the console is away',
          setUp: () {
            tell(stems: StemsStatus.ready, isOnline: false);
            edits.isMissingFile = true;
          },
          build: build,
          act: open,
          verify: (cubit) {
            expect(cubit.state, isA<EditReady>());
            expect(takes.lacking, isEmpty);
          },
        );

        blocTest<EditCubit, EditState>(
          'begins no edit without a track that may come again',
          setUp: () {
            tell(stems: StemsStatus.ready, isOnline: false);
            edits = ScriptedEdits(take: drawnFiles());
          },
          build: build,
          act: open,
          expect: () => [const EditUnavailable(EditHindrance.broken)],
        );

        blocTest<EditCubit, EditState>(
          'begins with what is left of a take that is only here',
          setUp: () {
            tell();
            edits = ScriptedEdits(take: drawnFiles());
          },
          build: build,
          act: open,
          verify: (cubit) {
            expect(cubit.state, isA<EditReady>());
            expect(takes.lacking, isEmpty);
          },
        );
      });

      blocTest<EditCubit, EditState>(
        'keeps the tracks when all of them are whole and the player fails',
        setUp: () {
          edits.isMissingFile = true;
          when(() => console.state)
              .thenReturn(const ConsoleState(link: ConsoleLinkStatus.online));
          when(() => console.value<TakesInfo>(StateKeys.takes)).thenReturn(
            const TakesInfo([
              TakeItem(
                id: 'take-1',
                name: 'Paper Lanterns',
                seconds: 130,
                stems: StemsStatus.ready,
                bytes: 1,
              ),
            ]),
          );
        },
        build: build,
        act: open,
        verify: (cubit) {
          expect(cubit.state, isA<EditReady>());
          expect(takes.lacking, isEmpty);
        },
      );
    });

    group('change', () {
      const square = (column: 1, track: drums);
      TakeEdit silence(TakeEdit edit) => edit.takeOut(square, EditScope.here);

      blocTest<EditCubit, EditState>(
        'is one step that is saved and that can be taken back and made again',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit.change(silence);
          expect(cellOf(cubit, square).on, isFalse);
          cubit.undo();
          expect(cellOf(cubit, square).on, isTrue);
          cubit.redo();
          expect(cellOf(cubit, square).on, isFalse);
        },
        verify: (_) => expect(edits.saved, [
          silence(drawnEdit()),
          drawnEdit(),
          silence(drawnEdit()),
        ]),
      );

      blocTest<EditCubit, EditState>(
        'is no step when it changes nothing',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit.change((edit) => edit);
        },
        verify: (cubit) {
          expect(ready(cubit).history.canUndo, isFalse);
          expect(edits.saved, isEmpty);
        },
      );

      blocTest<EditCubit, EditState>(
        'is heard at once while it plays, and only then',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit.change(silence);
          expect(edits.changed, isEmpty);
          await cubit.play(from: 0);
          cubit.undo();
        },
        verify: (_) => expect(edits.changed.single.edit, drawnEdit()),
      );

      blocTest<EditCubit, EditState>(
        'says so when it cannot be saved, and stays',
        build: build,
        act: (cubit) async {
          await open(cubit);
          edits.isFull = true;
          cubit.change(silence);
          await pumpEventQueue();
        },
        verify: (cubit) {
          expect(ready(cubit).notice?.kind, EditNoticeKind.unkept);
          expect(cellOf(cubit, square).on, isFalse);
        },
      );
    });

    group('turn', () {
      const square = (column: 1, track: drums);
      TakeEdit quieter(TakeEdit edit) =>
          edit.setGain(square, EditScope.here, edit.gainOf(square) / 2);

      blocTest<EditCubit, EditState>(
        'is heard as the finger goes, and is one step when it is lifted',
        build: build,
        act: (cubit) async {
          await open(cubit);
          await cubit.play(from: 0);
          cubit
            ..turn(quieter)
            ..turn(quieter);
          expect(edits.saved, isEmpty);
          expect(ready(cubit).edit.gainOf(square), .25);
          cubit.release();
        },
        verify: (cubit) {
          expect(edits.saved.single.gainOf(square), .25);
          expect(ready(cubit).history.undo().edit, drawnEdit());
          expect(edits.changed.first.edit.gainOf(square), .5);
        },
      );

      test('is kept when the page closes under the finger', () async {
        final cubit = build();
        await open(cubit);
        cubit.turn(quieter);

        await cubit.close();

        expect(edits.saved.single.gainOf(square), .5);
        expect(edits.stops, 1);
      });
    });

    group('tapSquare', () {
      blocTest<EditCubit, EditState>(
        'picks it, and lets go of it the second time',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit.tapSquare((column: 1, track: drums));
          expect(
            ready(cubit).pick,
            const SquarePick((column: 1, track: drums)),
          );
          cubit.tapSquare((column: 1, track: drums));
        },
        verify: (cubit) {
          expect(ready(cubit).pick, isNull);
          expect(edits.saved, isEmpty);
        },
      );

      blocTest<EditCubit, EditState>(
        'brings an empty one in, only there',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit.tapSquare((column: 9, track: drums));
        },
        verify: (cubit) {
          expect(cellOf(cubit, (column: 9, track: drums)).on, isTrue);
          expect(cellOf(cubit, (column: 12, track: drums)).on, isFalse);
          expect(edits.saved, hasLength(1));
        },
      );

      blocTest<EditCubit, EditState>(
        'says that nothing was played there, and changes nothing',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit
            ..tapSquare((column: 1, track: drums))
            ..tapSquare((column: 0, track: voice));
        },
        verify: (cubit) {
          final EditReady(:notice, :pick, :edit) = ready(cubit);
          expect(notice?.kind, EditNoticeKind.nothingHere);
          expect(notice?.track, 'Voice');
          expect(pick, isNull);
          expect(edit, drawnEdit());
          expect(edits.saved, isEmpty);
        },
      );

      blocTest<EditCubit, EditState>(
        'says that a track was not played at all',
        setUp: () => edits = ScriptedEdits(
          edit: drawnEdit(),
          pictureOf: (_, {required dry}) =>
              const EditPicture(framesPerPeak: 1000, peaks: [0, 1]),
        ),
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit.tapSquare((column: 0, track: lead));
        },
        verify: (cubit) =>
            expect(ready(cubit).notice?.kind, EditNoticeKind.nothingPlayed),
      );

      blocTest<EditCubit, EditState>(
        'goes as far as before along a track, and only here on another',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit
            ..tapSquare((column: 1, track: drums))
            ..setScope(EditScope.everywhere)
            ..tapSquare((column: 2, track: drums));
          expect(ready(cubit).scope, EditScope.everywhere);
          cubit.tapSquare((column: 2, track: guitar));
        },
        verify: (cubit) => expect(ready(cubit).scope, EditScope.here),
      );
    });

    group('look', () {
      blocTest<EditCubit, EditState>(
        'shows what is to check, and goes back to where the player was',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit
            ..tapSquare((column: 1, track: drums))
            ..setScope(EditScope.everywhere)
            ..tapBar(2)
            ..look();
          expect(ready(cubit).pick, isNull);
          cubit.look();
        },
        verify: (cubit) {
          expect(
            ready(cubit).pick,
            const SquarePick((column: 1, track: drums), bar: 2),
          );
          expect(ready(cubit).scope, EditScope.everywhere);
        },
      );

      blocTest<EditCubit, EditState>(
        'comes from the mix and goes back to it',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit
            ..show(EditLayout.mix)
            ..look();
          expect(ready(cubit).layout, EditLayout.loops);
          cubit.look();
        },
        verify: (cubit) => expect(ready(cubit).layout, EditLayout.mix),
      );

      blocTest<EditCubit, EditState>(
        'finds a part again that moved, and not one that is gone',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit
            ..tapPart(1)
            ..look()
            ..change((edit) => edit.movePart(1, later: true))
            ..look();
          expect(ready(cubit).pick, const PartPick(3));
          cubit
            ..look()
            ..change((edit) => edit.cutPart(3))
            ..look();
        },
        verify: (cubit) => expect(ready(cubit).pick, isNull),
      );

      blocTest<EditCubit, EditState>(
        'has nowhere to go back to after the player let go',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit
            ..tapTrack(bass)
            ..look()
            ..tapTrack(keys)
            ..letGo()
            ..look();
        },
        verify: (cubit) => expect(ready(cubit).pick, isNull),
      );
    });

    group('tapBeat', () {
      blocTest<EditCubit, EditState>(
        'reads the loops as the player taps',
        build: () {
          final scripted = ScriptedConsole();
          console = scripted;
          return build();
        },
        act: (cubit) async {
          await open(cubit);
          final clock = (console as ScriptedConsole).clock;
          // 48 BPM: a time round of ten seconds has two bars then.
          for (var tap = 0; tap < 4; tap++) {
            clock.now = tap * 1250000;
            cubit.tapBeat();
          }
        },
        verify: (cubit) {
          expect(edits.saved, hasLength(1));
          expect(ready(cubit).edit.bars, 2);
          expect(ready(cubit).edit.bpm, 48);
        },
      );
    });

    group('playWithClick', () {
      blocTest<EditCubit, EditState>(
        'plays one time round over and over with a click, also after a change',
        build: build,
        act: (cubit) async {
          await open(cubit);
          await cubit.playWithClick(3);
          cubit.change((edit) => edit.readAs(bars: 2));
        },
        verify: (cubit) {
          const loop = EditLoop(from: 3, to: 4);
          final (edit: _, :from, loop: played, :click) = edits.played.single;
          expect((from, played, click), (3, loop, true));
          expect(edits.changed.single.loop, loop);
          expect(edits.changed.single.click, isTrue);
        },
      );

      blocTest<EditCubit, EditState>(
        'has no click any more once it was stopped',
        build: build,
        act: (cubit) async {
          await open(cubit);
          await cubit.playWithClick(3);
          await cubit.stop();
          expect(ready(cubit).clicked, isNull);
          await cubit.play(from: 0);
        },
        verify: (cubit) {
          expect(edits.played.last.click, isFalse);
          expect(edits.played.last.loop, isNull);
        },
      );

      blocTest<EditCubit, EditState>(
        'has no click any more when it is stopped before the files are open',
        build: build,
        act: (cubit) async {
          await open(cubit);
          edits.opening = Completer<void>().future;
          unawaited(cubit.playWithClick(3));
          await cubit.stop();
        },
        verify: (cubit) => expect(ready(cubit).clicked, isNull),
      );

      blocTest<EditCubit, EditState>(
        'says so when a file is missing',
        setUp: () => edits.isMissingFile = true,
        build: build,
        act: (cubit) async {
          await open(cubit);
          await cubit.playWithClick(3);
        },
        verify: (cubit) {
          expect(ready(cubit).notice?.kind, EditNoticeKind.noFile);
          expect(ready(cubit).clicked, isNull);
          expect(ready(cubit).isPlaying, isFalse);
        },
      );
    });

    group('one that was muted', () {
      const square = (column: 5, track: keys);

      blocTest<EditCubit, EditState>(
        'comes in once its sound is here',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit.tapSquare(square);
          await pumpEventQueue();
          expect(takes.asked, [keys]);
          expect(ready(cubit).fetch, const DryFetch(track: keys));
          expect(cellOf(cubit, square).on, isFalse);
          takes
            ..have([
              drawnTake(dry: {keys}),
            ])
            ..downloads(null);
          await pumpEventQueue();
        },
        verify: (cubit) {
          expect(cellOf(cubit, square).on, isTrue);
          expect(ready(cubit).fetch, isNull);
          expect(ready(cubit).notice, isNull);
          expect(ready(cubit).pictures, contains((track: keys, dry: true)));
          expect(edits.saved, hasLength(1));
        },
      );

      blocTest<EditCubit, EditState>(
        'comes in at once when its sound is here',
        setUp: () => takes = ScriptedTakes([
          drawnTake(dry: {keys}),
        ]),
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit.tapSquare(square);
        },
        verify: (cubit) {
          expect(cellOf(cubit, square).on, isTrue);
          expect(takes.asked, isEmpty);
        },
      );

      blocTest<EditCubit, EditState>(
        'waits while the console records',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit.tapSquare(square);
          await pumpEventQueue();
          takes.downloads(
            const TakeDownload(
              takeId: 'take-1',
              files: null,
              bytes: 0,
              total: 100,
              halt: DownloadHalt.recording,
            ),
          );
        },
        verify: (cubit) => expect(
          ready(cubit).fetch,
          const DryFetch(track: keys, halt: DownloadHalt.recording),
        ),
      );

      for (final (halt, kind) in [
        (DownloadHalt.gone, EditNoticeKind.dryGone),
        (DownloadHalt.space, EditNoticeKind.drySpace),
      ]) {
        blocTest<EditCubit, EditState>(
          'stays out when the download ends for $halt',
          build: build,
          act: (cubit) async {
            await open(cubit);
            cubit.tapSquare(square);
            await pumpEventQueue();
            takes.downloads(
              TakeDownload(
                takeId: 'take-1',
                files: null,
                bytes: 0,
                total: 100,
                halt: halt,
              ),
            );
          },
          verify: (cubit) {
            expect(ready(cubit).notice?.kind, kind);
            expect(ready(cubit).notice?.track, 'Keys');
            expect(ready(cubit).fetch, isNull);
            expect(cellOf(cubit, square).on, isFalse);
            expect(takes.stops, 1);
          },
        );
      }

      blocTest<EditCubit, EditState>(
        'stays out when the download brings nothing',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit.tapSquare(square);
          await pumpEventQueue();
          takes.downloads(null);
        },
        verify: (cubit) =>
            expect(ready(cubit).notice?.kind, EditNoticeKind.dryGone),
      );

      blocTest<EditCubit, EditState>(
        'needs the console',
        setUp: () => when(() => console.access).thenReturn(null),
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit.tapSquare(square);
        },
        verify: (cubit) {
          expect(ready(cubit).notice?.kind, EditNoticeKind.dryNeedsConsole);
          expect(takes.asked, isEmpty);
        },
      );

      blocTest<EditCubit, EditState>(
        'does not take the place of another download',
        setUp: () => takes.downloads(
          const TakeDownload(
            takeId: 'take-2',
            files: TakeFiles.mix,
            bytes: 1,
            total: 100,
          ),
        ),
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit.tapSquare(square);
        },
        verify: (cubit) {
          expect(ready(cubit).notice?.kind, EditNoticeKind.dryBusy);
          expect(takes.asked, isEmpty);
        },
      );

      for (final halt in [DownloadHalt.gone, DownloadHalt.space]) {
        blocTest<EditCubit, EditState>(
          'takes the place of a download that ended for $halt',
          setUp: () => takes.downloads(
            TakeDownload(
              takeId: 'take-2',
              files: TakeFiles.mix,
              bytes: 1,
              total: 100,
              halt: halt,
            ),
          ),
          build: build,
          act: (cubit) async {
            await open(cubit);
            cubit.tapSquare(square);
          },
          verify: (cubit) {
            expect(ready(cubit).notice, isNull);
            expect(takes.asked, [keys]);
          },
        );
      }

      blocTest<EditCubit, EditState>(
        'does not take the place of another that waits',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit
            ..tapSquare(square)
            ..tapSquare((column: 6, track: keys));
          expect(ready(cubit).notice?.kind, EditNoticeKind.dryBusy);
          expect(takes.asked, [keys]);
          takes
            ..have([
              drawnTake(dry: {keys}),
            ])
            ..downloads(null);
          await pumpEventQueue();
        },
        verify: (cubit) {
          expect(cellOf(cubit, square).on, isTrue);
          expect(cellOf(cubit, (column: 6, track: keys)).on, isFalse);
        },
      );
    });

    group('tapBar', () {
      blocTest<EditCubit, EditState>(
        'picks a bar of the square, and lets go of the bar alone',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit
            ..tapSquare((column: 1, track: drums))
            ..tapBar(2);
          expect(
            ready(cubit).pick,
            const SquarePick((column: 1, track: drums), bar: 2),
          );
          cubit.tapBar(2);
        },
        verify: (cubit) => expect(
          ready(cubit).pick,
          const SquarePick((column: 1, track: drums)),
        ),
      );

      blocTest<EditCubit, EditState>(
        'does not outlive the sound of the square',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit
            ..tapSquare((column: 1, track: drums))
            ..tapBar(2)
            ..change(
              (edit) => edit.takeOut((column: 1, track: drums), EditScope.here),
            );
        },
        verify: (cubit) => expect(
          ready(cubit).pick,
          const SquarePick((column: 1, track: drums)),
        ),
      );
    });

    blocTest<EditCubit, EditState>(
      'lets go of what an undo takes away',
      build: build,
      act: (cubit) async {
        await open(cubit);
        cubit
          ..change((edit) => edit.copyWith(columns: edit.columns.sublist(0, 4)))
          ..undo()
          ..tapSquare((column: 8, track: drums))
          ..redo();
        expect(ready(cubit).pick, isNull);
        cubit
          ..undo()
          ..tapPart(9)
          ..redo();
      },
      verify: (cubit) => expect(ready(cubit).pick, isNull),
    );

    blocTest<EditCubit, EditState>(
      'keeps the part that was picked while it moves, also back again',
      build: build,
      act: (cubit) async {
        await open(cubit);
        cubit
          ..tapPart(3)
          ..change((edit) => edit.movePart(3, later: true));
        expect(ready(cubit).pick, const PartPick(5));
        cubit.undo();
        expect(ready(cubit).pick, const PartPick(3));
        cubit.redo();
      },
      verify: (cubit) => expect(ready(cubit).pick, const PartPick(5)),
    );

    blocTest<EditCubit, EditState>(
      'lets go of a part that is cut out',
      build: build,
      act: (cubit) async {
        await open(cubit);
        cubit
          ..tapPart(3)
          ..change((edit) => edit.cutPart(3));
      },
      verify: (cubit) {
        expect(ready(cubit).pick, isNull);
        expect(ready(cubit).edit.columns, hasLength(11));
      },
    );

    blocTest<EditCubit, EditState>(
      'has nothing picked in the mix, so all of it loops there',
      build: build,
      act: (cubit) async {
        await open(cubit);
        await cubit.play(from: 0);
        cubit
          ..tapPart(3)
          ..toggleLoop()
          ..show(EditLayout.mix);
      },
      verify: (cubit) {
        expect(ready(cubit).layout, EditLayout.mix);
        expect(ready(cubit).pick, isNull);
        expect(edits.changed.map((change) => change.loop), const [
          EditLoop(from: 3, to: 5),
          EditLoop(from: 0, to: 13),
        ]);
      },
    );

    group('play', () {
      blocTest<EditCubit, EditState>(
        'plays from where it is, and from the start after the end',
        build: build,
        act: (cubit) async {
          await open(cubit);
          await cubit.play(from: 2.5);
          expect(ready(cubit).isPlaying, isTrue);
          await cubit.stop();
          expect(ready(cubit).isPlaying, isFalse);
          await cubit.play(from: 13);
        },
        verify: (_) =>
            expect(edits.played.map((played) => played.from), [2.5, 0]),
      );

      // 50 ms are a hundred frames.
      for (final (name, length, left, isOver) in [
        ('short', rate ~/ 2, 33, true),
        ('short', rate ~/ 2, 150, false),
        ('long', 600 * rate, 33, true),
        ('long', 600 * rate, 5 * rate, false),
      ]) {
        final from = 1 - left / length;
        blocTest<EditCubit, EditState>(
          '${isOver ? 'begins again' : 'goes on'} $left frames before the end '
          'of a $name column',
          setUp: () => edits.edit = looseEdit(length: length),
          build: build,
          act: (cubit) async {
            await open(cubit);
            await cubit.play(from: from);
          },
          verify: (_) => expect(edits.played.single.from, isOver ? 0 : from),
        );
      }

      blocTest<EditCubit, EditState>(
        'can be stopped while the files are still opened',
        build: build,
        act: (cubit) async {
          await open(cubit);
          edits.opening = Completer<void>().future;
          unawaited(cubit.play(from: 0));
          expect(ready(cubit).isPlaying, isTrue);
          await cubit.stop();
        },
        verify: (cubit) => expect(ready(cubit).isPlaying, isFalse),
      );

      blocTest<EditCubit, EditState>(
        'says so when a file is missing',
        build: build,
        act: (cubit) async {
          await open(cubit);
          edits.isMissingFile = true;
          await cubit.play(from: 0);
        },
        verify: (cubit) {
          expect(ready(cubit).notice?.kind, EditNoticeKind.noFile);
          expect(ready(cubit).isPlaying, isFalse);
        },
      );

      blocTest<EditCubit, EditState>(
        'says so when a file goes missing under the music',
        build: build,
        act: (cubit) async {
          await open(cubit);
          await cubit.play(from: 0);
          edits.isMissingFile = true;
          cubit.toggleLoop();
          await pumpEventQueue();
        },
        verify: (cubit) =>
            expect(ready(cubit).notice?.kind, EditNoticeKind.noFile),
      );
    });

    group('pedals', () {
      final chorus = slotOf(guitar, 'Chorus');
      final delay = slotOf(guitar, 'Delay');

      setUp(() {
        takes.boards = drawnBoards;
        when(() => console.state)
            .thenReturn(const ConsoleState(link: ConsoleLinkStatus.online));
      });

      TakeBoard boardOf(EditCubit cubit, [int track = guitar]) =>
          ready(cubit).pedals.known.boardOf(ready(cubit).edit.tracks[track])!;

      List<String> slots(EditCubit cubit) => [
        for (final run in boardOf(cubit).board.runs)
          for (final pedal in run.pedals) pedal.slot,
      ];

      PedalInfo pedalIn(EditCubit cubit, String slot) =>
          boardOf(cubit).board.runs.single.pedals
              .firstWhere((pedal) => pedal.slot == slot);

      blocTest<EditCubit, EditState>(
        'show for the picked track only, and stay open from track to track',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit
            ..tapTrack(guitar)
            ..togglePedals();
          expect(ready(cubit).isPedalsOpen, isTrue);
          cubit.tapTrack(bass);
          expect(ready(cubit).isPedalsOpen, isTrue);
          cubit.tapSquare((column: 1, track: drums));
          expect(ready(cubit).isPedalsOpen, isFalse);
        },
      );

      blocTest<EditCubit, EditState>(
        'switch for the whole track, from what the foot made of them there',
        build: build,
        act: (cubit) async {
          await open(cubit);
          // It is on since the first chorus.
          cubit.switchPedal(guitar, delay, column: 4);
          expect(boardOf(cubit).isOnAt(12 * round, delay), isFalse);
          cubit
            ..undo()
            ..switchPedal(guitar, delay, column: 1);
          expect(boardOf(cubit).isOnAt(0, delay), isTrue);
          await pumpEventQueue();
        },
        verify: (cubit) {
          expect(ready(cubit).history.canUndo, isTrue);
          expect(edits.saved.last.tracks[guitar].pedals?.sound, isNotNull);
        },
      );

      blocTest<EditCubit, EditState>(
        'turn as one step, however long the finger goes on',
        build: build,
        act: (cubit) async {
          await open(cubit);
          for (final setting in [.6, .7, .8]) {
            cubit.turnKnob(guitar, chorus, 2, setting);
          }
          expect(edits.saved, isEmpty);
          cubit.release();
          await pumpEventQueue();
          expect(
            boardOf(cubit).knobs.pedals[chorus]!.values[2],
            const KnobValue(.8, '80%'),
          );
          cubit.undo();
        },
        verify: (cubit) {
          expect(ready(cubit).edit.tracks[guitar].pedals, isNull);
          expect(ready(cubit).history.canUndo, isFalse);
        },
      );

      blocTest<EditCubit, EditState>(
        'come, move and go, and are as they were played again',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit.addPedal(guitar, 'Reverb');
          expect(slots(cubit), [chorus, delay, 'added-1']);
          cubit.movePedal(guitar, pedalIn(cubit, 'added-1'), 0);
          expect(slots(cubit), ['added-1', chorus, delay]);
          cubit.removePedal(guitar, chorus);
          expect(slots(cubit), ['added-1', delay]);
          cubit.playAsPlayed(guitar);
          expect(slots(cubit), [chorus, delay]);
          expect(ready(cubit).edit.tracks[guitar].pedals, isNull);
          cubit.undo();
          expect(slots(cubit), ['added-1', delay]);
        },
      );

      blocTest<EditCubit, EditState>(
        'change nothing before the console said what they are',
        setUp: () => takes.boards = null,
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit
            ..switchPedal(guitar, delay, column: 0)
            ..addPedal(guitar, 'Reverb')
            ..removePedal(guitar, chorus)
            ..turnKnob(guitar, chorus, 2, .9)
            ..release();
        },
        verify: (cubit) {
          expect(ready(cubit).edit, drawnEdit());
          expect(ready(cubit).history.canUndo, isFalse);
        },
      );

      for (final isEdited in [true, false]) {
        blocTest<EditCubit, EditState>(
          'of an older take get their sound, and that is '
          '${isEdited ? 'kept in its edit' : 'no edit'}',
          setUp: () {
            final own = drawnBoards['track:$guitar']!;
            takes.boards = {
              ...drawnBoards,
              'track:$guitar': TakeBoard(
                board: own.board,
                knobs: own.knobs,
                presses: own.presses,
                sound: const RemadeNames(played: 'old', unmuted: 'old-un'),
              ),
            };
            if (isEdited) return;
            edits = ScriptedEdits(take: drawnFiles());
          },
          build: build,
          act: open,
          verify: (cubit) {
            final track = ready(cubit).edit.tracks
                .firstWhere((track) => track.place == 'track:$guitar');
            expect(track.pedals?.sound?.played, 'old');
            expect(edits.saved, hasLength(isEdited ? 1 : 0));
          },
        );
      }

      blocTest<EditCubit, EditState>(
        'sound new from where the player will play',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit
            ..hearNext(4)
            ..removePedal(guitar, delay);
          await Future<void>.delayed(const Duration(milliseconds: 550));
        },
        verify: (_) => expect(takes.fetches.single.frame, 4 * round),
      );

      blocTest<EditCubit, EditState>(
        'sound new piece by piece, and draw the track again when all is here',
        build: build,
        act: (cubit) async {
          await open(cubit);
          cubit.removePedal(guitar, delay);
          await pumpEventQueue();
          expect(ready(cubit).isComing((column: 0, track: guitar)), isTrue);
          expect(ready(cubit).isComing((column: 0, track: bass)), isFalse);
          await Future<void>.delayed(const Duration(milliseconds: 550));

          var drawn = 0;
          edits.onPicture = () async => drawn++;
          final fetch = takes.fetches.single;
          edits.here[fetch.name] = {0};
          fetch.at(RemadeStep.coming, here: 1);
          await pumpEventQueue();
          expect(edits.pieceChanges, 1);
          expect(ready(cubit).isComing((column: 0, track: guitar)), isFalse);
          expect(ready(cubit).isComing((column: 12, track: guitar)), isTrue);
          expect(drawn, 0);

          edits.here[fetch.name] = {
            for (var piece = 0; piece < 7; piece++) piece,
          };
          fetch.at(RemadeStep.whole, here: 7);
          await pumpEventQueue();
          expect(ready(cubit).pedals.coming, isEmpty);
          expect(drawn, greaterThan(0));
        },
      );

      for (final (step, kind) in [
        (RemadeStep.failed, EditNoticeKind.pedalsFailed),
        (RemadeStep.noRoomOnConsole, EditNoticeKind.pedalsConsoleSpace),
        (RemadeStep.noRoomHere, EditNoticeKind.drySpace),
      ]) {
        blocTest<EditCubit, EditState>(
          'say that a new sound does not come: ${step.name}',
          build: build,
          act: (cubit) async {
            await open(cubit);
            cubit.removePedal(guitar, delay);
            await Future<void>.delayed(const Duration(milliseconds: 550));
            takes.fetches.single.at(step);
            await pumpEventQueue();
          },
          verify: (cubit) {
            expect(ready(cubit).notice?.kind, kind);
            expect(ready(cubit).notice?.track, 'Guitar');
          },
        );
      }
    });

    blocTest<EditCubit, EditState>(
      'loops all of it, or the part or the square that is picked',
      build: build,
      act: (cubit) async {
        await open(cubit);
        await cubit.play(from: 0);
        cubit
          ..toggleLoop()
          ..tapPart(3)
          ..tapSquare((column: 7, track: drums))
          ..tapTrack(drums)
          ..toggleLoop();
      },
      verify: (_) => expect(edits.changed.map((change) => change.loop), const [
        EditLoop(from: 0, to: 13),
        EditLoop(from: 3, to: 5),
        EditLoop(from: 7, to: 8),
        EditLoop(from: 0, to: 13),
        null,
      ]),
    );
  });

  group(PlayheadCubit, () {
    late ScriptedEdits edits;

    setUp(() => edits = ScriptedEdits());

    blocTest<PlayheadCubit, double>(
      'goes with the music, and stays where it stops',
      build: () => PlayheadCubit(edits: edits),
      act: (_) => edits
        ..heardAt(1.5)
        ..heardAt(null),
      expect: () => [1.5],
    );

    blocTest<PlayheadCubit, double>(
      'goes where it is sent',
      build: () => PlayheadCubit(edits: edits),
      act: (cubit) => cubit.goTo(4),
      expect: () => [4.0],
    );

    blocTest<PlayheadCubit, double>(
      'stays at the start when that is moved and moved back',
      build: () => PlayheadCubit(edits: edits),
      act: (cubit) => cubit
        ..keepIn((from: 0, to: 60))
        ..keepIn((from: 20, to: 60))
        ..keepIn((from: 5, to: 60))
        ..keepIn((from: 0, to: 60)),
      verify: (cubit) => expect(cubit.state, 0),
    );

    blocTest<PlayheadCubit, double>(
      'is at its place again when that was trimmed away and comes back',
      build: () => PlayheadCubit(edits: edits),
      act: (cubit) => cubit
        ..keepIn((from: 0, to: 60))
        ..goTo(.5)
        ..keepIn((from: 40, to: 60))
        ..keepIn((from: 0, to: 60)),
      expect: () => [.5, 0, .5],
    );

    blocTest<PlayheadCubit, double>(
      'stays at its place in the take when that is trimmed',
      build: () => PlayheadCubit(edits: edits),
      act: (cubit) => cubit
        ..keepIn((from: 0, to: 60))
        ..goTo(.5)
        ..keepIn((from: 20, to: 60))
        ..keepIn((from: 20, to: 40))
        ..keepIn((from: 35, to: 40)),
      expect: () => [.5, .25, .5, 0],
    );
  });
}

extension on TakeEdit {
  double gainOf(EditSquare square) =>
      columns[square.column].cells[square.track].gain;
}
