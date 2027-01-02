import 'dart:ui' show GestureSettings;

import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';

void main() {
  group(CompanionDrag, () {
    late GestureLog log;

    setUp(() => log = GestureLog(.5));

    final control = find.byType(CompanionDrag);

    group('under a finger', () {
      testWidgets('starts after 4 pixels and goes on from where it was', (
        tester,
      ) async {
        await tester.pumpLook(
          Center(
            child: TestDrag(log: log, label: 'Bass'),
          ),
        );
        // Far from the middle, where the value is.
        final finger = await tester.startGesture(
          tester.getBottomLeft(control) + const Offset(10, -10),
        );
        await finger.moveBy(const Offset(0, -3));

        expect(log.calls, isEmpty);

        await finger.moveBy(const Offset(0, -3));
        await finger.moveBy(const Offset(0, -20));
        await tester.pump();

        expect(find.text('held'), findsOneWidget);
        expect(log.value, closeTo(.6, .02));

        await finger.up();
        await tester.pump();

        expect(find.text('free'), findsOneWidget);
        expect(log.calls.first, 'start');
        expect(log.calls.last, 'end');
        expect(log.gestures, 1);
      });

      testWidgets('turns finer when it is far beside where it began', (
        tester,
      ) async {
        await tester.pumpLook(
          Center(
            child: TestDrag(log: log, label: 'Bass', isFinerBeside: true),
          ),
        );
        final finger = await tester.startGesture(tester.getCenter(control));
        await finger.moveBy(const Offset(0, -5));
        await finger.moveBy(const Offset(70, 0));
        await finger.moveBy(const Offset(0, -20));
        expect(log.value, closeTo(.6, .001));

        // By half at 60 more.
        await finger.moveBy(const Offset(60, 0));
        await finger.moveBy(const Offset(0, -20));
        await finger.up();

        expect(log.value, closeTo(.65, .001));
      });

      testWidgets('stays under a finger far beside it, unless it turns finer '
          'there', (tester) async {
        await tester.pumpLook(
          Center(
            child: TestDrag(log: log, label: 'Bass'),
          ),
        );
        final finger = await tester.startGesture(tester.getCenter(control));
        await finger.moveBy(const Offset(0, -5));
        await finger.moveBy(const Offset(200, -40));
        await finger.up();

        expect(log.value, closeTo(.7, .001));
      });

      testWidgets('is held from the touch on, and turned only by a drag', (
        tester,
      ) async {
        await tester.pumpLook(
          Center(
            child: TestDrag(log: log, label: 'Bass'),
          ),
        );
        final finger = await tester.startGesture(tester.getCenter(control));
        await tester.pump();
        expect(find.text('held'), findsOneWidget);

        await finger.up();
        await tester.pump();
        expect(find.text('free'), findsOneWidget);
        expect(log.calls, isEmpty);
      });

      testWidgets('turns to the right when it lies down', (tester) async {
        await tester.pumpLook(
          Center(
            child: TestDrag(log: log, label: 'Pan', axis: Axis.horizontal),
          ),
        );
        final finger = await tester.startGesture(tester.getCenter(control));
        await finger.moveBy(const Offset(5, 0));
        await finger.moveBy(const Offset(-20, 0));
        await finger.up();

        expect(log.value, closeTo(.3, .001));
      });

      testWidgets('comes back from past the end before it moves again', (
        tester,
      ) async {
        await tester.pumpLook(
          Center(
            child: TestDrag(log: log, label: 'Bass'),
          ),
        );
        final finger = await tester.startGesture(tester.getCenter(control));
        await finger.moveBy(const Offset(0, -5));
        await finger.moveBy(const Offset(0, -140));
        await finger.moveBy(const Offset(0, 40));

        // 40 past the end and 40 back: it never left the end.
        expect(log.values, [1]);

        await finger.moveBy(const Offset(0, 20));

        expect(log.values.last, closeTo(.9, .001));
        await finger.up();
      });

      testWidgets('stands still when its owner takes no change', (
        tester,
      ) async {
        await tester.pumpLook(
          Center(
            child: TestDrag(log: log, label: 'Bass'),
          ),
        );
        log.follows = false;
        final finger = await tester.startGesture(tester.getCenter(control));
        await finger.moveBy(const Offset(0, -5));
        await finger.moveBy(const Offset(0, -40));
        await tester.pump();

        expect(tester.widget<CompanionDrag>(control).value, .5);
        await finger.up();
      });

      testWidgets('stops at each choice and tells it once', (tester) async {
        await tester.pumpLook(
          Center(
            child: TestDrag(log: log, label: 'Shape', steps: 3),
          ),
        );
        final finger = await tester.startGesture(tester.getCenter(control));
        await finger.moveBy(const Offset(0, -5));
        for (var i = 0; i < 9; i++) {
          await finger.moveBy(const Offset(0, -10));
        }
        await finger.up();

        expect(log.values, [1]);
      });

      testWidgets('wins against a page that scrolls the same way', (
        tester,
      ) async {
        await tester.pumpLook(
          ListView(
            children: [
              Center(
                child: TestDrag(log: log, label: 'Bass'),
              ),
              const SizedBox(height: 2000),
            ],
          ),
        );
        await tester.drag(control, const Offset(0, -60));
        await tester.pump();

        expect(log.values, isNotEmpty);
        expect(tester.getTopLeft(control).dy, 0);
      });

      testWidgets('turns two at the same time', (tester) async {
        final other = GestureLog(.5);
        await tester.pumpLook(
          Row(
            children: [
              TestDrag(log: log, label: 'Bass'),
              TestDrag(log: other, label: 'Keys'),
            ],
          ),
        );
        final left = await tester.startGesture(
          tester.getCenter(control.first),
          pointer: 1,
        );
        final right = await tester.startGesture(
          tester.getCenter(control.last),
          pointer: 2,
        );
        await left.moveBy(const Offset(0, -5));
        await right.moveBy(const Offset(0, 5));
        await left.moveBy(const Offset(0, -20));
        await right.moveBy(const Offset(0, 20));
        await left.moveBy(const Offset(0, -20));

        expect(log.value, closeTo(.7, .001));
        expect(other.value, closeTo(.4, .001));

        await left.up();
        await right.moveBy(const Offset(0, 20));

        expect(other.value, closeTo(.3, .001));
        await right.up();
        expect(other.gestures, 1);
      });
    });

    group('double tap', () {
      testWidgets('sets the first value again in one gesture', (tester) async {
        await tester.pumpLook(
          Center(
            child: TestDrag(log: log, label: 'Bass', resetValue: .8),
          ),
        );
        await tester.tap(control);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(control);

        expect(log.calls, ['start', .8, 'end']);

        // The next tap begins anew.
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(control);

        expect(log.gestures, 1);
      });

      testWidgets('turns nothing while its second finger moves', (
        tester,
      ) async {
        await tester.pumpLook(
          Center(
            child: TestDrag(log: log, label: 'Bass', resetValue: .8),
          ),
        );
        await tester.tap(control);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.drag(control, const Offset(0, 50));

        expect(log.calls, ['start', .8, 'end']);
      });

      testWidgets('is not two flicks that scroll the page, nor two touches '
          'that were cancelled', (tester) async {
        // A device that scrolls from 8 on.
        tester.view.gestureSettings = GestureSettings(
          physicalTouchSlop: 8 * tester.view.devicePixelRatio,
        );
        addTearDown(tester.view.resetGestureSettings);
        await tester.pumpLook(
          ListView(
            children: [
              TestDrag(
                log: log,
                label: 'Pan',
                axis: Axis.horizontal,
                resetValue: .8,
              ),
              const SizedBox(height: 2000),
            ],
          ),
        );
        Future<TestGesture> touch(int at) async {
          final finger = await tester.createGesture();
          await finger.down(
            tester.getCenter(control),
            timeStamp: Duration(milliseconds: at),
          );
          return finger;
        }

        for (final at in [0, 100]) {
          final finger = await touch(at);
          await finger.moveBy(const Offset(0, -12));
          await finger.up();
          await tester.pump();
        }
        expect(log.calls, isEmpty);

        for (final at in [1000, 1100]) {
          await (await touch(at)).cancel();
        }
        expect(log.calls, isEmpty);

        // Two taps still are one.
        for (final at in [2000, 2100]) {
          await (await touch(at)).up();
        }
        expect(log.calls, ['start', .8, 'end']);
      });

      testWidgets('is not two slow taps, nor a tap after a drag', (
        tester,
      ) async {
        Future<void> press(int at, {Offset move = Offset.zero}) async {
          final finger = await tester.createGesture();
          final time = Duration(milliseconds: at);
          await finger.down(tester.getCenter(control), timeStamp: time);
          await finger.moveBy(move, timeStamp: time);
          await finger.up(timeStamp: time);
        }

        await tester.pumpLook(
          Center(
            child: TestDrag(log: log, label: 'Bass', resetValue: .8),
          ),
        );
        await press(1000);
        await press(1400);

        expect(log.calls, isEmpty);

        await press(2000, move: const Offset(0, 50));
        await press(2100);

        expect(log.values, isNot(contains(.8)));

        await press(2200);

        expect(log.values, contains(.8));
      });
    });

    group('with the keyboard', () {
      testWidgets('turns with the arrows, a held one as one gesture', (
        tester,
      ) async {
        await tester.pumpLook(
          Center(
            child: TestDrag(log: log, label: 'Bass'),
          ),
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowUp);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowUp);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();

        expect(log.value, closeTo(.56, .001));
        expect(log.gestures, 1);
        expect(log.calls.last, 'end');

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);

        expect(log.value, closeTo(.54, .001));
        expect(log.gestures, 2);
      });

      testWidgets('leaves the other keys to the page', (tester) async {
        await tester.pumpLook(
          Center(
            child: TestDrag(log: log, label: 'Bass'),
          ),
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);

        expect(log.calls, isEmpty);
      });

      testWidgets('ends when the focus goes on while a key is held', (
        tester,
      ) async {
        await tester.pumpLook(
          Row(
            children: [
              TestDrag(log: log, label: 'Bass'),
              TestDrag(log: GestureLog(.5), label: 'Keys'),
            ],
          ),
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();

        expect(log.calls.last, 'end');
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);
      });
    });

    group('with a screen reader', () {
      testWidgets('has a name and a value, and steps in whole gestures', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await tester.pumpLook(
          Center(
            child: TestDrag(log: log, label: 'Bass'),
          ),
        );

        expect(
          tester.getSemantics(control),
          isSemantics(
            label: 'Bass',
            value: 'at 50',
            increasedValue: '55%',
            decreasedValue: '45%',
            isSlider: true,
            hasEnabledState: true,
            isEnabled: true,
            hasIncreaseAction: true,
            hasDecreaseAction: true,
          ),
        );

        final node = find.semantics.byLabel('Bass');
        tester.semantics.increase(node);
        await tester.pump();

        expect(log.calls, ['start', .55, 'end']);

        tester.semantics.decrease(node);
        await tester.pump();

        expect(log.value, closeTo(.5, .001));
        semantics.dispose();
      });

      testWidgets('says the next value in the words of its owner', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await tester.pumpLook(
          Center(
            child: TestDrag(
              log: log,
              label: 'Shape',
              steps: 3,
              textAt: (value) => value == 1 ? 'Square' : 'Sine',
            ),
          ),
        );

        expect(
          tester.getSemantics(control),
          isSemantics(increasedValue: 'Square', decreasedValue: 'Sine'),
        );
        semantics.dispose();
      });
    });

    group('that cannot be turned', () {
      testWidgets('answers to nothing', (tester) async {
        final semantics = tester.ensureSemantics();
        log.enabled = false;
        await tester.pumpLook(
          Center(
            child: TestDrag(log: log, label: 'Bass', resetValue: .8),
          ),
        );
        await tester.drag(control, const Offset(0, -50));
        await tester.tap(control);
        await tester.tap(control);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);

        expect(log.calls, isEmpty);
        expect(
          tester.getSemantics(control),
          isSemantics(
            hasEnabledState: true,
            isEnabled: false,
            hasIncreaseAction: false,
            hasDecreaseAction: false,
          ),
        );
        semantics.dispose();
      });

      testWidgets('ends the gesture that was going on', (tester) async {
        await tester.pumpLook(
          Center(
            child: TestDrag(log: log, label: 'Bass'),
          ),
        );
        final finger = await tester.startGesture(tester.getCenter(control));
        await finger.moveBy(const Offset(0, -5));
        await finger.moveBy(const Offset(0, -20));
        log.enable(on: false);
        await tester.pump();

        expect(log.calls.last, 'end');
        final before = log.calls.length;

        // It comes back under the same finger, which has to begin anew.
        log.enable(on: true);
        await tester.pump();
        await finger.moveBy(const Offset(0, -20));
        await finger.up();

        expect(log.calls, hasLength(before));
      });

      testWidgets('ends its gesture once when it goes away', (tester) async {
        await tester.pumpLook(
          Center(
            child: TestDrag(log: log, label: 'Bass'),
          ),
        );
        final finger = await tester.startGesture(tester.getCenter(control));
        await finger.moveBy(const Offset(0, -5));
        await finger.moveBy(const Offset(0, -20));
        await tester.pumpLook(const SizedBox());

        expect(log.calls.where((call) => call == 'end'), hasLength(1));
        await finger.up();
      });
    });
  });
}
