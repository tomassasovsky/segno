@Tags(['screenshots'])
library;

import 'package:companion/app/app.dart';
import 'package:companion/app/app_tab.dart';
import 'package:companion/loop/loop.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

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
  Size(844, 390),
];
const _two = [Size(1280, 800), Size(390, 844)];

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
        // A test draws them without their blur.
        debugDisableShadows = false;
        if (locale != null) {
          tester.platformDispatcher.localesTestValue = [Locale(locale)];
          addTearDown(tester.platformDispatcher.clearLocalesTestValue);
        }
        final console = TestConsole(isKnown: true, tab: AppTab.loop);
        await tester.pumpAppThatPlays(console.repositories);
        await act?.call(tester, console);
        await tester.pumpASecond();
        await expectLater(
          find.byType(App),
          matchesGoldenFile('goldens/loop-$at.png'),
        );
        debugDisableShadows = true;
        await console.close(tester);
      }, skip: !rendersScreenshots);
    }
  }

  LoopCubit cubit(WidgetTester tester) =>
      tester.element(find.byType(LoopView)).read<LoopCubit>();

  Future<void> toEnd(WidgetTester tester) => tester.drag(
    find
        .descendant(
          of: find.byType(LoopView),
          matching: find.byType(SingleChildScrollView),
        )
        .first,
    const Offset(0, -3000),
  );

  Future<void> toMiddle(WidgetTester tester) => tester.drag(
    find
        .descendant(
          of: find.byType(LoopView),
          matching: find.byType(SingleChildScrollView),
        )
        .first,
    const Offset(0, -430),
  );

  // What the drawing has set.
  Future<void> asDrawn(WidgetTester tester, TestConsole _) async {
    cubit(tester)
      ..setClickMode(ClickMode.recFirst)
      ..setTiming(RecordTiming.loopStart)
      ..setCountIn(1);
    await tester.pumpASecond();
  }

  shows('all', sizes: _all, act: asDrawn);
  shows('all-es', locale: 'es', act: asDrawn);
  shows(
    'all-end',
    act: (tester, console) async {
      await asDrawn(tester, console);
      await toEnd(tester);
    },
  );
  shows(
    'all-end-es',
    locale: 'es',
    act: (tester, console) async {
      await asDrawn(tester, console);
      await toEnd(tester);
    },
  );
  shows(
    'track',
    sizes: _all,
    act: (tester, console) async {
      await asDrawn(tester, console);
      cubit(tester)
        ..choose(3)
        ..setTiming(RecordTiming.quarter);
      await tester.pumpASecond();
      cubit(tester).setHasLength(hasLength: true);
    },
  );
  for (final locale in const [null, 'es']) {
    final language = locale == null ? '' : '-$locale';
    shows(
      'all-middle$language',
      locale: locale,
      act: (tester, console) async {
        await asDrawn(tester, console);
        await toMiddle(tester);
      },
    );
    shows(
      'track-end$language',
      locale: locale,
      act: (tester, console) async {
        cubit(tester)
          ..choose(3)
          ..setOnce(once: true)
          ..setFollows(follows: false)
          ..setQuantizeNote(LoopQuantizeNote.eighthTriplet);
        await tester.pumpASecond();
        await toEnd(tester);
      },
    );
  }
  shows(
    'other-states',
    act: (tester, _) async {
      cubit(tester)
        ..setOnSound(onSound: true)
        ..setHasLength(hasLength: true)
        ..turnFade(25)
        ..released();
      await tester.pumpASecond();
    },
  );
  shows(
    'signature',
    act: (tester, console) async {
      await asDrawn(tester, console);
      await tester.tap(find.text('4/4 time'));
    },
  );
  shows(
    'tempo',
    act: (tester, console) async {
      await asDrawn(tester, console);
      await tester.tap(find.bySemanticsLabel(RegExp('Type the tempo')));
    },
  );
  // The message is above the keyboard.
  shows(
    'tempo-range',
    act: (tester, console) async {
      await asDrawn(tester, console);
      tester.view.viewInsets = FakeViewPadding(
        bottom: tester.view.physicalSize.height * .4,
      );
      await tester.tap(find.bySemanticsLabel(RegExp('Type the tempo')));
      await tester.pumpASecond();
      await tester.enterText(find.byType(EditableText), '400');
      await tester.tap(
        find.descendant(
          of: find.byType(CompanionDialog),
          matching: find.text('Set'),
        ),
      );
    },
  );
}
