@Tags(['screenshots'])
library;

import 'package:companion/edit/edit.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../edit/drawn_edit.dart';
import '../edit/scripted_edits.dart';
import '../helpers/helpers.dart';

/// The editor with the take of the drawing.
void main() {
  setUpAll(() async {
    if (rendersScreenshots) await loadScreenshotFonts();
    // It would lie over the header.
    WidgetsApp.debugAllowBannerOverride = false;
  });

  Future<void> render(
    WidgetTester tester,
    String name, {
    required Size size,
    TakeEdit? edit,
    Locale locale = const Locale('en'),
    Future<void> Function(ScriptedEdits edits, AppLocalizations l10n)? act,
  }) async {
    tester.useScreen(size);
    final edits = ScriptedEdits(
      edit: edit ?? drawnEdit(),
      pictureOf: drawnPicture,
    );
    await tester.pumpApp(
      const CompanionGround(child: EditPage(takeId: 'take-1')),
      locale: locale,
      repositories: TestRepositories(
        edits: edits,
        takes: ScriptedTakes([
          drawnTake(dry: {keys}),
        ]),
      ),
    );
    await tester.pumpAndSettle();
    await act?.call(edits, lookupAppLocalizations(locale));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(
        'goldens/edit-$name-${size.width.toInt()}x'
        '${size.height.toInt()}.png',
      ),
    );
  }

  /// Picks the drums of the first verse everywhere, and their last bar.
  Future<void> pickBar(WidgetTester tester, AppLocalizations l10n) async {
    await tester.tap(
      find.bySemanticsLabel(l10n.editCell('Drums', 'Verse 1', 1)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.editEveryTime));
    await tester.tap(find.bySemanticsLabel(l10n.editBar(4)));
  }

  for (final size in const [
    Size(1194, 834),
    Size(1500, 960),
    Size(1280, 800),
    Size(1024, 768),
    Size(768, 1024),
    Size(440, 956),
    Size(390, 844),
  ]) {
    final name = '${size.width.toInt()}x${size.height.toInt()}';

    testWidgets('the take at $name', (tester) async {
      await render(tester, 'grid', size: size);
    }, skip: !rendersScreenshots);

    testWidgets('a bar of a square at $name', (tester) async {
      await render(
        tester,
        'bar',
        size: size,
        act: (_, l10n) => pickBar(tester, l10n),
      );
    }, skip: !rendersScreenshots);

    testWidgets('without loops at $name', (tester) async {
      await render(
        tester,
        'loose',
        size: size,
        edit: looseEdit(),
        act: (edits, l10n) async {
          await tester.dragFrom(
            tester
                    .getRect(find.bySemanticsLabel(l10n.takesStartsAt))
                    .centerLeft +
                const Offset(10, 0),
            const Offset(60, 0),
          );
        },
      );
    }, skip: !rendersScreenshots);
  }

  for (final size in const [Size(1194, 834), Size(390, 844)]) {
    final name = '${size.width.toInt()}x${size.height.toInt()}';

    testWidgets('one that was muted, while it plays, at $name', (tester) async {
      await render(
        tester,
        'dry',
        size: size,
        act: (edits, l10n) async {
          await tester.tap(find.text(l10n.play));
          await tester.pumpAndSettle();
          edits.heardAt(5);
          await tester.pumpAndSettle();
          await tester.tap(
            find.bySemanticsLabel(l10n.editCell('Keys', 'Verse 2', 1)),
          );
          await tester.pumpAndSettle();
          edits.heardAt(5.4);
        },
      );
    }, skip: !rendersScreenshots);

    testWidgets('one that was played live, in letters, at $name', (
      tester,
    ) async {
      await render(
        tester,
        'live',
        size: size,
        edit: drawnEdit(named: false),
        act: (_, l10n) => tester.tap(
          find.bySemanticsLabel(l10n.editCell('Voice', 'C', 1)).first,
        ),
      );
    }, skip: !rendersScreenshots);

    testWidgets('where nothing was played at $name', (tester) async {
      await render(
        tester,
        'nothing',
        size: size,
        act: (_, l10n) => tester.tap(
          find.bySemanticsLabel(l10n.editCell('Voice', 'Intro', 1)),
        ),
      );
    }, skip: !rendersScreenshots);

    testWidgets('in Spanish at $name', (tester) async {
      await render(
        tester,
        'es',
        size: size,
        locale: const Locale('es'),
        act: (_, l10n) => pickBar(tester, l10n),
      );
    }, skip: !rendersScreenshots);
  }
}
