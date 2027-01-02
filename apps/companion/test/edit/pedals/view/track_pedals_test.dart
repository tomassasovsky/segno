import 'dart:async';

import 'package:companion/edit/edit.dart';
import 'package:companion/edit/pedals/view/track_pedals.dart';
import 'package:companion/edit/track/track_dock.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/pedals/board/main_knob.dart';
import 'package:companion/pedals/board/pedal_picture.dart';
import 'package:companion/pedals/dialogs/knobs_dialog.dart';
import 'package:companion/pedals/dialogs/pedal_shelf_dialog.dart';
import 'package:companion/takes/takes.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:takes_repository/takes_repository.dart';

import '../../../helpers/helpers.dart';
import '../../drawn_edit.dart';
import '../../drawn_pedals.dart';
import '../../scripted_edits.dart';

class _MockConsoleRepository extends Mock implements ConsoleRepository;

void main() {
  group(TrackPedalBoard, () {
    late ScriptedEdits edits;
    late ScriptedTakes takes;
    late ConsoleRepository console;
    final l10n = lookupAppLocalizations(const Locale('en'));

    late StreamController<ConsoleState> states;

    void linkIs(ConsoleLinkStatus link) {
      when(() => console.state).thenReturn(ConsoleState(link: link));
      states.add(ConsoleState(link: link));
    }

    setUp(() {
      edits = ScriptedEdits(edit: drawnEdit(), pictureOf: drawnPicture);
      takes = ScriptedTakes([drawnTake()])..boards = drawnBoards;
      console = _MockConsoleRepository();
      states = StreamController.broadcast();
      addTearDown(states.close);
      linkIs(ConsoleLinkStatus.online);
      when(() => console.states).thenAnswer((_) => states.stream);
      when(() => console.watchValue<ShelfInfo>(StateKeys.shelf))
          .thenAnswer((_) => Stream.value(drawnShelf));
      when(() => console.watchValue<TakesInfo>(StateKeys.takes))
          .thenAnswer((_) => const Stream.empty());
      when(() => console.access).thenReturn(
        const ConsoleAccess(
          address: ConsoleAddress.pretend,
          consoleId: 'pretend',
          token: 'token',
        ),
      );
    });

    Finder button(String label) => find.widgetWithText(CompanionButton, label);

    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.settle();
      await tester.tap(finder);
      await tester.settle();
    }

    /// Opens the pedals of the guitar.
    Future<void> open(
      WidgetTester tester, {
      Size size = const Size(1194, 834),
      double textScale = 1,
    }) async {
      tester.useScreen(size);
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpApp(
        BlocProvider(
          create: (_) => DownloadCubit(console: console, takes: takes),
          child: const EditPage(takeId: 'take-1'),
        ),
        repositories: TestRepositories(
          edits: edits,
          takes: takes,
          console: console,
        ),
      );
      await tester.settle();
      await tap(tester, find.bySemanticsLabel('Guitar, ${l10n.editTrackLoop}'));
      await tap(tester, button(l10n.editPedals));
    }

    /// Takes the page away, and lets its timers end.
    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    }

    Finder pedal(String name) => find.bySemanticsLabel(name);

    testWidgets('a tap switches a pedal for the whole song, and As played '
        'gives it back', (tester) async {
      await open(tester);
      expect(button(l10n.editAsPlayed), findsNothing);
      await tap(tester, pedal('Chorus'));
      final chain = edits.saved.last.tracks[guitar].pedals!.chains.values.first;
      expect(chain.first.on, isFalse);

      await tap(tester, button(l10n.editAsPlayed));
      expect(edits.saved.last.tracks[guitar].pedals, isNull);
      expect(button(l10n.editAsPlayed), findsNothing);
      await close(tester);
    });

    testWidgets('changes the pedals of a track that was played live', (
      tester,
    ) async {
      await open(tester);
      await tap(tester, find.bySemanticsLabel('Voice, ${l10n.editTrackLive}'));
      final board = find.byType(TrackPedalBoard);
      expect(board, findsOneWidget);
      // It comes from the input, and not from a loop.
      expect(
        find.descendant(of: board, matching: find.text('Voice')),
        findsOneWidget,
      );
      expect(find.text(l10n.soundsLoop), findsNothing);

      await tap(tester, pedal('Reverb'));
      final chains = edits.saved.last.tracks[voice].pedals!.chains;
      expect(chains.keys, ['input:0']);
      expect(chains.values.single.map((it) => it.on), [null, false]);
      await close(tester);
    });

    testWidgets('has no pedals for a live track that the console cannot make '
        'again', (tester) async {
      await open(tester);
      await tap(tester, find.bySemanticsLabel('Lead, ${l10n.editTrackLive}'));
      expect(find.byType(TrackPedalBoard), findsNothing);
      expect(button(l10n.editPedals), findsNothing);
      await close(tester);
    });

    testWidgets('shows every knob, and closes when the pedal goes', (
      tester,
    ) async {
      await open(tester);
      final all = find.bySemanticsLabel(l10n.soundsEveryKnob('Delay'));
      await tap(tester, all);
      expect(find.byType(KnobsDialog), findsOneWidget);
      await tap(tester, button(l10n.soundsRemove));
      expect(find.byType(KnobsDialog), findsNothing);
      expect(pedal('Delay'), findsNothing);
      await close(tester);
    });

    for (final (name, dialog, label) in [
      ('the knobs', KnobsDialog, l10n.soundsEveryKnob('Delay')),
      ('the shelf', PedalShelfDialog, l10n.soundsAddPedal),
    ]) {
      testWidgets('closes $name when the console goes away', (tester) async {
        await open(tester);
        await tap(tester, find.bySemanticsLabel(label));
        expect(find.byType(dialog), findsOneWidget);
        linkIs(ConsoleLinkStatus.lost);
        await tester.settle();
        expect(find.byType(dialog), findsNothing);
        expect(find.text(l10n.editPedalsConnect), findsOneWidget);
        await close(tester);
      });
    }

    testWidgets('moves a pedal along the cable', (tester) async {
      await open(tester);
      final semantics = tester.widgetList<Semantics>(
        find.ancestor(of: pedal('Delay'), matching: find.byType(Semantics)),
      );
      final moves = semantics
          .map((widget) => widget.properties.customSemanticsActions)
          .nonNulls
          .firstWhere((actions) => actions.isNotEmpty);
      moves.values.first();
      await tester.settle();
      final chain = edits.saved.last.tracks[guitar].pedals!.chains.values.first;
      expect(
        [for (final pedal in chain) pedal.slot],
        [slotOf(guitar, 'Delay'), slotOf(guitar, 'Chorus')],
      );
      await close(tester);
    });

    testWidgets('shows the cable of the input that is picked', (tester) async {
      final boards = {...drawnBoards, 'track:$guitar': twoInputs};
      takes
        ..boards = boards
        ..answer = ((track, chains) =>
            answeredBoard(track, chains, of: boards));
      await open(tester);
      expect(pedal('Chorus'), findsOneWidget);
      expect(pedal('Overdrive'), findsNothing);
      await tap(tester, find.text('6'));
      expect(pedal('Chorus'), findsNothing);
      expect(pedal('Overdrive'), findsOneWidget);

      await tap(tester, pedal('Overdrive'));
      final chains = edits.saved.last.tracks[guitar].pedals!.chains;
      expect(chains['loop:$guitar:1']!.single.on, isFalse);
      expect(chains['loop:$guitar:0']!.single.on, isNull);
      await close(tester);
    });

    testWidgets('has the pedals under the note with large text', (
      tester,
    ) async {
      linkIs(ConsoleLinkStatus.lost);
      takes.known = KnownPedals(taken: drawnBoards);
      for (final size in const [Size(390, 844), Size(844, 390)]) {
        await open(tester, size: size, textScale: 1.6);
        final note = tester.getRect(find.text(l10n.editPedalsConnect));
        for (final picture in find.byType(PedalSwitch).evaluate()) {
          final rect = tester.getRect(find.byWidget(picture.widget));
          expect(rect.top, greaterThanOrEqualTo(note.bottom));
        }
        expect(tester.takeException(), isNull);
        await close(tester);
      }
    });

    testWidgets('adds a pedal from the shelf', (tester) async {
      await open(tester);
      await tap(tester, find.bySemanticsLabel(l10n.soundsAddPedal));
      expect(find.byType(PedalShelfDialog), findsOneWidget);
      await tap(tester, find.bySemanticsLabel('Overdrive'));
      expect(find.byType(PedalShelfDialog), findsNothing);
      final chain = edits.saved.last.tracks[guitar].pedals!.chains.values.first;
      expect(chain.last.look, 'Overdrive');
      await close(tester);
    });

    testWidgets('without the console shows what is known, and changes '
        'nothing', (tester) async {
      linkIs(ConsoleLinkStatus.lost);
      takes.known = KnownPedals(taken: drawnBoards);
      await open(tester);
      expect(find.text(l10n.editPedalsConnect), findsOneWidget);
      expect(find.bySemanticsLabel(l10n.soundsAddPedal), findsNothing);
      expect(
        find.bySemanticsLabel(l10n.soundsEveryKnob('Chorus')),
        findsNothing,
      );
      await tester.tap(pedal('Chorus'), warnIfMissed: false);
      await tester.settle();
      expect(edits.saved, isEmpty);
      await close(tester);
    });

    testWidgets('says that the new sound waits while the console records', (
      tester,
    ) async {
      await open(tester);
      await tap(tester, pedal('Chorus'));
      takes.fetches.single.at(RemadeStep.recording);
      await tester.settle();
      expect(find.text(l10n.editWaitsForRecording), findsOneWidget);
      expect(find.text(l10n.editPedalsWaiting), findsOneWidget);

      takes.fetches.single.at(RemadeStep.coming, total: 7);
      await tester.settle();
      expect(find.text(l10n.editWaitsForRecording), findsNothing);
      expect(find.text(l10n.editPedalsSoon), findsOneWidget);
      await close(tester);
    });

    testWidgets('says all of why it waits on a small phone on its side', (
      tester,
    ) async {
      await open(tester, size: const Size(667, 375));
      await tap(tester, pedal('Chorus'));
      takes.fetches.single.at(RemadeStep.recording);
      await tester.settle();
      // Over the pedals: beside the name it would be cut short.
      expect(find.text(l10n.editWaitsForRecording), findsOneWidget);
      await close(tester);
    });

    for (final (step, words) in [
      (RemadeStep.failed, l10n.editPedalsFailed('Guitar')),
      (RemadeStep.noRoomOnConsole, l10n.editPedalsConsoleSpace('Guitar')),
      (RemadeStep.noRoomHere, l10n.editSoundNoRoom('Guitar')),
    ]) {
      testWidgets('says why a new sound does not come: ${step.name}', (
        tester,
      ) async {
        await open(tester);
        await tap(tester, pedal('Chorus'));
        takes.fetches.single.at(step);
        await tester.settle();
        expect(find.text(words), findsOneWidget);
        await close(tester);
      });

      testWidgets('says why an edit is not sent: ${step.name}', (tester) async {
        await open(tester);
        await tap(tester, pedal('Chorus'));
        await tap(tester, button(l10n.takesSend));
        await tap(tester, button(l10n.takesSend).last);
        final fetch = takes.fetches.last..at(RemadeStep.recording);
        await tester.settle();
        expect(find.text(l10n.editWaitsForRecording), findsWidgets);

        fetch.at(step);
        await tester.settle();
        expect(
          find.text(switch (step) {
            RemadeStep.failed => l10n.takesSendPedalsFailed,
            RemadeStep.noRoomOnConsole => l10n.takesSendPedalsSpace,
            _ => l10n.takesSendNoRoom,
          }),
          findsOneWidget,
        );
        await close(tester);
      });
    }

    testWidgets('says that an edit with new pedals needs the console', (
      tester,
    ) async {
      await open(tester);
      await tap(tester, pedal('Chorus'));
      linkIs(ConsoleLinkStatus.lost);
      when(() => console.access).thenReturn(null);
      await tap(tester, button(l10n.takesSend));
      await tap(tester, button(l10n.takesSend).last);
      expect(find.text(l10n.takesSendNeedsPedals), findsOneWidget);
      await close(tester);
    });

    testWidgets('has all of a pedal in sight on a small phone on its side', (
      tester,
    ) async {
      await open(tester, size: const Size(667, 375));
      expect(find.text(l10n.editPedals).hitTestable(), findsOneWidget);
      expect(find.text(l10n.soundsAllKnobs).hitTestable(), findsWidgets);
      // The take's name has the room of the word on the play button.
      expect(find.text(l10n.play), findsNothing);
      expect(find.bySemanticsLabel(l10n.play), findsOneWidget);
      await close(tester);
    });

    for (final size in const [
      Size(390, 844),
      Size(667, 375),
      Size(844, 390),
      Size(768, 1024),
      Size(1500, 960),
    ]) {
      testWidgets('has room and targets for a finger at '
          '${size.width.round()}x${size.height.round()} with large text', (
        tester,
      ) async {
        await open(tester, size: size, textScale: 1.6);
        expect(tester.takeException(), isNull);
        // Rows of the grid can be half out of sight, so only what is in here.
        for (final type in [CompanionButton, PedalSwitch, MainKnob]) {
          final targets = find.descendant(
            of: find.byType(TrackDock),
            matching: find.byType(type),
          );
          expect(targets, findsAtLeastNWidgets(1));
          for (final target in targets.evaluate()) {
            expect(target.size!.shortestSide, greaterThanOrEqualTo(44));
          }
        }
        await close(tester);
      });
    }
  });
}
