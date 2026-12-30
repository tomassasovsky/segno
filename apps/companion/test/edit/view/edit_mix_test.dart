import 'package:companion/edit/edit.dart';
import 'package:companion/edit/mix/edit_mix.dart';
import 'package:companion/edit/mix/mix_track.dart';
import 'package:companion/edit/mix/part_strip.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/helpers.dart';
import '../drawn_edit.dart';
import '../scripted_edits.dart';

void main() {
  group(EditMix, () {
    late ScriptedEdits edits;
    final l10n = lookupAppLocalizations(const Locale('en'));

    setUp(
      () => edits = ScriptedEdits(edit: drawnEdit(), pictureOf: drawnPicture),
    );

    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.tap(finder);
      await tester.settle();
    }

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
      await tap(tester, find.text(l10n.editMix));
    }

    Finder part(String label) => find.descendant(
      of: find.byType(PartStrip),
      matching: find.bySemanticsLabel(label),
    );

    LevelFader fader(WidgetTester tester, String track) => tester
        .widgetList<LevelFader>(find.byType(LevelFader))
        .firstWhere((fader) => fader.label == l10n.levelOf(track));

    testWidgets('has a fader, a place and a name for each track, and goes back '
        'to the loops', (tester) async {
      await open(tester);
      expect(find.byType(LevelFader), findsNWidgets(8));
      expect(find.byType(PanSlider), findsNWidgets(8));
      expect(find.bySemanticsLabel(l10n.editZoomIn), findsNothing);

      await tap(tester, find.text(l10n.editLoops));
      expect(find.byType(EditMix), findsNothing);
      expect(find.text(l10n.editHintSquares), findsOneWidget);
    });

    testWidgets('makes one step of each drag', (tester) async {
      await open(tester);
      await tester.drag(
        find.bySemanticsLabel(l10n.levelOf('Guitar')),
        const Offset(0, 80),
      );
      await tester.pumpAndSettle();
      await tester.drag(
        find.bySemanticsLabel(l10n.panOf('Guitar')),
        const Offset(40, 0),
      );
      await tester.pumpAndSettle();

      expect(edits.saved, hasLength(2));
      final EditTrack(:level, :pan) = edits.saved.last.tracks[guitar];
      expect(level, lessThan(1));
      expect(pan, greaterThan(0));

      await tap(tester, find.bySemanticsLabel(l10n.undo));
      expect(edits.saved.last.tracks[guitar].pan, 0);
      expect(edits.saved.last.tracks[guitar].level, level);
    });

    testWidgets('hears what is not muted, and only those that are alone', (
      tester,
    ) async {
      await open(tester);
      Finder column(int track) => find.byType(MixTrack).at(track);
      Finder alone(int track) => find.descendant(
        of: column(track),
        matching: find.text(l10n.editAlone),
      );
      List<String> words() => [
        for (var track = 0; track < 8; track++)
          for (final word in [l10n.trackOn, l10n.trackMuted, l10n.editWaiting])
            if (tester.any(
              find.descendant(of: column(track), matching: find.text(word)),
            ))
              word,
      ];

      await tap(tester, find.bySemanticsLabel(l10n.muteTrack('Drums')));
      await tap(tester, alone(guitar));
      await tap(tester, alone(keys));
      await tap(tester, alone(drums));
      expect(words(), [
        // Muted goes before alone.
        l10n.trackMuted,
        l10n.editWaiting,
        l10n.trackOn,
        l10n.trackOn,
        for (var track = 4; track < 8; track++) l10n.editWaiting,
      ]);
      expect(fader(tester, 'Bass').muted, isTrue);
      expect(fader(tester, 'Guitar').muted, isFalse);
      expect(edits.saved, hasLength(4));

      await tap(tester, find.bySemanticsLabel(l10n.unmuteTrack('Drums')));
      expect(words().first, l10n.trackOn);
    });

    testWidgets('runs the music through the loops that sound there', (
      tester,
    ) async {
      await open(tester);
      await tap(tester, find.text(l10n.play));
      edits.heardAt(0.25);
      await tester.pump();
      await tester.pump();

      final guitar = fader(tester, 'Guitar').loop!;
      expect((guitar.isPlaying, guitar.position()), (true, .25));
      // It comes in later, and is drawn all the same.
      final drums = fader(tester, 'Drums').loop!;
      expect(drums.isPlaying, isFalse);
      expect(drums.peaks.any((peak) => peak > 0), isTrue);

      edits.heardAt(1.5);
      await tester.pump();
      await tester.pump();
      final playing = fader(tester, 'Drums').loop!;
      expect((playing.isPlaying, playing.position()), (true, .5));

      await tap(tester, find.text(l10n.stop));
      expect(fader(tester, 'Drums').loop!.isPlaying, isFalse);
    });

    testWidgets('moves nothing without motion', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await open(tester);
      await tap(tester, find.text(l10n.play));
      edits.heardAt(0.25);
      await tester.settle();

      expect(fader(tester, 'Guitar').loop!.isPlaying, isTrue);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('goes to a part, and plays from there when it plays', (
      tester,
    ) async {
      await open(tester);
      await tap(tester, part('Chorus 1'));
      expect(find.text(l10n.takesPosition('0:30', '2:10')), findsOneWidget);
      expect(edits.played, isEmpty);

      await tap(tester, find.text(l10n.play));
      await tap(tester, part('Bridge'));
      expect(edits.played.map((play) => play.from), [3, 9]);
    });

    testWidgets('keeps the music in sight when the parts do not fit', (
      tester,
    ) async {
      final drawn = drawnEdit();
      edits.edit = drawn.copyWith(
        columns: [
          for (var part = 0; part < 60; part++)
            drawn.columns[part % 13].copyWith(part: part, name: 'P${part + 1}'),
        ],
      );
      await open(tester, size: const Size(390, 844));
      expect(tester.getSize(part('P1')).width, greaterThanOrEqualTo(44));
      expect(tester.getRect(part('P40')).left, greaterThan(390));

      await tap(tester, find.text(l10n.play));
      edits.heardAt(39.5);
      await tester.settle();
      expect(tester.getRect(part('P40')).left, inInclusiveRange(0, 390));
    });

    for (final (name, size) in const [
      ('tablet', Size(1194, 834)),
      ('phone', Size(390, 844)),
    ]) {
      testWidgets('has targets of 44 on a $name', (tester) async {
        final handle = tester.ensureSemantics();
        await open(tester, size: size);

        await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        handle.dispose();
      });

      testWidgets('holds large text and many tracks on a $name', (
        tester,
      ) async {
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final drawn = drawnEdit();
        edits = ScriptedEdits(
          edit: drawn.copyWith(
            tracks: [...drawn.tracks, ...drawn.tracks],
            columns: [
              for (final column in drawn.columns)
                column.copyWith(cells: [...column.cells, ...column.cells]),
            ],
          ),
          pictureOf: (track, {required dry}) =>
              drawnPicture(track % 8, dry: dry),
        );
        await open(tester, size: size);

        expect(tester.takeException(), isNull);
      });
    }
  });
}
