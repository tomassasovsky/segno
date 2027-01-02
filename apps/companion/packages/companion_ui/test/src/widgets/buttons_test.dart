import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';

void main() {
  late List<String> taps;

  void Function() tapped(String what) =>
      () => taps.add(what);

  group('The buttons', () {
    // How wide the words are counts here.
    setUpAll(loadInter);

    setUp(() => taps = []);

    testWidgets('of a stepper that is off do nothing', (tester) async {
      await tester.pumpLook(
        CompanionStepper(
          value: '4 bars',
          lessLabel: 'Fewer bars',
          moreLabel: 'More bars',
          isOff: true,
          onLess: tapped('less'),
          onMore: tapped('more'),
        ),
      );
      await tester.tap(find.bySemanticsLabel('Fewer bars'));
      await tester.tap(find.bySemanticsLabel('More bars'));

      expect(taps, isEmpty);
    });

    for (final size in const [Size(1194, 834), Size(390, 844)]) {
      testWidgets('are large enough for a finger at ${size.width}', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        tester.useScreen(size);
        await tester.pumpLook(
          Wrap(
            children: [
              CompanionButton(label: 'Go', onPressed: tapped('go')),
              CompanionButton(
                label: 'Start',
                large: true,
                icon: CompanionIcons.play,
                onPressed: tapped('start'),
              ),
              CompanionButton.icon(
                icon: CompanionIcons.close,
                label: 'Close',
                onPressed: tapped('close'),
              ),
              CompanionPlayButton(
                playing: false,
                label: 'Play',
                onPressed: tapped('play'),
              ),
              CompanionPill(label: 'Clean', onPressed: tapped('pill')),
              CompanionStepper(
                value: '96',
                caption: 'Tap',
                lessLabel: 'Slower',
                moreLabel: 'Faster',
                valueLabel: 'Tap the tempo',
                onLess: tapped('less'),
                onMore: tapped('more'),
                onValue: tapped('tempo'),
              ),
              ConsoleStatus(
                on: false,
                label: 'Segno is off',
                onTap: tapped('status'),
              ),
              CompanionSegmented<int>(
                segments: const {0: 'A', 1: 'B'},
                selected: 0,
                onSelected: (value) => taps.add('$value'),
              ),
            ],
          ),
        );

        await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));

        for (final label in [
          'Go',
          'Start',
          'Close',
          'Play',
          'Clean',
          'Slower',
          'Tap the tempo',
          'Faster',
          'Segno is off',
          'B',
        ]) {
          tester.semantics.tap(find.semantics.byLabel(label));
        }
        expect(taps, [
          'go',
          'start',
          'close',
          'play',
          'pill',
          'less',
          'tempo',
          'more',
          'status',
          '1',
        ]);
        semantics.dispose();
      });
    }

    testWidgets('have another ground on a card, to be seen there', (
      tester,
    ) async {
      Future<Color?> groundOf({required bool onCard}) async {
        await tester.pumpLook(
          CompanionSegmented<int>(
            segments: const {0: 'Loops', 1: 'Mix'},
            selected: 1,
            onCard: onCard,
            onSelected: (_) {},
          ),
        );
        final box = tester.widget<DecoratedBox>(
          find
              .descendant(
                of: find.byType(CompanionSegmented<int>),
                matching: find.byType(DecoratedBox),
              )
              .first,
        );
        return (box.decoration as BoxDecoration).color;
      }

      final elsewhere = await groundOf(onCard: false);
      expect(await groundOf(onCard: true), isNot(elsewhere));
    });

    testWidgets('of a few choices get narrower alike where they do not fit, '
        'and stay as high', (tester) async {
      Future<(Size, Size)> sizesIn(double width) async {
        await tester.pumpLook(
          SizedBox(
            width: width,
            child: Align(
              child: CompanionSegmented<int>(
                segments: const {0: 'Mix', 1: 'Inputs and outputs'},
                selected: 0,
                onSelected: (_) {},
              ),
            ),
          ),
        );
        final [short, long] = [
          for (final tap in find.byType(CompanionTap).evaluate()) tap.size!,
        ];
        return (short, long);
      }

      final (short, long) = await sizesIn(700);
      final (shorter, lessLong) = await sizesIn(
        (short.width + long.width) * .8,
      );

      expect(lessLong.width, lessThan(long.width));
      expect(
        lessLong.width / long.width,
        closeTo(shorter.width / short.width, .05),
      );
      expect(shorter.height, short.height);
      expect(lessLong.height, long.height);
    });

    testWidgets('of a few choices take no tap when there is nothing to choose '
        'now', (tester) async {
      await tester.pumpLook(
        const CompanionSegmented<int>(
          segments: {0: 'Forward', 1: 'Reverse'},
          selected: 0,
          onSelected: null,
        ),
      );

      for (final tap in tester.widgetList<CompanionTap>(
        find.byType(CompanionTap),
      )) {
        expect(tap.onTap, isNull);
      }
    });

    testWidgets('of many choices go on in another row, each row as wide as '
        'the card', (tester) async {
      final taps = <int>[];
      Future<List<Rect>> rowsIn(double width) async {
        await tester.pumpLook(
          Center(
            child: SizedBox(
              width: width,
              child: CompanionChoices<int>(
                choices: const {0: 'Guitar', 1: 'Vocal mic', 2: 'Keys'},
                chosen: const {0, 2},
                areToggles: true,
                onTap: taps.add,
              ),
            ),
          ),
        );
        return [
          for (final word in ['Guitar', 'Vocal mic', 'Keys'])
            tester.getRect(find.widgetWithText(CompanionTap, word)),
        ];
      }

      final [guitar, mic, keys] = await rowsIn(600);
      expect(guitar.top, mic.top);
      expect(mic.top, keys.top);
      expect(keys.right - guitar.left, closeTo(600, 12));

      final [first, second, third] = await rowsIn(200);
      expect(first.top, second.top);
      expect(third.top, greaterThan(second.top));
      expect(third.width, closeTo(second.right - first.left, 1));

      expect(
        [
          for (final tap in tester.widgetList<CompanionTap>(
            find.byType(CompanionTap),
          ))
            tap.toggled,
        ],
        [true, false, true],
      );
      await tester.tap(find.text('Keys'));
      expect(taps, [2]);
    });

    testWidgets(
      'share the whole width equally, or only what their words leave',
      (tester) async {
        Future<List<double>> widths({
          required bool even,
          double width = 400,
        }) async {
          await tester.pumpLook(
            Center(
              child: SizedBox(
                width: width,
                child: CompanionSegmented<int>(
                  segments: const {0: 'Never', 1: 'While recording'},
                  selected: 0,
                  expanded: true,
                  even: even,
                  onSelected: (_) {},
                ),
              ),
            ),
          );
          return [
            for (final word in ['Never', 'While recording'])
              tester.getSize(find.widgetWithText(CompanionTap, word)).width,
          ];
        }

        final [never, recording] = await widths(even: true);
        expect(never, recording);

        final [short, long] = await widths(even: false);
        expect(long, greaterThan(short));
        expect(short + long, closeTo(never + recording, .1));
        final [wideShort, wideLong] = await widths(even: false, width: 600);
        expect(wideShort - short, closeTo(100, 1));
        expect(wideLong - long, closeTo(100, 1));
      },
    );

    testWidgets('say whether they are on, chosen or out of use', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpLook(
        Column(
          children: [
            CompanionButton(label: 'Mute', on: true, onPressed: tapped('')),
            const CompanionButton(label: 'Undo', onPressed: null),
            CompanionSegmented<int>(
              segments: const {0: 'Loops', 1: 'Mix'},
              selected: 1,
              expanded: true,
              onSelected: (_) {},
            ),
          ],
        ),
      );

      expect(
        tester.getSemantics(find.text('Mute')),
        isSemantics(isButton: true, hasToggledState: true, isToggled: true),
      );
      expect(
        tester.getSemantics(find.text('Undo')),
        isSemantics(hasEnabledState: true, isEnabled: false),
      );
      expect(
        tester.getSemantics(find.text('Mix')),
        isSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(find.text('Loops')),
        isSemantics(isSelected: false),
      );
      semantics.dispose();
    });

    testWidgets('are pressed with the keyboard, which draws a ring', (
      tester,
    ) async {
      FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.automatic;
      await tester.pumpLook(
        Center(
          child: CompanionButton(label: 'Go', onPressed: tapped('go')),
        ),
      );
      final ring = find.byType(FocusRing);
      final blue = paints..rrect(color: CompanionColors().focus);

      expect(ring, isNot(blue));

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();

      expect(ring, blue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);

      expect(taps, ['go']);

      // A finger takes the ring away.
      await tester.tap(find.text('Go'));
      await tester.pumpAndSettle();

      expect(ring, isNot(blue));
    });
  });

  group('The tabs', () {
    const tabs = <CompanionTab>[
      (icon: CompanionIcons.mix, label: 'Mix'),
      (icon: CompanionIcons.songs, label: 'Songs'),
    ];

    for (final top in [true, false]) {
      testWidgets('${top ? 'above' : 'below'} the page open the one that is '
          'tapped', (tester) async {
        final semantics = tester.ensureSemantics();
        final opened = <int>[];
        tester.useScreen(top ? const Size(1280, 780) : const Size(390, 844));
        await tester.pumpLook(
          Align(
            alignment: Alignment.topCenter,
            child: top
                ? CompanionTopTabs(
                    label: 'Pages',
                    tabs: tabs,
                    current: 0,
                    onOpen: opened.add,
                    trailing: const Text('on'),
                  )
                : CompanionBottomTabs(
                    label: 'Pages',
                    tabs: tabs,
                    current: 0,
                    onOpen: opened.add,
                  ),
          ),
        );
        await tester.tap(find.text('Songs'));
        await tester.tap(find.text('Mix'));

        expect(opened, [1, 0]);
        expect(find.semantics.byLabel('Pages'), findsOne);
        expect(
          tester.getSemantics(find.text('Mix')),
          isSemantics(isSelected: true, isButton: true),
        );
        await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
        semantics.dispose();
      });
    }
  });
}
