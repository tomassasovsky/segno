import 'package:companion/edit/edit.dart';
import 'package:companion/edit/grid/wave_painter.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/helpers.dart';
import '../drawn_edit.dart';
import '../scripted_edits.dart';

void main() {
  group(EditPage, () {
    late ScriptedEdits edits;
    late ScriptedTakes takes;
    final l10n = lookupAppLocalizations(const Locale('en'));

    setUp(() {
      edits = ScriptedEdits(edit: drawnEdit(), pictureOf: drawnPicture);
      takes = ScriptedTakes([
        drawnTake(dry: {keys}),
      ]);
    });

    Future<void> open(
      WidgetTester tester, {
      Size size = const Size(1194, 834),
    }) async {
      tester.useScreen(size);
      await tester.pumpApp(
        const EditPage(takeId: 'take-1'),
        repositories: TestRepositories(edits: edits, takes: takes),
      );
      await tester.pumpAndSettle();
    }

    Finder square(String track, String part, int number) =>
        find.bySemanticsLabel(l10n.editCell(track, part, number));

    Finder button(String label) =>
        find.widgetWithText(CompanionButton, label).hitTestable();

    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    EditCell last(EditSquare square) =>
        edits.saved.last.columns[square.column].cells[square.track];

    testWidgets('says why there is nothing to edit', (tester) async {
      takes.have([]);
      await open(tester);

      expect(find.text(l10n.editNotHere), findsOneWidget);
      expect(find.bySemanticsLabel(l10n.takesBack), findsOneWidget);
    });

    testWidgets('says so when the files are broken', (tester) async {
      edits.edit = null;
      await open(tester);

      expect(find.text(l10n.editBroken), findsOneWidget);
    });

    testWidgets('changes the picked square in every part of the name', (
      tester,
    ) async {
      await open(tester);
      await tap(tester, square('Drums', 'Verse 1', 1));
      await tap(tester, find.text(l10n.editEveryPart('Verse')));
      await tap(tester, button(l10n.editTakeOut));

      final edit = edits.saved.single;
      expect(
        [
          for (final (index, column) in edit.columns.indexed)
            if (column.cells[drums].on) index,
        ],
        [3, 4, 7, 8, 10, 11],
      );
    });

    testWidgets('takes the colour of the volume of a muted track away', (
      tester,
    ) async {
      edits.edit = drawnEdit().mixTrack(bass, muted: true);
      await open(tester);
      Color? color() =>
          tester.widget<LevelSlider>(find.byType(LevelSlider)).color;
      final muted = tester.element(find.byType(EditPage)).colors.muted;

      await tap(tester, square('Drums', 'Verse 1', 1));
      expect(color(), isNot(muted));
      await tap(tester, square('Bass', 'Verse 1', 1));
      expect(color(), muted);
    });

    testWidgets('makes one step of a drag of the volume', (tester) async {
      await open(tester);
      await tap(tester, square('Drums', 'Verse 1', 1));
      await tester.drag(find.byType(LevelSlider), const Offset(-100, 0));
      await tester.pumpAndSettle();

      expect(edits.saved, hasLength(1));
      expect(last((column: 1, track: drums)).gain, lessThan(1));

      await tap(tester, find.bySemanticsLabel(l10n.undo));
      expect(last((column: 1, track: drums)).gain, 1);
    });

    testWidgets('fades the square, and shows which way', (tester) async {
      await open(tester);
      await tap(tester, square('Guitar', 'Intro', 1));
      await tap(tester, button(l10n.editFadeIn));

      expect(last((column: 0, track: guitar)).fadesIn, isTrue);
      expect(
        tester.widget<CompanionButton>(button(l10n.editFadeIn)).on,
        isTrue,
      );

      await tap(tester, button(l10n.editFadeOut));
      expect(last((column: 0, track: guitar)).fadesOut, isTrue);
      expect(last((column: 0, track: guitar)).fadesIn, isFalse);
    });

    testWidgets('silences a bar, plays another in its place and puts it back', (
      tester,
    ) async {
      await open(tester);
      await tap(tester, square('Drums', 'Verse 1', 1));
      await tap(tester, find.bySemanticsLabel(l10n.editBar(4)).first);

      await tap(tester, button(l10n.editBarSilence));
      expect(last((column: 1, track: drums)).barMap, [0, 1, 2, -1]);
      expect(find.text(l10n.editBarSilent), findsOneWidget);

      await tap(tester, button(l10n.editBarUse(2)));
      expect(last((column: 1, track: drums)).barMap, [0, 1, 2, 1]);
      expect(find.text(l10n.editBarAgain(2)), findsOneWidget);

      await tap(tester, button(l10n.editBarPutBack));
      expect(last((column: 1, track: drums)).barMap, isNull);
    });

    testWidgets('takes what was played live from another part', (tester) async {
      await open(tester);
      await tap(tester, square('Voice', 'Chorus 2', 1));
      expect(find.text(l10n.editPlayedLive), findsOneWidget);

      await tap(tester, button(l10n.editUsePart('Chorus 1')));

      expect(last((column: 7, track: voice)).from, 3 * round);
      expect(find.text(l10n.editUsedPart('Chorus 1')), findsOneWidget);
    });

    testWidgets('says the time of a part that only has a letter', (
      tester,
    ) async {
      edits.edit = drawnEdit(named: false);
      await open(tester);
      // The first part and the sixth are both an A.
      await tap(tester, square('Voice', 'A', 1).last);

      expect(button(l10n.editUsePartAt('A', '0:00')), findsOneWidget);
    });

    testWidgets('says that nothing was played there, and changes nothing', (
      tester,
    ) async {
      await open(tester);
      await tap(tester, square('Voice', 'Intro', 1));

      expect(find.text(l10n.editNothingHere('Voice')), findsOneWidget);
      expect(find.byType(LevelSlider), findsNothing);
      expect(edits.saved, isEmpty);
    });

    testWidgets('says that a muted one has no pedals', (tester) async {
      await open(tester);
      await tap(tester, square('Keys', 'Verse 2', 1));

      expect(last((column: 5, track: keys)).on, isTrue);
      expect(find.text(l10n.editWithoutPedals), findsOneWidget);
    });

    testWidgets('plays from the picked part, and shows the time', (
      tester,
    ) async {
      await open(tester);
      await tap(tester, find.bySemanticsLabel('Chorus 1'));
      await tap(tester, find.text(l10n.play));

      expect(edits.played.single.from, 3);
      edits.heardAt(3.55);
      await tester.pumpAndSettle();
      expect(find.text(l10n.takesPosition('0:35', '2:10')), findsOneWidget);

      await tap(tester, find.text(l10n.stop));
      expect(edits.stops, 1);
      expect(find.text(l10n.play), findsOneWidget);
    });

    testWidgets('says that it loops all of it when nothing is picked', (
      tester,
    ) async {
      await open(tester);
      await tap(tester, find.bySemanticsLabel(l10n.editLoopLabel));

      expect(find.text(l10n.editLoopAll), findsOneWidget);
    });

    testWidgets('draws only the squares again that look different', (
      tester,
    ) async {
      await open(tester);
      RenderObject wave(Finder square) => tester.renderObject(
        find.descendant(
          of: square,
          matching: find.byWidgetPredicate(
            (widget) => widget is CustomPaint && widget.painter is WavePainter,
          ),
        ),
      );
      final waves = {
        for (final name in ['Drums', 'Bass', 'Guitar'])
          for (final part in ['Verse 1', 'Verse 2'])
            for (final number in [1, 2])
              '$name $part $number': wave(square(name, part, number)),
      };
      await tap(tester, square('Drums', 'Verse 1', 1));
      await tap(tester, find.text(l10n.editEveryPart('Verse')));
      final drawn = <RenderObject>{};
      debugOnProfilePaint = drawn.add;
      await tap(tester, button(l10n.editFadeOut));
      debugOnProfilePaint = null;

      expect(
        [
          for (final MapEntry(:key, :value) in waves.entries)
            if (drawn.contains(value)) key,
        ],
        [
          'Drums Verse 1 1',
          'Drums Verse 1 2',
          'Drums Verse 2 1',
          'Drums Verse 2 2',
        ],
      );
    });

    testWidgets('builds only the columns that show, and follows the music', (
      tester,
    ) async {
      await open(tester, size: const Size(390, 844));
      expect(square('Drums', 'Verse 1', 1), findsOneWidget);
      expect(square('Guitar', 'Outro', 1), findsNothing);

      await tap(tester, find.text(l10n.play));
      edits.heardAt(12.1);
      await tester.pumpAndSettle();

      expect(square('Guitar', 'Outro', 1), findsOneWidget);
      expect(square('Drums', 'Verse 1', 1), findsNothing);
    });

    testWidgets('zooms in and out again', (tester) async {
      await open(tester);
      final before = tester.getSize(square('Drums', 'Verse 1', 1)).width;

      await tap(tester, find.bySemanticsLabel(l10n.editZoomIn));
      expect(
        tester.getSize(square('Drums', 'Verse 1', 1)).width,
        greaterThan(before * 1.4),
      );
      for (var i = 0; i < 3; i++) {
        await tap(tester, find.bySemanticsLabel(l10n.editZoomIn));
      }
      // As far as it goes, and all the way back.
      for (var i = 0; i < 4; i++) {
        await tap(tester, find.bySemanticsLabel(l10n.editZoomOut));
      }
      expect(tester.getSize(square('Drums', 'Verse 1', 1)).width, before);
    });

    testWidgets('shows the columns after zooming out at the end', (
      tester,
    ) async {
      await open(tester);
      for (var i = 0; i < 4; i++) {
        await tap(tester, find.bySemanticsLabel(l10n.editZoomIn));
      }
      await tester.drag(
        square('Drums', 'Verse 1', 1).first,
        const Offset(-20000, 0),
      );
      await tester.pumpAndSettle();
      expect(square('Guitar', 'Outro', 1), findsOneWidget);

      for (var i = 0; i < 4; i++) {
        await tap(tester, find.bySemanticsLabel(l10n.editZoomOut));
      }
      expect(square('Drums', 'Verse 1', 1), findsOneWidget);
      expect(square('Guitar', 'Outro', 1), findsOneWidget);
    });

    for (final (what, pick, isFollowed) in [
      ('all of it', null, true),
      ('one part', 'Intro', false),
    ]) {
      testWidgets('${isFollowed ? 'follows' : 'does not follow'} the music '
          'that loops $what', (tester) async {
        await open(tester, size: const Size(390, 844));
        if (pick != null) await tap(tester, find.bySemanticsLabel(pick));
        await tester.tap(find.bySemanticsLabel(l10n.editLoopLabel));
        await tap(tester, find.text(l10n.play));
        edits.heardAt(12.1);
        await tester.pumpAndSettle();

        expect(
          square('Guitar', 'Outro', 1),
          isFollowed ? findsOneWidget : findsNothing,
        );
      });
    }

    testWidgets('keeps room for the scope and the way out beside a long name', (
      tester,
    ) async {
      final drawn = drawnEdit();
      edits.edit = drawn.copyWith(
        tracks: [
          EditTrack(
            name: 'Acoustic guitar with octave pedal and a long reverb',
            channel: 0,
            lanes: drawn.tracks.first.lanes,
          ),
          ...drawn.tracks.skip(1),
        ],
      );
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await open(tester, size: const Size(900, 834));
      await tap(tester, square(edits.edit!.tracks.first.name, 'Verse 1', 1));

      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel(l10n.editDone).hitTestable(), findsOne);
      expect(
        tester.getSize(find.byType(CompanionSegmented<EditScope>)).width,
        greaterThan(250),
      );
    });

    testWidgets('has targets of 44, also on a phone', (tester) async {
      final handle = tester.ensureSemantics();
      await open(tester, size: const Size(390, 844));
      await tap(tester, square('Drums', 'Verse 1', 1));

      await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      handle.dispose();
    });

    for (final size in const [Size(1194, 834), Size(390, 844)]) {
      testWidgets('holds with large text at $size', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await open(tester, size: size);
        await tap(tester, square('Drums', 'Verse 1', 1));

        expect(tester.takeException(), isNull);
      });
    }

    group('of a take without loops', () {
      setUp(
        () => edits = ScriptedEdits(edit: looseEdit(), pictureOf: drawnPicture),
      );

      testWidgets('trims it with a finger', (tester) async {
        await open(tester);
        final start = tester.getRect(find.bySemanticsLabel(l10n.takesStartsAt));
        // The grip goes with the finger. The line ends up in the middle.
        await tester.dragFrom(
          start.centerLeft + const Offset(20, 0),
          const Offset(300, 0),
        );
        await tester.pumpAndSettle();

        expect(edits.saved, hasLength(1));
        final column = edits.saved.single.columns.single;
        expect(column.start, greaterThan(20 * rate));
        expect(column.start + column.length, 13 * round);
      });

      testWidgets('trims it as far as a finger that drifts far down', (
        tester,
      ) async {
        await open(tester);
        Future<int> trim(Offset drift) async {
          final start = tester.getRect(
            find.bySemanticsLabel(l10n.takesStartsAt),
          );
          final finger = await tester.startGesture(
            start.centerLeft + const Offset(20, 0),
          );
          await finger.moveBy(const Offset(5, 0));
          await finger.moveBy(const Offset(200, 0) + drift);
          await finger.up();
          await tester.pumpAndSettle();
          return edits.saved.last.columns.single.start;
        }

        final straight = await trim(Offset.zero);
        await tap(tester, find.bySemanticsLabel(l10n.undo));

        expect(await trim(const Offset(0, 300)), straight);
        expect(straight, greaterThan(0));
      });

      testWidgets('keeps the line at its place while it is trimmed', (
        tester,
      ) async {
        await open(tester);
        double line() =>
            tester.widget<Playhead>(find.byType(Playhead)).position.value!;
        edits
          ..heardAt(.75)
          ..heardAt(null);
        await tester.pumpAndSettle();
        expect(line(), .75);

        final start = tester.getRect(find.bySemanticsLabel(l10n.takesStartsAt));
        await tester.dragFrom(
          start.centerLeft + const Offset(20, 0),
          const Offset(300, 0),
        );
        await tester.pumpAndSettle();
        expect(edits.saved.single.columns.single.start, greaterThan(0));
        expect(line(), closeTo(.75, .001));

        await tap(tester, find.bySemanticsLabel(l10n.undo));
        expect(line(), closeTo(.75, .001));
      });

      testWidgets('trims it with a screen reader', (tester) async {
        final handle = tester.ensureSemantics();
        await open(tester);
        final node = tester.getSemantics(
          find.bySemanticsLabel(l10n.takesEndsAt),
        );
        expect(node.value, '2:10');

        node.owner!.performAction(node.id, SemanticsAction.decrease);
        await tester.pumpAndSettle();

        final column = edits.saved.single.columns.single;
        expect(column.length, 13 * round * 95 ~/ 100);
        handle.dispose();
      });

      testWidgets('balances its tracks', (tester) async {
        await open(tester);
        await tester.drag(
          find.bySemanticsLabel(l10n.levelOf('Voice')),
          const Offset(0, 40),
        );
        await tester.pumpAndSettle();

        final [guitar, voice] = edits.saved.single.tracks;
        expect(guitar.level, 1);
        expect(voice.level, lessThan(1));
      });
    });
  });
}
