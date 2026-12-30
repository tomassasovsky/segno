import 'package:companion/sounds/board/board_cables.dart';
import 'package:companion/sounds/board/moving_board.dart';
import 'package:companion/sounds/view/sounds_page.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';

import '../pump_sounds.dart';
import '../sounds_console.dart';

void main() {
  group(MovingBoard, () {
    late SoundsConsole console;

    setUp(() {
      console = SoundsConsole();
      console.clock.session(1);
    });

    const hold = Duration(milliseconds: 350);

    PedalInfo pedal(int number) => PedalInfo(
      slot: '$number',
      chain: 'input:0',
      look: 'Reverb',
      name: 'Pedal $number',
      plugin: false,
      controls: const [],
    );

    /// Puts pedals with the slots 0 to [count] on the board.
    void pedals(int count) {
      console
        ..board('input:0', [
          BoardRun(
            input: 0,
            chains: const ['input:0'],
            pedals: [for (var i = 0; i < count; i++) pedal(i)],
          ),
        ])
        ..knobs('input:0', on: {for (var i = 0; i < count; i++) '$i': true});
    }

    Future<void> open(
      WidgetTester tester, {
      Size size = const Size(1194, 700),
    }) => tester.pumpSounds(console, size: size);

    /// The console does what it is told, and says so before it answers. The
    /// moved pedal has the slot [as] from then.
    void obeys({String? as}) =>
        when(() => console.send(any())).thenAnswer((call) async {
          final move = call.positionalArguments.single as MovePedal;
          console.sent.add(move);
          final MovePedal(:slot, :index) = move;
          final pedals = [
            ...console
                .value<BoardInfo>(StateKeys.board('input:0'))!
                .runs
                .single
                .pedals,
          ];
          final moved = pedals.firstWhere((pedal) => pedal.slot == slot);
          pedals
            ..remove(moved)
            ..insert(
              index,
              PedalInfo(
                slot: as ?? slot,
                chain: moved.chain,
                look: moved.look,
                name: moved.name,
                plugin: moved.plugin,
                controls: moved.controls,
              ),
            );
          console.board('input:0', [
            BoardRun(input: 0, chains: const ['input:0'], pedals: pedals),
          ]);
          await Future<void>.delayed(const Duration(milliseconds: 8));
          return const CommandAnswer.ok();
        });

    Finder at(String slot) => find.byKey(ValueKey(('pedal', slot)));

    /// Where the pedal [slot] is drawn.
    double leftOf(WidgetTester tester, String slot) => tester
        .getRect(
          find.descendant(of: at(slot), matching: find.byType(Stack)).first,
        )
        .center
        .dx;

    /// The pedals from left to right.
    List<String> order(WidgetTester tester, List<String> slots) =>
        [...slots]
          ..sort((a, b) => leftOf(tester, a).compareTo(leftOf(tester, b)));

    Future<TestGesture> lift(WidgetTester tester, String slot) async {
      final finger = await tester.startGesture(tester.getCenter(at(slot)));
      await tester.pump(hold);
      await tester.pump(const Duration(milliseconds: 200));
      return finger;
    }

    bool isLifted(WidgetTester tester, String slot) =>
        tester
            .widget<AnimatedScale>(
              find
                  .descendant(
                    of: at(slot),
                    matching: find.byType(AnimatedScale),
                  )
                  .first,
            )
            .scale >
        1;

    group('a held pedal', () {
      testWidgets('lifts, the others make room, and it stays where the finger '
          'lets go', (tester) async {
        obeys();
        await open(tester);
        final [first, second] = [leftOf(tester, 'r'), leftOf(tester, 'd')];
        final finger = await lift(tester, 'r');
        expect(isLifted(tester, 'r'), isTrue);

        await finger.moveBy(Offset(second - first, 60));
        await tester.pump();
        expect(leftOf(tester, 'r'), closeTo(second, 1));
        await tester.pumpAndSettle();
        expect(leftOf(tester, 'd'), closeTo(first, 1));
        expect(console.sent, isEmpty);

        await finger.up();
        await tester.pumpAndSettle();
        expect(isLifted(tester, 'r'), isFalse);
        expect(order(tester, ['r', 'd']), ['d', 'r']);
        expect(console.sent, const [
          MovePedal(chain: 'input:0', slot: 'r', to: 'input:0', index: 1),
        ]);
      });

      testWidgets('slides into its place, and so do the others', (
        tester,
      ) async {
        obeys();
        await open(tester);
        final [first, second] = [leftOf(tester, 'r'), leftOf(tester, 'd')];
        final finger = await lift(tester, 'r');
        await finger.moveBy(Offset(second - first - 20, 0));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(leftOf(tester, 'd'), inExclusiveRange(first, second));

        await tester.pumpAndSettle();
        await finger.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        // The console answered meanwhile, which does not cut it short.
        expect(leftOf(tester, 'r'), inExclusiveRange(second - 20, second));
        await tester.pumpAndSettle();
      });

      testWidgets('has its cables go to the free place', (tester) async {
        await open(tester);
        final before = tester
            .widget<BoardCables>(find.byType(BoardCables))
            .plan
            .cables;
        final finger = await lift(tester, 'r');
        await finger.moveBy(const Offset(30, 0));
        await tester.pump();
        expect(
          tester.widget<BoardCables>(find.byType(BoardCables)).plan.cables,
          before,
        );
        await finger.up();
        await tester.pumpAndSettle();
      });

      testWidgets('that is let go where it was sends nothing', (tester) async {
        await open(tester);
        final finger = await lift(tester, 'r');
        await finger.moveBy(const Offset(400, 0));
        await tester.pump();
        await finger.moveBy(const Offset(-400, 0));
        await tester.pump();
        await finger.up();
        await tester.pumpAndSettle();
        expect(order(tester, ['r', 'd']), ['r', 'd']);
        expect(console.sent, isEmpty);
      });

      testWidgets('that did not move is not switched either', (tester) async {
        await open(tester);
        final finger = await lift(tester, 'r');
        await finger.up();
        await tester.pumpAndSettle();
        expect(console.sent, isEmpty);
      });

      testWidgets('goes back when the system takes the finger away', (
        tester,
      ) async {
        await open(tester);
        final finger = await lift(tester, 'r');
        await finger.moveBy(const Offset(400, 0));
        await tester.pump();
        await finger.cancel();
        await tester.pumpAndSettle();
        expect(order(tester, ['r', 'd']), ['r', 'd']);
        expect(console.sent, isEmpty);
      });

      testWidgets('goes back when the console refuses, as with the link lost '
          'while it is held', (tester) async {
        await open(tester);
        final finger = await lift(tester, 'r');
        await finger.moveBy(const Offset(400, 0));
        await tester.pump();
        console
          ..answer = ((_) => const CommandAnswer.refused(.failed))
          ..link(ConsoleLinkStatus.searching);
        await tester.pump();
        expect(isLifted(tester, 'r'), isTrue);
        await finger.up();
        await tester.pumpAndSettle();
        expect(console.sent, hasLength(1));
        expect(order(tester, ['r', 'd']), ['r', 'd']);
      });

      testWidgets('leaves the hand when it is taken off on the console', (
        tester,
      ) async {
        await open(tester);
        final finger = await lift(tester, 'r');
        await finger.moveBy(const Offset(100, 0));
        console.board('input:0', [
          const BoardRun(
            input: 0,
            chains: ['input:0'],
            pedals: [SoundsConsole.delay],
          ),
        ]);
        await tester.pump();
        await tester.pump();
        expect(at('r'), findsNothing);

        await finger.moveBy(const Offset(100, 0));
        await finger.up();
        await tester.pumpAndSettle();
        expect(console.sent, isEmpty);

        // Another one can be held after it.
        final next = await lift(tester, 'd');
        expect(isLifted(tester, 'd'), isTrue);
        await next.up();
        await tester.pumpAndSettle();
      });

      testWidgets('stays in the hand while another device puts the others in '
          'another order', (tester) async {
        pedals(4);
        await open(tester);
        final finger = await lift(tester, '0');
        await finger.moveBy(
          Offset(leftOf(tester, '1') - leftOf(tester, '0'), 0),
        );
        await tester.pumpAndSettle();
        console.board('input:0', [
          BoardRun(
            input: 0,
            chains: const ['input:0'],
            pedals: [pedal(0), pedal(3), pedal(2), pedal(1)],
          ),
        ]);
        await tester.pump();
        await tester.pumpAndSettle();
        expect(isLifted(tester, '0'), isTrue);
        expect(order(tester, ['0', '1', '2', '3']), ['3', '0', '2', '1']);

        await finger.up();
        await tester.pump();
        expect(console.sent, const [
          MovePedal(chain: 'input:0', slot: '0', to: 'input:0', index: 1),
        ]);
        await tester.pumpAndSettle();
      });

      testWidgets('leaves the hand when another session opens', (tester) async {
        await open(tester);
        final finger = await lift(tester, 'r');
        await finger.moveBy(const Offset(400, 0));
        await tester.pump();
        console.clock.session(2);
        await tester.pump();
        await tester.pump();
        expect(isLifted(tester, 'r'), isFalse);
        await finger.up();
        await tester.pumpAndSettle();
        expect(console.sent, isEmpty);
        expect(order(tester, ['r', 'd']), ['r', 'd']);
      });

      testWidgets('is the only one: a second finger lifts nothing', (
        tester,
      ) async {
        await open(tester);
        final finger = await lift(tester, 'r');
        final other = await lift(tester, 'd');
        expect(isLifted(tester, 'r'), isTrue);
        expect(isLifted(tester, 'd'), isFalse);
        await other.up();
        await finger.up();
        await tester.pumpAndSettle();
        expect(console.sent, isEmpty);
      });
    });

    testWidgets('slides the pedals into the order of the console', (
      tester,
    ) async {
      await open(tester);
      final [first, second] = [leftOf(tester, 'r'), leftOf(tester, 'd')];
      console.board('input:0', [
        const BoardRun(
          input: 0,
          chains: ['input:0'],
          pedals: [SoundsConsole.delay, SoundsConsole.reverb],
        ),
      ]);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(leftOf(tester, 'r'), inExclusiveRange(first, second));
      await tester.pumpAndSettle();
      expect(leftOf(tester, 'r'), closeTo(second, .1));
      expect(leftOf(tester, 'd'), closeTo(first, .1));
    });

    testWidgets('keeps sliding a pedal that got another slot from the '
        'console', (tester) async {
      obeys(as: 'new');
      await open(tester);
      final [first, second] = [leftOf(tester, 'r'), leftOf(tester, 'd')];
      final finger = await lift(tester, 'r');
      await finger.moveBy(Offset(second - first - 40, 0));
      await tester.pumpAndSettle();
      await finger.up();
      await tester.pump();
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(leftOf(tester, 'new'), inExclusiveRange(second - 40, second));
      await tester.pumpAndSettle();
      expect(leftOf(tester, 'new'), closeTo(second, .1));
    });

    group('with more pedals than fit', () {
      const phone = Size(390, 700);

      ScrollPosition scroll(WidgetTester tester) => tester
          .state<ScrollableState>(
            find.descendant(
              of: find.byType(MovingBoard),
              matching: find.byType(Scrollable),
            ),
          )
          .position;
      double scrolled(WidgetTester tester) => scroll(tester).pixels;
      double end(WidgetTester tester) => scroll(tester).maxScrollExtent;

      testWidgets('still scrolls under a finger that does not wait', (
        tester,
      ) async {
        pedals(8);
        await open(tester, size: phone);
        await tester.drag(at('0'), const Offset(-150, 0));
        await tester.pumpAndSettle();
        expect(scrolled(tester), greaterThan(50));
        expect(console.sent, isEmpty);
      });

      testWidgets('takes a held pedal along to the other end, and back', (
        tester,
      ) async {
        pedals(64);
        await open(tester, size: phone);
        final slots = [for (var i = 0; i < 64; i++) '$i'];
        final finger = await lift(tester, '0');
        final start = tester.getCenter(at('0'));
        await finger.moveTo(Offset(385, start.dy));
        for (var i = 0; i < 1500 && scrolled(tester) < end(tester); i++) {
          await tester.pump(const Duration(milliseconds: 40));
        }
        await tester.pump(const Duration(milliseconds: 300));
        expect(order(tester, slots).last, '0');
        final far = scrolled(tester);
        expect(far, greaterThan(1000));

        await finger.moveTo(Offset(5, start.dy));
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(scrolled(tester), lessThan(far));

        // In the middle it stands still.
        await finger.moveTo(Offset(195, start.dy));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 50));
        final still = scrolled(tester);
        await tester.pump(const Duration(milliseconds: 200));
        expect(scrolled(tester), still);
        await finger.up();
        await tester.pumpAndSettle();
        expect(console.sent, hasLength(1));
        expect(tester.takeException(), isNull);
      });
    });

    group('with reduced motion', () {
      for (final features in const [
        FakeAccessibilityFeatures(disableAnimations: true),
        FakeAccessibilityFeatures(reduceMotion: true),
      ]) {
        testWidgets('follows the finger and slides nothing: $features', (
          tester,
        ) async {
          tester.platformDispatcher.accessibilityFeaturesTestValue = features;
          addTearDown(
            tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
          );
          obeys();
          await open(tester);
          final [first, second] = [leftOf(tester, 'r'), leftOf(tester, 'd')];
          final finger = await lift(tester, 'r');
          expect(isLifted(tester, 'r'), isFalse);
          await finger.moveBy(Offset(second - first - 20, 0));
          await tester.pump();
          expect(leftOf(tester, 'r'), closeTo(second - 20, 1));
          expect(leftOf(tester, 'd'), closeTo(first, .1));
          await finger.up();
          await tester.pump();
          expect(leftOf(tester, 'r'), closeTo(second, .1));
          await tester.pumpAndSettle();
        });
      }
    });

    group('for a screen reader', () {
      testWidgets('moves a pedal without a drag, only to where it can go', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        pedals(3);
        await open(tester);
        const words = DefaultWidgetsLocalizations();
        final start = CustomSemanticsAction(label: words.reorderItemToStart);
        final left = CustomSemanticsAction(label: words.reorderItemLeft);
        final right = CustomSemanticsAction(label: words.reorderItemRight);
        final end = CustomSemanticsAction(label: words.reorderItemToEnd);

        SemanticsNode node(int number) => tester.getSemantics(
          find.bySemanticsLabel(RegExp('^Pedal $number')).first,
        );
        List<CustomSemanticsAction> actionsOf(int number) => [
          for (final id
              in node(number).getSemanticsData().customSemanticsActionIds ??
                  const <int>[])
            CustomSemanticsAction.getAction(id)!,
        ];
        expect(actionsOf(0), unorderedEquals([right, end]));
        expect(actionsOf(1), unorderedEquals([start, left, right, end]));
        expect(actionsOf(2), unorderedEquals([start, left]));

        for (final (action, index) in [
          (start, 0),
          (left, 0),
          (right, 2),
          (end, 2),
        ]) {
          // The console never confirms these, so each starts from the middle.
          console.sent.clear();
          node(1).owner!.performAction(
            node(1).id,
            SemanticsAction.customAction,
            CustomSemanticsAction.getIdentifier(action),
          );
          await tester.pumpAndSettle();
          expect(console.sent, [
            MovePedal(chain: 'input:0', slot: '1', to: 'input:0', index: index),
          ]);
        }
        handle.dispose();
      });
    });

    testWidgets('has no pedal to hold on an empty board', (tester) async {
      pedals(0);
      await open(tester);
      expect(find.byType(SoundsView), findsOneWidget);
      expect(find.byType(CompanionTap), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });
}
