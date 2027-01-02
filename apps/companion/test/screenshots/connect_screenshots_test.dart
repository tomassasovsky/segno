@Tags(['screenshots'])
library;

import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:companion/app/app.dart';
import 'package:companion/app/app_tab.dart';
import 'package:companion/app/font_licenses.dart';
import 'package:companion/app/router/routes.dart';
import 'package:companion/connect/connect.dart';
import 'package:companion/connect/view/code_camera.dart';
import 'package:companion/mix/mix.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';

import '../connect/test_camera.dart';
import '../connect/test_console.dart';
import '../helpers/helpers.dart';

const _sizes = [
  Size(1194, 834),
  Size(1500, 960),
  Size(1280, 800),
  Size(1024, 768),
  Size(768, 1024),
  Size(440, 956),
  Size(390, 844),
];

const _found = [
  FoundConsole(name: 'segno-2', host: '192.168.1.34', port: 7346),
];

typedef _Act = Future<void> Function(WidgetTester tester, TestConsole console);

void main() {
  setUpAll(() async {
    if (rendersScreenshots) await loadScreenshotFonts();
  });

  void shows(
    String name, {
    required _Act act,
    TestConsole Function() console = _known,
    List<Size> sizes = const [Size(1194, 834), Size(390, 844)],
    TargetPlatform platform = TargetPlatform.android,
  }) {
    for (final size in sizes) {
      final at = '$name-${size.width.toInt()}x${size.height.toInt()}';
      testWidgets(
        at,
        (tester) async {
          tester.useScreen(size);
          final test = console();
          await tester.pumpWholeApp(repositories: test.repositories);
          await act(tester, test);
          await tester.settle();
          await expectLater(
            find.byType(App),
            matchesGoldenFile('goldens/connect-$at.png'),
          );
          await test.close(tester);
        },
        skip: !rendersScreenshots,
        variant: TargetPlatformVariant.only(platform),
      );
    }
  }

  // Over a page.

  shows('first', console: TestConsole.new, act: (_, _) async {});
  shows(
    'off',
    sizes: _sizes,
    act: (tester, console) async {
      console.link
        ..endLink()
        ..silent = true;
      await tester.pump(const Duration(seconds: 6));
    },
  );
  shows(
    'quiet',
    act: (tester, console) async {
      console.link.silent = true;
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      await tester.tapAt(const Offset(200, 300));
    },
  );
  shows(
    'connecting',
    console: () => _known()..link.delay = const Duration(seconds: 1),
    act: (_, _) async {},
  );
  for (final refusal in ConsoleRefusal.values) {
    shows(
      'refused-${refusal.name}',
      act: (tester, console) => console.refuse(tester, refusal),
    );
  }
  shows(
    'words-off',
    console: () => TestConsole(isKnown: true, tab: AppTab.words),
    act: (tester, console) async {
      console.link
        ..endLink()
        ..silent = true;
      await tester.pump(const Duration(seconds: 6));
    },
  );
  shows(
    'pretend',
    console: TestConsole.new,
    act: (tester, _) => tester.tap(find.text('Try it without a console')),
  );

  for (final size in const [Size(1194, 834), Size(390, 844)]) {
    final at = 'silent-${size.width.toInt()}x${size.height.toInt()}';
    testWidgets(at, (tester) async {
      tester.useScreen(size);
      final link = _MockLink();
      when(() => link.state).thenReturn(
        const LinkState(
          isReady: true,
          console: ConsoleState(link: ConsoleLinkStatus.online),
          hasValues: true,
          isSilent: true,
        ),
      );
      final repositories = TestRepositories();
      await tester.pumpApp(
        repositories: repositories,
        MultiBlocProvider(
          providers: [
            BlocProvider<LinkCubit>.value(value: link),
            BlocProvider(
              create: (_) => PlayingCubit(
                console: repositories.console,
                songs: repositories.songs,
              ),
            ),
          ],
          child: const LinkCover(
            needsConsole: true,
            isPlaying: true,
            child: MixPage(),
          ),
        ),
      );
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/connect-$at.png'),
      );
    }, skip: !rendersScreenshots);
  }

  // The page.

  shows(
    'list',
    sizes: _sizes,
    console: () => _known()..discovery.there = _found,
    act: (tester, console) async {
      console.link
        ..endLink()
        ..silent = true;
      await tester.pump(const Duration(seconds: 6));
      await _open(tester);
    },
  );
  shows(
    'on',
    console: () =>
        TestConsole(isKnown: true, tab: AppTab.words)..discovery.there = _found,
    // A phone has no such words, but the way there from the song.
    act: (tester, _) async => unawaited(
      const ConnectRoute().push<void>(
        tester.element(find.byType(Navigator).last),
      ),
    ),
  );
  shows('looking', console: TestConsole.new, act: (tester, _) => _open(tester));
  shows(
    'licences',
    console: TestConsole.new,
    act: (tester, _) async {
      registerFontLicenses();
      await _open(tester);
      await tester.ensureVisible(find.text('Licences'));
      await tester.tap(find.text('Licences'));
      await tester.settle();
      // They are read from the app's files.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(seconds: 1)),
      );
    },
  );
  shows(
    'none-found',
    console: TestConsole.new,
    platform: TargetPlatform.iOS,
    act: (tester, _) async {
      await _open(tester);
      await tester.pump(const Duration(seconds: 10));
    },
  );
  shows(
    'turned-off',
    console: () => TestConsole()..discovery.there = _found,
    act: (tester, console) async {
      console.link.silent = true;
      await _open(tester);
      await tester.tap(find.text('segno-2'));
    },
  );
  shows(
    'code',
    sizes: _sizes,
    console: () => TestConsole()..discovery.there = _found,
    act: (tester, _) => _askCode(tester),
  );
  shows(
    'code-half',
    console: () => TestConsole()..discovery.there = _found,
    act: (tester, _) async {
      await _askCode(tester);
      await typeCode(tester, '580');
    },
  );
  shows(
    'scan',
    sizes: _sizes,
    console: TestConsole.new,
    act: (tester, _) => _scan(tester, TestCamera()),
  );
  shows(
    'scan-found',
    console: () => TestConsole()..link.stall = Completer(),
    act: (tester, _) async {
      await _scan(tester, TestCamera());
      tester.widget<CodeCamera>(find.byType(CodeCamera)).onCode(_link.text);
    },
  );
  shows(
    'scan-old',
    console: () => TestConsole()
      ..link.consoleId = _link.consoleId
      ..link.pairRefusal = const WrongCode(),
    act: (tester, _) async {
      await _scan(tester, TestCamera());
      tester.widget<CodeCamera>(find.byType(CodeCamera)).onCode(_link.text);
    },
  );
  shows(
    'scan-forbidden',
    console: TestConsole.new,
    act: (tester, _) => _scan(tester, TestCamera()..forbid()),
  );
  for (final (name, refusal) in const [
    ('wrong', WrongCode()),
    ('closed', PairingClosed()),
    ('busy', SlowDown()),
  ]) {
    shows(
      'code-$name',
      console: () => TestConsole()
        ..discovery.there = _found
        ..link.pairRefusal = refusal,
      act: (tester, _) async {
        await _askCode(tester);
        await typeCode(tester, '482913');
      },
    );
  }
  shows(
    'pretend-card',
    console: TestConsole.new,
    sizes: const [Size(1194, 834)],
    act: (tester, _) async {
      await tester.tap(find.text('Try it without a console'));
      await tester.settle();
      await tester.tap(find.text('Not a real Segno'));
    },
  );
}

class _MockLink extends MockCubit<LinkState> implements LinkCubit;

TestConsole _known() => TestConsole(isKnown: true);

Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.text('Find my Segno'));
  await tester.settle();
}

Future<void> _askCode(WidgetTester tester) async {
  await _open(tester);
  await tester.tap(find.text('segno-2'));
  await tester.settle();
}

final _link = PairingLink(
  consoleId: 'a1' * 32,
  code: '482913',
  addresses: const [(host: '192.168.1.34', port: 7346)],
);

Future<void> _scan(WidgetTester tester, TestCamera camera) async {
  camera.install();
  addTearDown(camera.uninstall);
  await _open(tester);
  await camera.open(tester);
}
