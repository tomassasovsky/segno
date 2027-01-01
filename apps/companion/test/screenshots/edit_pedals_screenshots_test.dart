@Tags(['screenshots'])
library;

import 'package:companion/edit/edit.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/takes.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:takes_repository/takes_repository.dart';

import '../edit/drawn_edit.dart';
import '../edit/drawn_pedals.dart';
import '../edit/scripted_edits.dart';
import '../helpers/helpers.dart';
import '../playing/scripted_console.dart';

typedef _Page = ({
  ScriptedEdits edits,
  ScriptedTakes takes,
  ScriptedConsole console,
  AppLocalizations l10n,
});

/// The pedals of a track in the editor, with the take of the drawing.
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
    required Future<void> Function(_Page page) act,
    bool isLinked = true,
    KnownPedals? known,
    Locale locale = const Locale('en'),
  }) async {
    tester.useScreen(size);
    final edits = ScriptedEdits(edit: drawnMix(), pictureOf: drawnPicture);
    final console = ScriptedConsole()..say(StateKeys.shelf, drawnShelf);
    when(() => console.access).thenReturn(
      const ConsoleAccess(
        address: ConsoleAddress.pretend,
        consoleId: 'pretend',
        token: 'token',
      ),
    );
    if (!isLinked) {
      console.state = const ConsoleState(link: ConsoleLinkStatus.searching);
    }
    final takes = ScriptedTakes([
      drawnTake(dry: {keys}),
    ])..boards = drawnBoards;
    if (known != null) takes.known = known;
    await tester.pumpApp(
      BlocProvider(
        create: (_) => DownloadCubit(console: console, takes: takes),
        child: const CompanionGround(child: EditPage(takeId: 'take-1')),
      ),
      locale: locale,
      repositories: TestRepositories(
        console: console,
        edits: edits,
        takes: takes,
      ),
    );
    await tester.settle();
    await act((
      edits: edits,
      takes: takes,
      console: console,
      l10n: lookupAppLocalizations(locale),
    ));
    await tester.settle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(
        'goldens/edit-pedals-$name-${size.width.toInt()}x'
        '${size.height.toInt()}.png',
      ),
    );
  }

  /// Picks the guitar, or the voice that was played [live].
  Future<void> pick(
    WidgetTester tester,
    _Page page, {
    bool live = false,
  }) async {
    final track = find.bySemanticsLabel(
      live
          ? 'Voice, ${page.l10n.editTrackLive}'
          : 'Guitar, ${page.l10n.editTrackLoop}',
    );
    await tester.ensureVisible(track);
    await tester.settle();
    await tester.tap(track);
    await tester.settle();
  }

  /// Picks a track as [pick] does, and shows its pedals.
  Future<void> open(
    WidgetTester tester,
    _Page page, {
    bool live = false,
  }) async {
    await pick(tester, page, live: live);
    final button = find.text(page.l10n.editPedals);
    await tester.tap(
      button.evaluate().isEmpty
          ? find.bySemanticsLabel(page.l10n.editPedals)
          : button,
    );
    await tester.settle();
  }

  /// Plays, with the music at [column].
  Future<void> play(WidgetTester tester, _Page page, double column) async {
    await tester.tap(find.bySemanticsLabel(page.l10n.play).first);
    await tester.settle();
    page.edits.heardAt(column);
    await tester.settle();
  }

  /// Switches the chorus off, and waits until its new sound is asked for.
  Future<ScriptedRemade> change(WidgetTester tester, _Page page) async {
    await tester.tap(find.bySemanticsLabel('Chorus'));
    await tester.settle(after: const Duration(milliseconds: 600));
    return page.takes.fetches.last;
  }

  for (final size in const [
    Size(960, 1500),
    Size(1500, 960),
    Size(1194, 834),
    Size(1024, 768),
    Size(768, 1024),
    Size(390, 844),
    Size(844, 390),
    Size(667, 375),
  ]) {
    final name = '${size.width.toInt()}x${size.height.toInt()}';

    testWidgets('the button at $name', (tester) async {
      await render(
        tester,
        '1-button',
        size: size,
        act: (page) => pick(tester, page),
      );
    }, skip: !rendersScreenshots);

    testWidgets('open while it plays at $name', (tester) async {
      await render(
        tester,
        '2-open',
        size: size,
        act: (page) async {
          await open(tester, page);
          await play(tester, page, 4.4);
        },
      );
    }, skip: !rendersScreenshots);

    testWidgets('every knob at $name', (tester) async {
      await render(
        tester,
        '2-knobs',
        size: size,
        act: (page) async {
          await open(tester, page);
          await tester.tap(
            find.bySemanticsLabel(page.l10n.soundsEveryKnob('Chorus')),
          );
        },
      );
    }, skip: !rendersScreenshots);

    testWidgets('a new sound on its way at $name', (tester) async {
      await render(
        tester,
        '3-coming',
        size: size,
        act: (page) async {
          await open(tester, page);
          final fetch = await change(tester, page);
          page.edits.here[fetch.name] = {0, 1, 2, 3, 4};
          fetch.at(RemadeStep.coming, here: 5);
        },
      );
    }, skip: !rendersScreenshots);

    testWidgets('done at $name', (tester) async {
      await render(
        tester,
        '4-done',
        size: size,
        act: (page) async {
          await open(tester, page);
          final fetch = await change(tester, page);
          page.edits.here[fetch.name] = {for (var i = 0; i < 13; i++) i};
          fetch.at(RemadeStep.whole, here: 13);
        },
      );
    }, skip: !rendersScreenshots);

    testWidgets('no console at $name', (tester) async {
      await render(
        tester,
        '5-no-console',
        size: size,
        isLinked: false,
        known: KnownPedals(taken: drawnBoards),
        act: (page) => open(tester, page),
      );
    }, skip: !rendersScreenshots);

    testWidgets('the console records at $name', (tester) async {
      await render(
        tester,
        '5-recording',
        size: size,
        act: (page) async {
          await open(tester, page);
          (await change(tester, page)).at(RemadeStep.recording);
        },
      );
    }, skip: !rendersScreenshots);

    testWidgets('a track that was played live at $name', (tester) async {
      await render(
        tester,
        'live',
        size: size,
        act: (page) => open(tester, page, live: true),
      );
    }, skip: !rendersScreenshots);

    testWidgets('before a foot pressed it at $name', (tester) async {
      await render(
        tester,
        'foot',
        size: size,
        act: (page) => open(tester, page),
      );
    }, skip: !rendersScreenshots);
  }

  for (final size in const [Size(960, 1500), Size(390, 844)]) {
    final name = '${size.width.toInt()}x${size.height.toInt()}';

    testWidgets('no console yet at $name', (tester) async {
      await render(
        tester,
        'never-seen',
        size: size,
        isLinked: false,
        act: (page) => open(tester, page),
      );
    }, skip: !rendersScreenshots);

    testWidgets('in Spanish at $name', (tester) async {
      await render(
        tester,
        'es',
        size: size,
        locale: const Locale('es'),
        act: (page) async {
          await open(tester, page);
          await change(tester, page);
        },
      );
    }, skip: !rendersScreenshots);
  }
}
