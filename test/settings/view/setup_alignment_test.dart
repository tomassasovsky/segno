import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/loop_settings/loop_block_layout.dart';
import 'package:segno/settings/appearance/view/appearance_page.dart';
import 'package:segno/settings/view/displays_settings_page.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/settings/view/storage_settings_page.dart';
import 'package:segno/theme/app_theme.dart';

import '../../helpers/text_fit.dart';
import 'destination_harness.dart';

Future<void> _pump(WidgetTester tester, Widget child) => tester.pumpWidget(
  MaterialApp(
    theme: AppTheme.neon,
    home: Scaffold(body: Center(child: child)),
  ),
);

/// The tick of the one option in the tree.
Rect _tick(WidgetTester tester) => tester.getRect(find.byType(SetupTickBadge));

void main() {
  setUpAll(loadBundledFonts);

  group('SetupOption', () {
    Future<void> option(
      WidgetTester tester, {
      required double height,
      String? sub,
      Widget? picture,
    }) => _pump(
      tester,
      SizedBox(
        width: 300,
        height: height,
        child: SetupOption(
          label: 'Internal',
          sub: sub,
          picture: picture,
          selected: true,
          onTap: () {},
        ),
      ),
    );

    for (final height in <double>[64, 72, 80]) {
      testWidgets('a $height px card centres the tick on its only label', (
        tester,
      ) async {
        await option(tester, height: height);
        expect(
          _tick(tester).center.dy,
          moreOrLessEquals(
            tester.getRect(find.text('Internal')).center.dy,
            epsilon: 0.5,
          ),
        );
      });
    }

    testWidgets('a card as tall as its content centres both', (tester) async {
      await _pump(
        tester,
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [SetupOption(label: '4/4', selected: true, onTap: () {})],
        ),
      );
      final card = tester.getRect(find.byType(SetupOption)).center.dy;
      expect(_tick(tester).center.dy, moreOrLessEquals(card, epsilon: 0.5));
      expect(
        tester.getRect(find.text('4/4')).center.dy,
        moreOrLessEquals(card, epsilon: 0.5),
      );
    });

    testWidgets('a tall card, a sub and a picture keep it in the corner', (
      tester,
    ) async {
      double top() =>
          _tick(tester).top - tester.getRect(find.byType(SetupOption)).top;
      await option(tester, height: 112);
      final corner = top();
      expect(corner, lessThan(16));
      await option(tester, height: 80, sub: '2.7 ms');
      expect(top(), corner);
      await option(
        tester,
        height: 112,
        picture: const SizedBox(width: 40, height: 40),
      );
      expect(top(), corner);
    });

    testWidgets('a label that shrinks leaves the picture level', (
      tester,
    ) async {
      await _pump(
        tester,
        SizedBox(
          width: 420,
          height: 112,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final label in ['Bar', 'A far longer label than fits'])
                Expanded(
                  child: SetupOption(
                    label: label,
                    picture: SizedBox(key: Key(label), width: 40, height: 40),
                    selected: false,
                    onTap: () {},
                  ),
                ),
            ],
          ),
        ),
      );
      expect(
        tester.getRect(find.byKey(const Key('Bar'))).top,
        tester
            .getRect(find.byKey(const Key('A far longer label than fits')))
            .top,
      );
    });
  });

  testWidgets("SetupFactRow: the last row's words sit where the others' do", (
    tester,
  ) async {
    await _pump(
      tester,
      const Row(
        children: [
          Expanded(
            child: SetupFactRow(label: 'Model', value: 'Segno'),
          ),
          Expanded(
            child: SetupFactRow(label: 'Serial', value: '42', last: true),
          ),
        ],
      ),
    );
    expect(
      tester.getRect(find.text('Serial')).top,
      tester.getRect(find.text('Model')).top,
    );
  });

  group('LoopBlockRow', () {
    Widget row(String? help) => SizedBox(
      width: 1200,
      height: 221,
      child: LoopBlockRow(
        children: [
          for (final (i, words) in [null, help, null].indexed)
            LoopBlockSpan(
              child: SetupBlock(
                title: 'Block $i',
                help: words,
                children: [LoopBlockFoot(child: SizedBox(key: Key('foot$i')))],
              ),
            ),
        ],
      ),
    );
    List<Rect> feet(WidgetTester tester) => [
      for (var i = 0; i < 3; i++) tester.getRect(find.byKey(Key('foot$i'))),
    ];

    testWidgets('controls start and end on the same lines, and follow the '
        'tallest head as it changes', (tester) async {
      void expectLevel() {
        final rects = feet(tester);
        for (final rect in rects) {
          expect(rect.top, rects.first.top);
          expect(rect.bottom, rects.first.bottom);
        }
      }

      await _pump(tester, row(null));
      expectLevel();
      expect(feet(tester).first.height, LoopBlockFoot.height);

      const line = 'Hear a bar before recording';
      await _pump(tester, row(line));
      expectLevel();
      final one = feet(tester).first.height;
      expect(one, lessThan(LoopBlockFoot.height));

      await _pump(tester, row('$line, and again after it, every single time'));
      expectLevel();
      expect(feet(tester).first.height, lessThan(one));

      await _pump(tester, row(null));
      expectLevel();
      expect(feet(tester).first.height, LoopBlockFoot.height);
    });
  });

  testWidgets('LoopBlockRow: controls stay level when the tallest head leaves '
      'less than one of them needs', (tester) async {
    await _pump(
      tester,
      SizedBox(
        width: 780,
        height: 221,
        child: LoopBlockRow(
          children: [
            LoopBlockSpan(
              child: SetupBlock(
                title: 'Length',
                help: 'one two three ' * 4,
                children: const [
                  LoopBlockFoot(child: SizedBox(key: Key('length'))),
                ],
              ),
            ),
            const LoopBlockSpan(
              child: SetupBlock(
                title: 'Plays',
                children: [LoopBlockFoot(child: SizedBox(key: Key('plays')))],
              ),
            ),
            const LoopBlockSpan(
              child: SetupBlock(
                title: 'Layers',
                children: [
                  LoopBlockFoot(
                    child: SizedBox(key: Key('layers'), height: 86),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    final plays = tester.getRect(find.byKey(const Key('plays')));
    final layers = tester.getRect(find.byKey(const Key('layers')));
    expect(layers.height, 86);
    expect(plays.top, layers.top);
    expect(plays.bottom, layers.bottom);
    // The block with the tall head has no more to give, and ends level.
    final length = tester.getRect(find.byKey(const Key('length')));
    expect(length.height, lessThan(86));
    expect(length.bottom, layers.bottom);
  });

  testWidgets('Storage: the help under USB drive and the words under Free up '
      'space share a line', (tester) async {
    await DestinationHarness().pump(tester, home: const StorageSettingsPage());
    await tester.pumpAndSettle();
    final usb = tester.widget<SetupBlock>(find.byKey(const Key('storage_usb')));
    expect(
      tester.getRect(find.byKey(const Key('storage_captures_sentence'))).top,
      moreOrLessEquals(tester.getRect(find.text(usb.help!)).top, epsilon: 1),
    );
  });

  testWidgets("Displays: Light sensor is level with its block's title", (
    tester,
  ) async {
    await DestinationHarness().pump(tester, home: const DisplaysSettingsPage());
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.text('Light sensor')).center.dy,
      moreOrLessEquals(
        tester.getRect(find.text('Console lights')).center.dy,
        epsilon: 1,
      ),
    );
  });

  testWidgets("Appearance: the title starts where every Setup page's does, "
      "and a bare option's check is level with its label", (tester) async {
    await DestinationHarness().pump(tester, home: const DisplaysSettingsPage());
    await tester.pumpAndSettle();
    final title = tester.getRect(find.text('Displays').first).left;
    await DestinationHarness().pump(tester, home: const AppearancePage());
    await tester.pumpAndSettle();
    expect(tester.getRect(find.text('Appearance').first).left, title);
    final option = find.ancestor(
      of: find.text('Level'),
      matching: find.byType(AppearanceOption),
    );
    expect(
      tester
          .getRect(
            find.descendant(of: option, matching: find.byType(AppearanceCheck)),
          )
          .center
          .dy,
      moreOrLessEquals(
        tester.getRect(find.text('Level')).center.dy,
        epsilon: 1,
      ),
    );
  });
}
