import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/common/explain.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/sound/board/board_popovers.dart';
import 'package:segno/settings/view/setup_kit.dart';

import '../helpers/helpers.dart';

void main() {
  const title = 'New takes start';
  const text = 'A recording waits for this moment.';
  final mark = find.byKey(const Key('explain_$title'));
  final bubble = find.byKey(const Key('explain_bubble'));

  Future<List<String>> pump(
    WidgetTester tester, {
    String title = title,
    String? explain = text,
    Locale? locale,
    bool largeText = false,
    double top = 500,
  }) async {
    final pressed = <String>[];
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpApp(
      Scaffold(
        body: Stack(
          children: [
            Positioned(
              left: 24,
              top: top,
              width: 616,
              child: SetupBlock(
                title: title,
                explain: explain,
                children: [
                  SetupButton(
                    key: const Key('control'),
                    label: 'At once',
                    onTap: () => pressed.add('control'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      locale: locale,
      largeText: largeText,
    );
    return pressed;
  }

  testWidgets('a tap opens the bubble clear of the setting, and a tap '
      'anywhere closes it and does nothing else', (tester) async {
    final pressed = await pump(tester);
    expect(bubble, findsNothing);

    await tester.tap(mark);
    await tester.pumpAndSettle();
    expect(find.text(text), findsOneWidget);
    final setting = tester.getRect(find.byType(SetupCard));
    expect(tester.getRect(bubble).overlaps(setting), isFalse);
    expect(tester.getRect(bubble).bottom, lessThan(setting.top));

    await tester.tapAt(tester.getCenter(find.byKey(const Key('control'))));
    await tester.pumpAndSettle();
    expect(bubble, findsNothing);
    expect(pressed, isEmpty);
  });

  testWidgets('near the top the bubble opens under the setting', (
    tester,
  ) async {
    await pump(tester, top: 40);
    await tester.tap(mark);
    await tester.pumpAndSettle();
    expect(
      tester.getRect(bubble).top,
      greaterThan(tester.getRect(find.byType(SetupCard)).bottom),
    );
  });

  testWidgets('the mark takes a finger 64 by 56 and moves nothing', (
    tester,
  ) async {
    await pump(tester, explain: null);
    expect(mark, findsNothing);
    final card = tester.getRect(find.byType(SetupCard));
    final words = tester.getRect(find.text(title));
    final control = tester.getRect(find.byKey(const Key('control')));

    await pump(tester);
    expect(tester.getRect(find.byType(SetupCard)), card);
    expect(tester.getRect(find.text(title)), words);
    expect(tester.getRect(find.byKey(const Key('control'))), control);
    final touch = tester.getRect(mark);
    expect(touch.size, const Size(64, 56));
    for (final corner in [
      touch.topLeft + const Offset(1, 1),
      touch.bottomRight - const Offset(1, 1),
    ]) {
      await tester.tapAt(corner);
      await tester.pumpAndSettle();
      expect(bubble, findsOneWidget);
      await tester.tapAt(const Offset(1800, 1000));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('the encoder opens and closes it, and a turn or Escape closes '
      'it', (tester) async {
    await pump(tester);
    final node = Focus.of(
      tester.element(find.descendant(of: mark, matching: find.text('?'))),
    )..requestFocus();
    await tester.pump();
    void push() => Actions.invoke(node.context!, const ActivateIntent());

    for (final intent in const [
      StageEncoderPressIntent(),
      StageEncoderTurnIntent(1),
    ]) {
      push();
      await tester.pumpAndSettle();
      expect(bubble, findsOneWidget);
      Actions.invoke(FocusManager.instance.primaryFocus!.context!, intent);
      await tester.pumpAndSettle();
      expect(bubble, findsNothing);
      expect(node.hasPrimaryFocus, isTrue);
    }

    push();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(bubble, findsNothing);
    expect(node.hasPrimaryFocus, isTrue);

    push();
    await tester.pumpAndSettle();
    FocusManager.instance.primaryFocus!.nextFocus();
    await tester.pumpAndSettle();
    expect(bubble, findsNothing);
  });

  testWidgets('a bubble opened by touch closes with the menu it is in', (
    tester,
  ) async {
    Future<void> menu({required bool open}) => tester.pumpApp(
      Scaffold(
        body: Center(
          child: BoardPopover(
            open: open,
            origin: Alignment.topCenter,
            child: const BoardPopoverTitle(title, explain: text),
          ),
        ),
      ),
    );
    await menu(open: true);
    await tester.pumpAndSettle();
    await tester.tap(mark);
    await tester.pumpAndSettle();
    expect(bubble, findsOneWidget);
    await menu(open: false);
    await tester.pumpAndSettle();
    expect(find.byType(Explained), findsOneWidget);
    expect(bubble, findsNothing);
    expect(find.byKey(const Key('explain_scrim')), findsNothing);
  });

  testWidgets('a setting that stops being explained closes its bubble', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(mark);
    await tester.pumpAndSettle();
    await pump(tester, explain: null);
    await tester.pumpAndSettle();
    expect(bubble, findsNothing);
    await pump(tester);
    await tester.tap(mark);
    await tester.pumpAndSettle();
    expect(bubble, findsOneWidget);
  });

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('the longest title fits with its mark in $locale, large', (
      tester,
    ) async {
      final longest = lookupAppLocalizations(locale).setupLoopLayersTitle;
      await pump(tester, title: longest, locale: locale, largeText: true);
      final card = tester.getRect(find.byType(SetupCard));
      final drawn = tester.getRect(find.byKey(Key('explain_$longest')));
      expect(drawn.right, lessThan(card.right));
      expect(tester.takeException(), isNull);
    });
  }
}
