@Tags(['screenshots'])
library;

import 'package:companion/app/app.dart';
import 'package:companion/app/app_tab.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/outputs/outputs.dart';
import 'package:companion/sounds/board/sound_board.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_art/pedal_art.dart';

import '../connect/test_console.dart';
import '../helpers/helpers.dart';
import '../outputs/routing.dart';
import '../sounds/pump_sounds.dart';
import '../sounds/sounds_console.dart';

const _all = [
  Size(1194, 834),
  Size(1500, 960),
  Size(1280, 800),
  Size(1024, 768),
  Size(768, 1024),
  Size(440, 956),
  Size(390, 844),
];
const _two = [Size(1280, 800), Size(390, 844)];

typedef _Act = Future<void> Function(WidgetTester tester, TestConsole console);

void main() {
  setUpAll(() async {
    if (rendersScreenshots) await loadScreenshotFonts();
  });

  void shoots(
    String name, {
    required Future<void> Function(WidgetTester tester, Size size) show,
    required List<Size> sizes,
  }) {
    for (final size in sizes) {
      final at = '$name-${size.width.toInt()}x${size.height.toInt()}';
      testWidgets(at, (tester) async {
        tester.useScreen(size);
        // A test draws them without their blur.
        debugDisableShadows = false;
        await tester.runAsync(
          () => FxStompTextures.instance.load(onError: (_, _) {}),
        );
        await show(tester, size);
      }, skip: !rendersScreenshots);
    }
  }

  Future<void> shot(WidgetTester tester, Finder what, String name, Size size) =>
      expectLater(
        what,
        matchesGoldenFile(
          'goldens/outputs-$name-${size.width.toInt()}x'
          '${size.height.toInt()}.png',
        ),
      );

  void shows(
    String name, {
    required _Act act,
    AppTab tab = AppTab.sounds,
    List<Size> sizes = _two,
    String? locale,
  }) => shoots(
    name,
    sizes: sizes,
    show: (tester, size) async {
      if (locale != null) {
        tester.platformDispatcher.localesTestValue = [Locale(locale)];
        addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      }
      final console = TestConsole(isKnown: true, tab: tab);
      await tester.pumpAppThatPlays(console.repositories);
      await act(tester, console);
      await tester.pumpASecond();
      await shot(tester, find.byType(App), name, size);
      debugDisableShadows = true;
      await console.close(tester);
    },
  );

  Future<void> tap(WidgetTester tester, Finder button) async {
    await tester.pumpASecond();
    await tester.ensureVisible(button.first);
    await tester.tap(button.first);
    await tester.pumpASecond();
  }

  void choose(WidgetTester tester, BoardPlace spot) =>
      tester.element(find.byType(SoundBoard)).read<SoundsCubit>().choose(spot);

  final l10n = lookupAppLocalizations(const Locale('en'));
  final button = find.byType(OutputsButton);
  final where = find.byType(PlaysInButton);

  shows(
    'table',
    tab: AppTab.mix,
    sizes: _all,
    act: (tester, _) => tap(tester, button),
  );
  shows(
    'table-end',
    tab: AppTab.mix,
    act: (tester, _) async {
      await tap(tester, button);
      await tester.ensureVisible(find.text(l10n.outputsClick));
    },
  );
  shows(
    'table-es',
    tab: AppTab.mix,
    locale: 'es',
    act: (tester, _) => tap(tester, button),
  );
  shows('where-input', sizes: _all, act: (tester, _) => tap(tester, where));
  shows(
    'where-track',
    act: (tester, _) async {
      choose(tester, const BoardPlace.track(3));
      await tap(tester, where);
    },
  );
  shows(
    'where-nobody',
    act: (tester, console) async {
      choose(tester, const BoardPlace.track(3));
      console.repository
          .send(const SetPlaysIn(source: 'track:3', output: 0, on: false))
          .ignore();
      await tap(tester, where);
    },
  );
  shows('where-input-es', locale: 'es', act: (tester, _) => tap(tester, where));
  for (final locale in ['en', 'es']) {
    shows(
      'where-track-armed-$locale',
      locale: locale,
      act: (tester, console) async {
        choose(tester, const BoardPlace.track(3));
        console.repository
            .send(const SetMonitorThrough(channel: 3, mode: .armed))
            .ignore();
        await tap(tester, where);
      },
    );
    // Two tracks play alone, and the chosen one is one of them.
    shows(
      'solo-$locale',
      sizes: _all,
      locale: locale,
      act: (tester, console) async {
        for (final channel in [0, 2]) {
          console.repository
              .send(SetTrackSolo(channel: channel, solo: true))
              .ignore();
        }
        choose(tester, const BoardPlace.track(0));
      },
    );
  }
  shows(
    'solo-silenced',
    act: (tester, console) async {
      console.repository
          .send(const SetTrackSolo(channel: 0, solo: true))
          .ignore();
      choose(tester, const BoardPlace.track(3));
    },
  );
  shows(
    'solo-mix',
    tab: AppTab.mix,
    act: (tester, console) async {
      console.repository
          .send(const SetTrackSolo(channel: 0, solo: true))
          .ignore();
    },
  );
  shows(
    'nowhere',
    act: (tester, console) async {
      choose(tester, const BoardPlace.track(3));
      console.repository
          .send(const SetPlaysIn(source: 'track:3', output: 0, on: false))
          .ignore();
      await tester.pumpASecond();
      await tester.ensureVisible(where);
    },
  );

  void withOutputs(String name, int count, {required WidgetBuilder dialog}) =>
      shoots(
        name,
        sizes: _two,
        show: (tester, size) async {
          final console = SoundsConsole()
            ..route(
              outputs: manyOutputs(count),
              plays: const {
                'input:0': [0, 1],
                'track:2': [],
              },
            );
          await tester.pumpSounds(
            console,
            size: size,
            view: Builder(builder: dialog),
          );
          await tester.pumpASecond();
          await shot(tester, find.byType(MaterialApp), name, size);
          debugDisableShadows = true;
        },
      );

  for (final count in [1, 3, 5, 8]) {
    withOutputs(
      'table-of-$count',
      count,
      dialog: (_) => const OutputsTableDialog(),
    );
  }
  withOutputs(
    'where-of-5',
    5,
    dialog: (_) => const WhereItPlaysDialog(source: PlaySource.input(0)),
  );
}
