import 'package:companion/edit/checks/check_button.dart';
import 'package:companion/edit/edit.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/takes.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';
import '../../playing/scripted_console.dart';
import '../../takes/drawn_files.dart' show WritingEdits;
import '../drawn_edit.dart';
import '../scripted_edits.dart';

void main() {
  group(EditPage, () {
    late WritingEdits edits;
    late ScriptedTakes takes;
    late ScriptedConsole console;
    final l10n = lookupAppLocalizations(const Locale('en'));

    setUp(() {
      edits = WritingEdits(pictureOf: drawnPicture)..edit = drawnEdit();
      takes = ScriptedTakes([drawnTake()]);
      console = ScriptedConsole();
    });

    Future<void> open(
      WidgetTester tester, {
      Size size = const Size(1194, 834),
    }) async {
      tester.useScreen(size);
      await tester.pumpApp(
        BlocProvider(
          create: (_) => DownloadCubit(console: console, takes: takes),
          child: const EditPage(takeId: 'take-1'),
        ),
        repositories: TestRepositories(
          console: console,
          edits: edits,
          takes: takes,
        ),
      );
      await tester.pumpAndSettle();
    }

    Finder button(String label) => find.widgetWithText(CompanionButton, label);

    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Finder check() => find.byType(CheckButton);

    testWidgets('counts what is to check until it is tidy', (tester) async {
      final handle = tester.ensureSemantics();
      await open(tester);
      expect(
        tester.getSemantics(check()),
        isSemantics(label: l10n.editToCheck(2), isButton: true),
      );

      await tap(tester, button(l10n.editFadeEnd));
      expect(find.text(l10n.editFadesNow), findsOneWidget);
      expect(edits.saved.single.partFades(12, EditFade.fadeOut), isTrue);
      expect(find.text(l10n.editStopsAtOnce), findsNothing);

      await tap(tester, button(l10n.editCheckBeat));
      await tap(tester, find.bySemanticsLabel(l10n.close));
      expect(find.text(l10n.editSoundingTidy), findsOneWidget);
      expect(
        tester.getSemantics(check()),
        isSemantics(label: l10n.editNothingToCheck, isButton: true),
      );
      handle.dispose();
    });

    testWidgets('goes to what is to check from the mix, and back', (
      tester,
    ) async {
      await open(tester);
      await tap(tester, find.text(l10n.editMix));
      expect(button(l10n.editFadeEnd), findsNothing);
      await tap(tester, check());
      expect(button(l10n.editFadeEnd), findsOneWidget);
      await tap(tester, check());
      expect(button(l10n.editFadeEnd), findsNothing);
    });

    testWidgets('has nothing to check in a take without loops', (tester) async {
      edits.edit = looseEdit();
      await open(tester);
      expect(
        find.descendant(of: check(), matching: find.byType(CompanionTap)),
        findsNothing,
      );
    });

    group('the beat', () {
      Future<void> openBeat(WidgetTester tester, {Size? size}) async {
        await open(tester, size: size ?? const Size(1194, 834));
        await tap(tester, find.bySemanticsLabel(l10n.editBeatLabel(96, '4/4')));
        expect(find.text(l10n.editBeatText), findsOneWidget);
      }

      bool isEnabled(WidgetTester tester, String label) =>
          tester.widget<CompanionButton>(button(label)).onPressed != null;

      testWidgets('moves the bar lines, and says how fast that is', (
        tester,
      ) async {
        await openBeat(tester);
        expect(find.text('96'), findsOneWidget);

        await tap(tester, find.bySemanticsLabel(l10n.editMoreBars));
        expect(find.text(l10n.barCount(5)), findsOneWidget);
        expect(find.text('120'), findsOneWidget);
        // Five bars have no half.
        expect(isEnabled(tester, l10n.editHalfAsFast), isFalse);

        await tap(tester, find.bySemanticsLabel(l10n.editFewerBars));
        await tap(tester, find.bySemanticsLabel(l10n.editFewerBeats));
        expect(find.text('72'), findsOneWidget);
        await tap(tester, find.bySemanticsLabel(l10n.editMoreBeats));

        await tap(tester, button(l10n.editTwiceAsFast));
        await tap(tester, button(l10n.editTwiceAsFast));
        expect(find.text(l10n.barCount(16)), findsOneWidget);
        expect(isEnabled(tester, l10n.editTwiceAsFast), isFalse);
        await tap(tester, button(l10n.editHalfAsFast));
        expect(edits.saved.last.bars, 8);
        // Nothing but how it is read.
        expect(edits.saved.last.columns, drawnEdit().columns);
      });

      testWidgets('follows the taps of the player', (tester) async {
        await openBeat(tester);
        for (var at = 0; at < 4; at++) {
          console.clock.now = at * 1250000;
          await tap(tester, button(l10n.editTapAlong));
        }
        expect(find.text('48'), findsOneWidget);
      });

      testWidgets('plays a loop with a click, and leaves the player where they '
          'were', (tester) async {
        await openBeat(tester);
        await tap(tester, find.text(l10n.editListenClick));
        // The first time round of the first loop.
        final (edit: _, :from, :loop, :click) = edits.played.single;
        expect((from, loop, click), (1, const EditLoop(from: 1, to: 2), true));
        edits.heardAt(1.5);
        await tester.pumpAndSettle();
        // The header has one too, behind it.
        await tap(tester, find.text(l10n.stop).last);
        expect(find.text(l10n.editListenClick), findsOneWidget);

        await tap(tester, find.text(l10n.editListenClick));
        edits.heardAt(1.5);
        await tap(tester, find.bySemanticsLabel(l10n.close));
        expect(find.text(l10n.takesPosition('0:00', '2:10')), findsOneWidget);
        await tap(tester, find.text(l10n.play));
        expect(edits.played.last.from, 0);
        expect(edits.played.last.click, isFalse);
      });

      testWidgets('is looked at once it was closed, and that is one step', (
        tester,
      ) async {
        await openBeat(tester);
        await tap(tester, find.bySemanticsLabel(l10n.close));
        expect(edits.saved.single, drawnEdit().readAs());
        expect(find.text(l10n.editCheckBeat), findsNothing);

        await tap(tester, find.bySemanticsLabel(l10n.editBeatLabel(96, '4/4')));
        await tap(tester, find.bySemanticsLabel(l10n.close));
        expect(edits.saved, hasLength(1));
      });

      for (final size in const [Size(1194, 834), Size(390, 844)]) {
        testWidgets('has targets of 44 at ${size.width}', (tester) async {
          final handle = tester.ensureSemantics();
          await openBeat(tester, size: size);
          await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          handle.dispose();
        });

        testWidgets('holds large text at ${size.width}', (tester) async {
          tester.platformDispatcher.textScaleFactorTestValue = 2;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await openBeat(tester, size: size);
          expect(tester.takeException(), isNull);
        });
      }
    });

    testWidgets('sends the take as it is edited now', (tester) async {
      await open(tester);
      await tap(tester, find.text(l10n.play));
      await tap(tester, button(l10n.editFadeEnd));
      final stops = edits.stops;
      await tap(tester, button(l10n.takesSend));
      expect(edits.stops, stops + 1);
      expect(find.text(l10n.takesSendEdited('2:10')), findsOneWidget);

      await tap(tester, find.text(l10n.takesSendTracks));
      await tap(tester, button(l10n.takesSend).last);
      final (:edit, to: _, :name, :kind) = edits.written.single;
      expect(edit, edits.saved.last);
      expect(name, l10n.takesEditedName('Paper Lanterns'));
      expect(kind, MixdownKind.everyTrack);

      edits.writing!.add(const Mixdown(progress: 1, files: ['/x.wav']));
      await tester.pumpAndSettle();
      expect(takes.shared, ['/x.wav']);
      expect(find.byType(CompanionDialog), findsNothing);
    });
  });
}
