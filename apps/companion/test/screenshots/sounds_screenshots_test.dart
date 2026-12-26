@Tags(['screenshots'])
library;

import 'package:companion/app/app.dart';
import 'package:companion/app/app_tab.dart';
import 'package:companion/sounds/board/sound_board.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_art/pedal_art.dart';

import '../connect/test_console.dart';
import '../helpers/helpers.dart';
import '../sounds/pump_sounds.dart';

const _all = [
  Size(1194, 834),
  Size(1500, 960),
  Size(1280, 800),
  Size(1024, 768),
  Size(768, 1024),
  Size(440, 956),
  Size(390, 844),
];
const _two = [Size(1194, 834), Size(390, 844)];

typedef _Act = Future<void> Function(WidgetTester tester, TestConsole console);

void main() {
  setUpAll(() async {
    if (rendersScreenshots) await loadScreenshotFonts();
  });

  void shows(
    String name, {
    _Act? act,
    List<Size> sizes = _two,
    String? locale,
  }) {
    for (final size in sizes) {
      final at = '$name-${size.width.toInt()}x${size.height.toInt()}';
      testWidgets(at, (tester) async {
        tester.useScreen(size);
        if (locale != null) {
          tester.platformDispatcher.localesTestValue = [Locale(locale)];
          addTearDown(tester.platformDispatcher.clearLocalesTestValue);
        }
        await tester.runAsync(
          () => FxStompTextures.instance.load(onError: (_, _) {}),
        );
        final console = TestConsole(isKnown: true, tab: AppTab.sounds);
        await tester.pumpAppThatPlays(console.repositories);
        await act?.call(tester, console);
        await tester.pumpASecond();
        await expectLater(
          find.byType(App),
          matchesGoldenFile('goldens/sounds-$at.png'),
        );
        await console.close(tester);
      }, skip: !rendersScreenshots);
    }
  }

  SoundsCubit cubit(WidgetTester tester) =>
      tester.element(find.byType(SoundBoard)).read<SoundsCubit>();

  shows('input', sizes: _all);
  shows(
    'track',
    sizes: _all,
    act: (tester, _) async => cubit(tester).choose(const BoardPlace.track(0)),
  );
  shows(
    'plugin',
    act: (tester, console) async {
      cubit(tester).choose(const BoardPlace.track(0));
      console.repository
          .send(const LoadSound(spot: 'track:0', sound: 'mine-1'))
          .ignore();
    },
  );
  shows(
    'no-pedals',
    act: (tester, _) async => cubit(tester).choose(const BoardPlace.track(5)),
  );
  shows(
    'two-inputs',
    act: (tester, console) async {
      cubit(tester).choose(const BoardPlace.track(4));
      console.repository
          .send(const SetInputRecords(input: 1, channel: 4, on: true))
          .ignore();
    },
  );
  shows(
    'chosen-last',
    sizes: const [Size(390, 844)],
    act: (tester, _) async => cubit(tester).choose(const BoardPlace.track(6)),
  );
  shows(
    'muted-effects-off',
    act: (tester, _) async => cubit(tester)
      ..switchMute()
      ..switchEffects(),
  );
  shows(
    'speaker',
    sizes: const [Size(390, 844), Size(440, 956)],
    act: (tester, _) async {
      await tester.drag(find.byType(SoundBoard), const Offset(-1500, 0));
    },
  );
  shows('es', locale: 'es');

  // The buttons of the dialogs, which open in a later part.
  for (final (name, channel) in const [('buttons', 0), ('empty', 5)]) {
    testWidgets(name, (tester) async {
      tester.useScreen(const Size(1194, 600));
      await tester.runAsync(
        () => FxStompTextures.instance.load(onError: (_, _) {}),
      );
      final console = pretendConsole()..show(CompanionPage.sounds);
      console.connect(ConsoleAddress.pretend).ignore();
      await tester.pumpApp(
        CompanionGround(
          child: BlocProvider(
            create: (context) =>
                SoundsCubit(console: context.read<ConsoleRepository>()),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: SoundBoard(onAdd: () {}, onAllKnobs: (_) {}),
            ),
          ),
        ),
        repositories: TestRepositories(console: console),
      );
      await tester.pumpASecond();
      cubit(tester).choose(BoardPlace.track(channel));
      await tester.pumpASecond();
      await expectLater(
        find.byType(SoundBoard),
        matchesGoldenFile('goldens/sounds-$name.png'),
      );
      await console.close();
      await tester.pump(const Duration(seconds: 8));
    }, skip: !rendersScreenshots);
  }
}
