import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';

void main() {
  /// Shows what [build] makes of the log's value, as a page does.
  Future<void> pumpLog(
    WidgetTester tester,
    GestureLog log,
    Widget Function() build,
  ) => tester.pumpLook(
    Center(
      child: SizedBox(
        width: 200,
        height: 220,
        child: Align(
          child: ListenableBuilder(listenable: log, builder: (_, _) => build()),
        ),
      ),
    ),
  );

  late GestureLog log;

  group('LevelFader and CompanionKnob', () {
    testWidgets('turn at the same time under two fingers', (tester) async {
      final level = GestureLog(.5);
      final knob = GestureLog(.5);
      await tester.pumpLook(
        ListenableBuilder(
          listenable: Listenable.merge([level, knob]),
          builder: (context, _) => Row(
            children: [
              SizedBox(
                width: 100,
                height: 400,
                child: LevelFader(
                  axis: Axis.vertical,
                  label: 'Bass level',
                  text: 'here',
                  value: level.value,
                  color: context.colors.track(1),
                  onStart: level.start,
                  onChanged: level.changed,
                  onEnd: level.end,
                ),
              ),
              CompanionKnob(
                label: 'Low',
                text: 'here',
                value: knob.value,
                color: context.colors.track(1),
                onStart: knob.start,
                onChanged: knob.changed,
                onEnd: knob.end,
              ),
            ],
          ),
        ),
      );
      final one = await tester.startGesture(
        tester.getCenter(find.byType(LevelFader)),
        pointer: 1,
      );
      final two = await tester.startGesture(
        tester.getCenter(find.byType(CompanionKnob)),
        pointer: 2,
      );
      for (final finger in [one, two, one, two]) {
        await finger.moveBy(const Offset(0, -20));
        await tester.pump();
      }
      await one.up();
      await two.up();

      expect(level.value, greaterThan(.5));
      expect(knob.value, greaterThan(level.value));
      expect([level.gestures, knob.gestures], [1, 1]);
      expect([level.calls.last, knob.calls.last], ['end', 'end']);
    });

    testWidgets('turn finer under a finger far beside them', (tester) async {
      final level = GestureLog(.5);
      final knob = GestureLog(.5);
      await tester.pumpLook(
        ListenableBuilder(
          listenable: Listenable.merge([level, knob]),
          builder: (context, _) => Row(
            children: [
              SizedBox(
                width: 100,
                height: 400,
                child: LevelFader(
                  axis: Axis.vertical,
                  label: 'Bass level',
                  text: 'here',
                  value: level.value,
                  color: context.colors.track(1),
                  onChanged: level.changed,
                ),
              ),
              CompanionKnob(
                label: 'Low',
                text: 'here',
                value: knob.value,
                color: context.colors.track(1),
                onChanged: knob.changed,
              ),
            ],
          ),
        ),
      );
      for (final (type, log) in [(LevelFader, level), (CompanionKnob, knob)]) {
        final control = find.byType(type);
        await tester.dragFarBeside(control, Axis.vertical, far: 0);
        final straight = log.value - .5;
        log.set(.5);
        await tester.pump();
        await tester.dragFarBeside(control, Axis.vertical);

        expect(straight, greaterThan(0));
        expect(log.value - .5, closeTo(straight / 2, .001));
      }
    });
  });

  group(LevelFader, () {
    const color = Color(0xFFFFB93D);
    final loud = Uint8List.fromList(List.filled(64, 255));
    late ValueNotifier<double?> playhead;

    setUp(() {
      log = GestureLog(.5);
      playhead = ValueNotifier(.25);
      addTearDown(playhead.dispose);
    });

    LevelFader fader({
      Axis axis = Axis.vertical,
      bool muted = false,
      Uint8List? peaks,
    }) => LevelFader(
      axis: axis,
      label: 'Bass level',
      text: '−1.4 dB',
      value: log.value,
      color: color,
      muted: muted,
      peaks: peaks,
      playhead: playhead,
      onStart: log.start,
      onChanged: log.changed,
      onEnd: log.end,
    );

    /// The colours of the bars, from the start of the loop.
    List<Color> bars(WidgetTester tester, int layer) {
      final found = <Color>[];
      tester
          .widgetList<CustomPaint>(
            find.descendant(
              of: find.byType(LevelFader),
              matching: find.byType(CustomPaint),
            ),
          )
          .where((paint) => paint.painter != null)
          .elementAt(layer)
          .painter!
          .paint(_Bars(found), const Size(100, 216));
      return found;
    }

    testWidgets('draws the loop dark on its level and faint above it', (
      tester,
    ) async {
      await pumpLog(tester, log, () => fader(peaks: loud));
      final drawn = bars(tester, 0);

      expect(drawn, hasLength(40));
      expect(drawn.first, isNot(drawn.last));
      expect(drawn.toSet(), hasLength(2));
      expect(drawn.last, isSameColorAs(color.withValues(alpha: .28)));
    });

    testWidgets('lights the bars the music has just passed', (tester) async {
      await pumpLog(tester, log, () => fader(peaks: loud));

      // Each lit bar is the ground again and then the light.
      expect(bars(tester, 1), hasLength(greaterThan(2)));

      playhead.value = .9;
      expect(bars(tester, 1), isEmpty, reason: 'it is over the level');

      playhead.value = null;
      expect(bars(tester, 1), isEmpty, reason: 'nothing plays');
    });

    testWidgets('lights nothing on a muted track, and draws no loop there is '
        'no picture of', (tester) async {
      await pumpLog(tester, log, () => fader(muted: true));

      expect(bars(tester, 0), isEmpty);
      expect(
        find.descendant(
          of: find.byType(LevelFader),
          matching: find.byType(RepaintBoundary),
        ),
        findsOneWidget,
      );
    });

    testWidgets('keeps its level in sight at both ends', (tester) async {
      await pumpLog(tester, log, fader);
      final box = tester.getRect(find.byType(LevelFader));
      for (final value in [0.0, 1.0]) {
        log.set(value);
        await tester.pump();
        final text = tester.getRect(find.text('−1.4 dB'));

        expect(box.contains(text.topLeft), isTrue, reason: '$value');
        expect(box.contains(text.bottomRight), isTrue, reason: '$value');
      }
    });

    testWidgets('lies down on a phone', (tester) async {
      tester.useScreen(const Size(390, 844));
      await pumpLog(
        tester,
        log,
        () => SizedBox(
          height: 60,
          child: fader(axis: Axis.horizontal, peaks: loud),
        ),
      );
      await tester.drag(find.byType(LevelFader), const Offset(60, 0));
      await tester.pump();

      expect(log.value, greaterThan(.6));
      expect(
        tester.getCenter(find.text('−1.4 dB')).dx,
        greaterThan(tester.getCenter(find.byType(LevelFader)).dx),
      );
    });
  });

  group(LevelSlider, () {
    setUp(() => log = GestureLog(.5));

    testWidgets('is turned anywhere on it', (tester) async {
      await pumpLog(
        tester,
        log,
        () => LevelSlider(
          label: 'Volume',
          text: '0.0 dB',
          value: log.value,
          onChanged: log.changed,
        ),
      );
      final finger = await tester.startGesture(
        tester.getTopLeft(find.byType(LevelSlider)) + const Offset(4, 4),
      );
      await finger.moveBy(const Offset(5, 0));
      await finger.moveBy(const Offset(40, 0));
      await tester.pump();

      expect(log.value, closeTo(.7, .001));
      await finger.up();
    });

    testWidgets('turns finer under a finger far beside it', (tester) async {
      await pumpLog(
        tester,
        log,
        () => LevelSlider(
          label: 'Volume',
          text: '0.0 dB',
          value: log.value,
          onChanged: log.changed,
        ),
      );
      await tester.dragFarBeside(find.byType(LevelSlider), Axis.horizontal);

      // Half of the 40 of 200 it went.
      expect(log.value, closeTo(.6, .001));
    });

    testWidgets('is as high as it says, with large text too', (tester) async {
      for (final textScale in [1.0, 2.0]) {
        await tester.pumpLook(
          textScale: textScale,
          Center(
            child: SizedBox(
              width: 300,
              child: LevelSlider(
                label: 'Volume',
                text: '0.0 dB',
                value: .5,
                onChanged: log.changed,
              ),
            ),
          ),
        );
        final it = find.byType(LevelSlider);

        expect(
          tester.getSize(it).height,
          closeTo(LevelSlider.heightOf(tester.element(it)), .01),
        );
      }
    });

    testWidgets('says whose it is to a screen reader', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpLog(
        tester,
        log,
        () => LevelSlider(
          label: 'Volume',
          semanticLabel: 'Bass volume',
          text: '0.0 dB',
          value: log.value,
          onChanged: log.changed,
          small: true,
          fromMiddle: true,
        ),
      );

      expect(find.semantics.byLabel('Bass volume'), findsOne);
      expect(find.semantics.byLabel('Volume'), findsNothing);
      semantics.dispose();
    });
  });

  group(PanSlider, () {
    setUp(() => log = GestureLog(0));

    PanSlider slider() => PanSlider(
      label: 'Bass pan',
      text: 'here',
      textAt: (pan) => pan < 0 ? 'left' : 'right',
      pan: log.value,
      color: const Color(0xFFFFB93D),
      onStart: log.start,
      onChanged: log.changed,
      onEnd: log.end,
    );

    testWidgets('holds a finger in the middle, but not a key', (tester) async {
      log.value = -.4;
      await pumpLog(tester, log, slider);
      final finger = await tester.startGesture(
        tester.getCenter(find.byType(PanSlider)),
      );
      await finger.moveBy(const Offset(5, 0));
      // From -0.4 to -0.05 of the way.
      await finger.moveBy(const Offset(35, 0));
      await finger.up();
      await tester.pump();

      expect(log.value, 0);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);

      expect(log.value, closeTo(.04, .001));
    });

    testWidgets('turns finer under a finger far beside it', (tester) async {
      await pumpLog(tester, log, slider);
      await tester.dragFarBeside(find.byType(PanSlider), Axis.horizontal);

      expect(log.value, closeTo(.2, .001));
    });

    testWidgets('is as high as it says, with large text too', (tester) async {
      for (final textScale in [1.0, 2.0]) {
        await tester.pumpLook(
          textScale: textScale,
          Center(child: SizedBox(width: 300, child: slider())),
        );
        final it = find.byType(PanSlider);

        expect(
          tester.getSize(it).height,
          closeTo(PanSlider.heightOf(tester.element(it)), .01),
        );
      }
    });

    testWidgets('goes to the middle with a double tap', (tester) async {
      log.value = .6;
      await pumpLog(tester, log, slider);
      await tester.tap(find.byType(PanSlider));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byType(PanSlider));

      expect(log.calls, ['start', 0.0, 'end']);
    });

    testWidgets('speaks of sides', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpLog(tester, log, slider);

      expect(
        tester.getSemantics(find.byType(CompanionDrag)),
        isSemantics(increasedValue: 'right', decreasedValue: 'left'),
      );
      semantics.dispose();
    });

    testWidgets('stands still when it cannot be moved', (tester) async {
      log.enabled = false;
      await tester.pumpLook(
        PanSlider(
          label: 'Bass pan',
          text: 'Centre',
          pan: log.value,
          color: const Color(0xFFFFB93D),
          onChanged: log.changed,
        ),
      );
      await tester.drag(find.byType(PanSlider), const Offset(60, 0));

      expect(log.calls, isEmpty);
    });
  });

  group(CompanionKnob, () {
    testWidgets('turns its pointer with the value', (tester) async {
      log = GestureLog(.5);
      await pumpLog(
        tester,
        log,
        () => CompanionKnob(
          label: 'Low',
          text: 'here',
          value: log.value,
          color: const Color(0xFF2BADFF),
          cap: const Color(0xFF2BADFF),
          onChanged: log.changed,
        ),
      );
      final dial = find.descendant(
        of: find.byType(CompanionKnob),
        matching: find.byWidgetPredicate(
          (widget) => widget is CustomPaint && widget.size.width == 132,
        ),
      );

      expect(dial, paints..rotate(angle: 0));

      log.set(1);
      await tester.pump();

      expect(dial, paints..rotate(angle: 2.356194490192345));
    });
  });
}

/// Notes the colour of each bar a painter draws, and lets the rest go.
class _Bars implements Canvas {
  new(this.found);

  final List<Color> found;

  @override
  void drawRect(Rect rect, Paint paint) {
    // The ground is a rectangle as well.
    if (rect.height < 100) found.add(paint.color);
  }

  @override
  void noSuchMethod(Invocation invocation) {}
}
