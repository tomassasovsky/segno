import 'dart:typed_data';
import 'dart:ui';

import 'package:companion_ui/companion_ui.dart';
import 'package:companion_ui/src/widgets/slider_block.dart';
import 'package:companion_ui/src/widgets/slider_paint.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';

void main() {
  /// One loud place in a quiet loop, halfway.
  final peaks = Uint8List.fromList([
    for (var i = 0; i < 76; i++)
      if (i == 38) 255 else 0,
  ]);
  const frame = Duration(milliseconds: 16);
  late double position;

  setUp(() => position = 0);

  Future<void> pumpSlider(
    WidgetTester tester, {
    bool isPlaying = true,
    bool isLevel = true,
    bool hasLoop = true,
    bool isStill = false,
    double value = .5,
    Uint8List? picture,
    bool repeats = true,
  }) => tester.pumpLook(
    stillPictures: isStill,
    Center(
      child: SizedBox(
        width: 380,
        child: LevelSlider(
          label: 'Volume',
          text: '0.0 dB',
          value: value,
          color: const Color(0xFFFF6B4A),
          isLevel: isLevel,
          loop: hasLoop
              ? LoopSound(
                  peaks: picture ?? peaks,
                  position: () => position,
                  isPlaying: isPlaying,
                  repeats: repeats,
                )
              : null,
          onChanged: (_) {},
        ),
      ),
    ),
  );

  /// What the block looks like now.
  _Drawn drawn(WidgetTester tester) {
    final paint = tester.widget<CustomPaint>(
      find.descendant(
        of: find.byType(SliderBlock),
        matching: find.byType(CustomPaint),
      ),
    );
    final canvas = _Drawn();
    paint.painter!.paint(canvas, const Size(380, 46));
    return canvas;
  }

  double press(WidgetTester tester) => tester
      .widget<SliderPaint>(find.byType(SliderPaint))
      .painter
      .motion
      .press
      .value;

  group('A slider with a loop', () {
    testWidgets('shows what is heard now at its edge', (tester) async {
      await pumpSlider(tester);
      position = .5;
      await tester.pump(frame);

      expect(drawn(tester).loudestAt, closeTo(0, .01));

      // A quarter of the loop later it is a quarter behind the edge.
      position = .75;
      await tester.pump(frame);

      expect(drawn(tester).loudestAt, closeTo(-95, .01));
    });

    testWidgets('is lit by what is heard at that moment', (tester) async {
      await pumpSlider(tester);
      await tester.pump(frame);
      expect(drawn(tester).spill, 0);

      position = .5;
      await tester.pump(frame);
      await tester.pump(frame);
      final loud = drawn(tester).spill;
      expect(loud, greaterThan(0));

      position = .9;
      await tester.pump(const Duration(milliseconds: 32));
      expect(drawn(tester).spill, lessThan(loud));
    });

    testWidgets('is lit at the end by the start of a loop, and not of a take', (
      tester,
    ) async {
      final loudStart = Uint8List(76)..first = 255;
      Future<double> lightAtTheEnd({required bool repeats}) async {
        position = .995;
        await pumpSlider(tester, picture: loudStart, repeats: repeats);
        await tester.pump(frame);
        await tester.pump(frame);
        return drawn(tester).spill;
      }

      expect(await lightAtTheEnd(repeats: false), 0);
      expect(await lightAtTheEnd(repeats: true), greaterThan(0));
    });

    testWidgets('has only the light when it is not the level', (tester) async {
      await pumpSlider(tester, isLevel: false);
      position = .5;
      await tester.pump(frame);
      await tester.pump(frame);

      expect(drawn(tester).points, isNull);
      expect(drawn(tester).spill, greaterThan(0));
    });
  });

  group('Nothing moves, and no frame is asked for,', () {
    testWidgets('once the loop stops, and the picture stays where it was', (
      tester,
    ) async {
      await pumpSlider(tester);
      position = .5;
      await tester.pump(frame);
      await tester.pump(frame);
      expect(tester.hasRunningAnimations, isTrue);

      await pumpSlider(tester, isPlaying: false);
      await tester.pumpAndSettle();
      final there = drawn(tester);
      position = .75;
      await tester.pump(frame);

      expect(tester.hasRunningAnimations, isFalse);
      expect(there.spill, 0);
      expect(drawn(tester).loudestAt, there.loudestAt);
    });

    testWidgets('without a loop', (tester) async {
      await pumpSlider(tester, hasLoop: false);

      expect(tester.hasRunningAnimations, isFalse);
      expect(drawn(tester).points, isNull);
    });

    testWidgets('and the light goes, once animations are turned off', (
      tester,
    ) async {
      await pumpSlider(tester);
      position = .5;
      await tester.pump(frame);
      await tester.pump(frame);
      expect(drawn(tester).spill, greaterThan(0));

      await pumpSlider(tester, isStill: true);
      expect(drawn(tester).spill, 0);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('with animations off while the loop plays', (tester) async {
      await pumpSlider(tester, isStill: true);
      final there = drawn(tester).loudestAt;
      position = .5;
      await tester.pump(frame);

      expect(tester.hasRunningAnimations, isFalse);
      expect(drawn(tester).loudestAt, there);
      expect(drawn(tester).spill, 0);
    });
  });

  testWidgets('A new picture stays at its place with animations off', (
    tester,
  ) async {
    await pumpSlider(tester, isStill: true);
    final there = drawn(tester).loudestAt;
    position = .25;
    // As the console sends it anew after something was played over it.
    await pumpSlider(tester, isStill: true, picture: Uint8List.fromList(peaks));

    expect(drawn(tester).loudestAt, there);
  });

  group('Under a finger', () {
    testWidgets('a slider answers at once, and rests again after it', (
      tester,
    ) async {
      await pumpSlider(tester, hasLoop: false);
      final finger = await tester.startGesture(
        tester.getCenter(find.byType(LevelSlider)),
      );
      await tester.pumpAndSettle();
      expect(press(tester), closeTo(1, .01));

      await finger.up();
      await tester.pumpAndSettle();
      expect(press(tester), closeTo(0, .01));
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('it answers without a spring with animations off', (
      tester,
    ) async {
      await pumpSlider(tester, isStill: true);
      final finger = await tester.startGesture(
        tester.getCenter(find.byType(LevelSlider)),
      );
      await tester.pump();

      expect(press(tester), 1);
      expect(tester.hasRunningAnimations, isFalse);
      await finger.up();
    });
  });

  testWidgets('A value that is set elsewhere takes the edge along', (
    tester,
  ) async {
    await pumpSlider(tester, hasLoop: false);
    await pumpSlider(tester, hasLoop: false, value: .8);
    await tester.pump(frame);
    expect(drawn(tester).edge, inInclusiveRange(190, 304));

    await tester.pumpAndSettle();
    expect(drawn(tester).edge, closeTo(304, .1));
  });
}

/// Notes what a block is drawn of.
class _Drawn implements Canvas {
  Float32List? points;

  /// Where the white edge is.
  double edge = -1;

  /// How strong the light past the edge is.
  double spill = 0;

  /// Where the longest bar is, from the edge.
  double get loudestAt {
    var length = 0.0;
    var at = 0.0;
    for (var i = 0; i < points!.length; i += 4) {
      final bar = points![i + 3] - points![i + 1];
      if (bar <= length) continue;
      length = bar;
      at = points![i];
    }
    return at;
  }

  @override
  void drawRawPoints(PointMode mode, Float32List points, Paint paint) =>
      this.points = Float32List.fromList(points);

  @override
  void drawRect(Rect rect, Paint paint) {
    if (paint.shader != null) {
      // The last light is the one past the edge.
      if (rect.width == 26) spill = paint.color.a;
    } else if (paint.color == const Color(0xFFFFFFFF)) {
      edge = rect.center.dx;
    }
  }

  @override
  void noSuchMethod(Invocation invocation) {}
}
