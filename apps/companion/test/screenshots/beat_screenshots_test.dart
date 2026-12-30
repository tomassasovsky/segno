@Tags(['screenshots'])
library;

import 'package:companion/app/app_tab.dart';
import 'package:companion/app/view/app_tab_look.dart';
import 'package:companion/beat/beat.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../beat/beat_console.dart';
import '../helpers/helpers.dart';
import '../playing/playing_songs.dart';

/// The page between the tabs, as the shell has it.
class const _Framed() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final wide = context.isWide;
    final tabs = [
      for (final tab in AppTab.values) (icon: tab.icon, label: tab.label(l10n)),
    ];
    return CompanionGround(
      child: Column(
        children: [
          if (wide)
            CompanionTopTabs(
              label: l10n.tabsLabel,
              tabs: tabs,
              current: AppTab.beat.index,
              onOpen: (_) {},
              trailing: const SizedBox.shrink(),
            ),
          const Expanded(child: BeatPage()),
          if (!wide)
            CompanionBottomTabs(
              label: l10n.tabsLabel,
              tabs: tabs,
              current: AppTab.beat.index,
              onOpen: (_) {},
            ),
        ],
      ),
    );
  }
}

void main() {
  setUpAll(() async {
    if (rendersScreenshots) await loadScreenshotFonts();
    WidgetsApp.debugAllowBannerOverride = false;
  });

  BeatConsole drawn({List<KitInfo> kits = const [drumKit]}) =>
      BeatConsole(kits: kits)
        ..signature(playing: false)
        ..sessions(drawnSessions, current: 's1');

  Future<void> render(
    WidgetTester tester,
    String name, {
    required Size size,
    required BeatConsole console,
    Locale? locale,
    Future<void> Function()? act,
  }) async {
    tester.useScreen(size);
    final songs = await songsWith();
    await tester.pumpApp(
      BlocProvider(
        create: (_) => PlayingCubit(console: console, songs: songs),
        child: const _Framed(),
      ),
      locale: locale,
      repositories: TestRepositories(console: console, songs: songs),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await act?.call();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(
        'goldens/beat-$name-${size.width.toInt()}x${size.height.toInt()}.png',
      ),
    );
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> Function() open(WidgetTester tester, String caption) =>
      () async {
        await tester.tap(find.text(caption).last);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
      };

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

    testWidgets('a kit of the console at $name', (tester) async {
      await render(tester, 'drums', size: size, console: drawn());
    }, skip: !rendersScreenshots);

    testWidgets('a kit of samples at $name', (tester) async {
      await render(
        tester,
        'samples',
        size: size,
        console: drawn(kits: const [sampleKit]),
      );
    }, skip: !rendersScreenshots);
  }

  testWidgets('on a phone on its side', (tester) async {
    await render(tester, 'drums', size: const Size(844, 390), console: drawn());
  }, skip: !rendersScreenshots);

  for (final size in const [Size(1194, 834), Size(390, 844)]) {
    final name = '${size.width.toInt()}x${size.height.toInt()}';

    testWidgets('a pad that was just hit at $name', (tester) async {
      await render(
        tester,
        'hit',
        size: size,
        console: drawn(),
        act: () async {
          await tester.tap(find.text('Kick'));
          await tester.tap(find.text('Clap'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 20));
        },
      );
    }, skip: !rendersScreenshots);

    testWidgets('a locked signature and a muted kit at $name', (tester) async {
      await render(
        tester,
        'locked',
        size: size,
        console: drawn()
          ..signature(isLocked: true)
          ..input(32, muted: true),
      );
    }, skip: !rendersScreenshots);

    testWidgets('no kit at $name', (tester) async {
      await render(
        tester,
        'none',
        size: size,
        console: drawn(kits: const []),
      );
    }, skip: !rendersScreenshots);

    for (final (dialog, caption) in const [
      ('kit', 'Drums'),
      ('signature', 'Time signature'),
      ('click', 'Click'),
      ('timing', 'Record timing'),
    ]) {
      testWidgets('the $dialog dialog at $name', (tester) async {
        await render(
          tester,
          'dialog-$dialog',
          size: size,
          console: drawn(kits: const [drumKit, sampleKit]),
          act: open(tester, caption),
        );
      }, skip: !rendersScreenshots);
    }

    testWidgets('in Spanish at $name', (tester) async {
      await render(
        tester,
        'es',
        size: size,
        locale: const Locale('es'),
        console: drawn()
          ..click(timing: RecordTiming.sixteenth)
          ..signature(isLocked: true),
      );
    }, skip: !rendersScreenshots);
  }
}
