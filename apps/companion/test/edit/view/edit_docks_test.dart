import 'package:companion/edit/edit.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';
import '../drawn_edit.dart';
import '../scripted_edits.dart';

void main() {
  group(EditPage, () {
    late ScriptedEdits edits;
    final l10n = lookupAppLocalizations(const Locale('en'));

    setUp(
      () => edits = ScriptedEdits(edit: drawnEdit(), pictureOf: drawnPicture),
    );

    Future<void> open(
      WidgetTester tester, {
      Size size = const Size(1194, 834),
    }) async {
      tester.useScreen(size);
      await tester.pumpApp(
        const EditPage(takeId: 'take-1'),
        repositories: TestRepositories(
          edits: edits,
          takes: ScriptedTakes([drawnTake()]),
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

    List<String> labels() => [
      for (final part in edits.saved.last.parts) part.label,
    ];

    group('with a part', () {
      Future<void> pick(WidgetTester tester, String part) =>
          tap(tester, find.bySemanticsLabel(part));

      testWidgets('says how long it is, and makes it longer and shorter', (
        tester,
      ) async {
        await open(tester);
        await pick(tester, 'Verse 1');
        expect(find.text(l10n.barCount(8)), findsOneWidget);
        expect(find.textContaining('0:20', findRichText: true), findsOneWidget);

        await tap(tester, find.bySemanticsLabel(l10n.editPartLonger));
        expect(find.text(l10n.barCount(12)), findsOneWidget);
        await tap(tester, find.bySemanticsLabel(l10n.editPartShorter));
        await tap(tester, find.bySemanticsLabel(l10n.editPartShorter));
        expect(find.text(l10n.barCount(4)), findsOneWidget);

        // One time round is as short as it gets.
        final saved = edits.saved.length;
        await tap(tester, find.bySemanticsLabel(l10n.editPartShorter));
        expect(edits.saved, hasLength(saved));
      });

      testWidgets('cuts it out in one step, and says so', (tester) async {
        await open(tester);
        await pick(tester, 'Chorus 1');
        await tap(tester, button(l10n.editPartCut));

        expect(find.text(l10n.editPartIsCut('Chorus 1')), findsOneWidget);
        expect(button(l10n.editPartCut), findsNothing);
        expect(edits.saved.single.columns, hasLength(11));

        await tap(tester, find.bySemanticsLabel(l10n.undo));
        expect(edits.saved.last, drawnEdit());
      });

      testWidgets('keeps the last one', (tester) async {
        final drawn = drawnEdit();
        edits.edit = drawn.copyWith(columns: drawn.columns.sublist(1, 3));
        await open(tester);
        await pick(tester, 'Verse');

        for (final label in [
          l10n.editPartCut,
          l10n.editPartEarlier,
          l10n.editPartLater,
        ]) {
          expect(
            tester.widget<CompanionButton>(button(label)).onPressed,
            isNull,
            reason: label,
          );
        }
      });

      testWidgets('plays it twice as two parts, also when it has a letter', (
        tester,
      ) async {
        edits.edit = drawnEdit(named: false);
        await open(tester);
        expect(edits.edit!.parts, hasLength(8));
        await pick(tester, 'B, + Drums, Bass');
        await tap(tester, button(l10n.editPartTwice));

        expect(edits.saved, hasLength(1));
        expect(labels(), ['A', 'B', 'B', 'C', 'D', 'E', 'A', 'B', 'C']);
        expect(edits.saved.single.columns, hasLength(15));
        // Both have a name to pick them by.
        expect(find.bySemanticsLabel(RegExp(r'^B(, |$)')), findsNWidgets(3));
      });

      testWidgets('moves it, and it stays picked', (tester) async {
        await open(tester);
        await pick(tester, 'Intro');
        expect(
          tester
              .widget<CompanionButton>(button(l10n.editPartEarlier))
              .onPressed,
          isNull,
        );

        await tap(tester, button(l10n.editPartLater));
        expect(labels().take(3), ['Verse 1', 'Intro', 'Chorus 1']);
        await tap(tester, button(l10n.editPartLater));
        expect(labels().take(3), ['Verse 1', 'Chorus 1', 'Intro']);
        await tap(tester, button(l10n.editPartEarlier));
        expect(labels().take(3), ['Verse 1', 'Intro', 'Chorus 1']);
        expect(edits.saved, hasLength(3));
      });

      testWidgets('names all of the same name', (tester) async {
        await open(tester);
        await pick(tester, 'Chorus 2');
        await tap(tester, button(l10n.editPartName));
        expect(find.text(l10n.editPartNameAll(3)), findsOneWidget);

        await tester.enterText(find.byType(TextField), 'Refrain');
        await tap(tester, find.text(l10n.save));
        expect(edits.saved, hasLength(1));
        expect(labels().where((label) => label.startsWith('Refrain')), [
          'Refrain 1',
          'Refrain 2',
          'Refrain 3',
        ]);
      });

      testWidgets('asks for the name of a letter from nothing', (tester) async {
        edits.edit = drawnEdit(named: false);
        await open(tester);
        await pick(tester, 'D, + Shaker');
        await tap(tester, button(l10n.editPartName));

        expect(find.text(l10n.editPartNameTitle), findsOneWidget);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          '',
        );
        await tap(tester, find.text(l10n.cancel));
        expect(edits.saved, isEmpty);
      });

      testWidgets('fades it as a whole, and not any more', (tester) async {
        await open(tester);
        await pick(tester, 'Verse 1');
        await tap(tester, button(l10n.editFadeOut));

        final [first, second] = edits.saved.single.columns.sublist(1, 3);
        expect(first.cells[drums].fadeFrom, 1);
        expect(first.cells[drums].fadeTo, .5);
        expect(second.cells[drums].fadeTo, 0);
        expect(
          tester.widget<CompanionButton>(button(l10n.editFadeOut)).on,
          isTrue,
        );

        await tap(tester, button(l10n.editFadeOut));
        expect(edits.saved.last, drawnEdit());
      });

      testWidgets('plays from there, wherever the music is', (tester) async {
        await open(tester);
        await tap(tester, find.text(l10n.play));
        edits.heardAt(9.2);
        await pick(tester, 'Chorus 1');
        await tap(tester, button(l10n.editPlayFromHere));

        expect(edits.played.last.from, 3);
        expect(find.text(l10n.stop), findsOneWidget);
      });

      testWidgets('counts no bars outside of the loops', (tester) async {
        final drawn = drawnEdit();
        edits.edit = drawn.copyWith(
          columns: [
            EditColumn(
              part: 99,
              name: '',
              start: 0,
              length: round,
              cells: [
                for (var i = 0; i < 8; i++) EditCell(on: i >= 6, from: 0),
              ],
            ),
            ...drawn.columns.skip(1),
          ],
        );
        await open(tester);
        await pick(tester, l10n.editNoLoops);

        expect(button(l10n.editPartCut), findsOneWidget);
        expect(find.byType(CompanionStepper), findsNothing);
      });
    });

    group('with a track', () {
      Future<void> pick(WidgetTester tester, String track) =>
          tap(tester, find.bySemanticsLabel(RegExp('^$track, ')).first);

      Finder slider(String label) => find.widgetWithText(LevelSlider, label);

      Future<void> drag(WidgetTester tester, String label, double by) async {
        await tester.drag(slider(label), Offset(by, 0));
        await tester.pumpAndSettle();
      }

      testWidgets('mutes it, and lets it be heard alone', (tester) async {
        await open(tester);
        await pick(tester, 'Bass');
        await tap(tester, button(l10n.editAlone));
        expect(
          [
            for (var track = 0; track < 8; track++)
              isHeard(edits.saved.last, track),
          ],
          [for (var track = 0; track < 8; track++) track == bass],
        );
        expect(
          find.bySemanticsLabel('Bass, ${l10n.editAlone}'),
          findsOneWidget,
        );

        await tap(tester, button(l10n.editMute));
        expect(isHeard(edits.saved.last, bass), isFalse);
        expect(edits.saved, hasLength(2));
      });

      testWidgets('turns its level, its place and its time, each in one step', (
        tester,
      ) async {
        await open(tester);
        await pick(tester, 'Bass');
        await drag(tester, l10n.editVolume, -60);
        await drag(tester, l10n.editPan, -60);
        await drag(tester, l10n.editTiming, 60);

        expect(edits.saved, hasLength(3));
        final EditTrack(:level, :pan, :late) = edits.saved.last.tracks[bass];
        expect(level, lessThan(1));
        expect(pan, inExclusiveRange(-1, 0));
        expect(late, inExclusiveRange(0, rate ~/ 10));
        expect(
          find.text(l10n.editLate((late * 1000 / rate).round())),
          findsOneWidget,
        );
      });

      testWidgets('moves it 100 ms at the most', (tester) async {
        await open(tester);
        await pick(tester, 'Bass');
        await drag(tester, l10n.editTiming, -900);

        expect(edits.saved.last.tracks[bass].late, -rate ~/ 10);
        expect(find.text(l10n.editEarly(100)), findsOneWidget);
      });

      testWidgets('stops a finger in the middle, and a key goes past it', (
        tester,
      ) async {
        final drawn = drawnEdit();
        edits.edit = drawn.mixTrack(bass, late: 60);
        await open(tester);
        await pick(tester, 'Bass');
        final width = tester.getSize(slider(l10n.editTiming)).width;
        // From 30 ms late to 2 ms late, but for the middle.
        final finger = await tester.startGesture(
          tester.getCenter(slider(l10n.editTiming)),
        );
        await finger.moveBy(const Offset(-5, 0));
        await finger.moveBy(Offset(-width * .14, 0));
        await finger.up();
        await tester.pumpAndSettle();
        expect(edits.saved.single.tracks[bass].late, 0);
        expect(find.text(l10n.editNotMoved), findsOneWidget);

        final handle = tester.ensureSemantics();
        final node = tester.getSemantics(
          find.bySemanticsLabel(l10n.editTiming),
        );
        expect(node.value, l10n.editNotMoved);
        expect(node.increasedValue, l10n.editLate(10));
        node.owner!.performAction(node.id, SemanticsAction.increase);
        await tester.pumpAndSettle();
        expect(edits.saved.last.tracks[bass].late, rate ~/ 100);
        handle.dispose();
      });

      testWidgets('is there for a take without loops too', (tester) async {
        edits.edit = looseEdit();
        await open(tester);
        expect(find.text(l10n.editMix), findsNothing);
        await pick(tester, 'Voice');
        await tap(tester, button(l10n.editMute));

        expect(edits.saved.single.tracks.last.muted, isTrue);
        await tap(tester, find.bySemanticsLabel(l10n.editDone));
        expect(find.text(l10n.takesBalance), findsOneWidget);
      });
    });

    for (final (name, size) in const [
      ('tablet', Size(1194, 834)),
      ('phone', Size(390, 844)),
    ]) {
      testWidgets('has targets of 44 with a part and a track, on a $name', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        await open(tester, size: size);
        for (final picked in ['Verse 1', 'Bass, ${l10n.editTrackLoop}']) {
          await tap(tester, find.bySemanticsLabel(picked));
          await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        }
        handle.dispose();
      });

      testWidgets('holds large text with a part and a track, on a $name', (
        tester,
      ) async {
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await open(tester, size: size);
        for (final picked in ['Verse 1', 'Bass, ${l10n.editTrackLoop}']) {
          await tap(tester, find.bySemanticsLabel(picked));
          expect(tester.takeException(), isNull, reason: picked);
        }
      });
    }
  });
}
