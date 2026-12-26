import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_art/pedal_art.dart';

void main() {
  group(StillPicture, () {
    late int drawn;

    setUp(() {
      drawn = 0;
      StillPicture.forget();
    });

    Future<void> pump(
      WidgetTester tester, {
      Offset at = Offset.zero,
      double scale = 1,
      double turn = 0,
      Color color = const Color(0xFF00FF00),
      Object? look,
      bool soft = false,
    }) => tester.pumpWidget(
      Align(
        alignment: Alignment.topLeft,
        child: Transform(
          transform: Matrix4.identity()
            ..translateByDouble(at.dx, at.dy, 0, 1)
            ..rotateZ(turn)
            ..scaleByDouble(scale, scale, 1, 1),
          child: StillPicture(
            look: look,
            soft: soft,
            child: CustomPaint(
              size: const Size(100, 50),
              painter: _Painter(color, () => drawn++),
            ),
          ),
        ),
      ),
    );

    RenderStillPicture picture(WidgetTester tester) =>
        tester.renderObject(find.byType(StillPicture));

    // First, so that it is the first picture of the run.
    testWidgets('in turn, draws nothing until its picture is taken', (
      tester,
    ) async {
      await tester.pumpWidget(
        StillPicturesInTurn(
          child: Align(
            alignment: Alignment.topLeft,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < 2; i++)
                  StillPicture(
                    child: CustomPaint(
                      size: const Size(100, 50),
                      painter: _Painter(const Color(0xFF00FF00), () => drawn++),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
      expect(drawn, 0);
      final seen = <int>[];
      while (tester.binding.hasScheduledFrame) {
        await tester.pump(const Duration(milliseconds: 16));
        seen.add(drawn);
      }
      expect(seen, containsAllInOrder([1, 2]));
      expect(drawn, 2);
    });

    testWidgets('shows the picture it took, without drawing the child again', (
      tester,
    ) async {
      await pump(tester);
      expect(drawn, 1);
      expect(picture(tester).taken, 1);
      expect(picture(tester), paints..drawImageRect());
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(drawn, 2, reason: 'the matcher painted it once more');
    });

    testWidgets('takes it again when the child changes', (tester) async {
      await pump(tester);
      await pump(tester, color: const Color(0xFFFF0000));
      expect(picture(tester).taken, 2);
    });

    testWidgets('moves the picture along, and takes it again at rest', (
      tester,
    ) async {
      await pump(tester);
      for (var i = 1; i <= 5; i++) {
        await pump(tester, at: Offset(i * 3.3, 0), scale: 1 + i / 100);
      }
      expect(picture(tester).taken, 1);
      await tester.pumpAndSettle();
      expect(picture(tester).taken, 2);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('takes it again on the way once it has doubled', (
      tester,
    ) async {
      await pump(tester);
      await pump(tester, scale: 2.5);
      await pump(tester, scale: 2.6);
      expect(picture(tester).taken, 2);
    });

    group('large', () {
      const at = Offset(3.4, 5.7);

      /// The child coming to rest at [at], four times its size.
      Future<void> rest(WidgetTester tester) async {
        await pump(tester, scale: 3);
        await pump(tester, at: at, scale: 4);
      }

      testWidgets('is taken a strip a frame, the old one shown until then', (
        tester,
      ) async {
        await rest(tester);
        final before = drawn;
        final taken = <int>[];
        while (tester.binding.hasScheduledFrame) {
          await tester.pump(const Duration(milliseconds: 16));
          taken.add(picture(tester).taken);
        }
        expect(taken.where((each) => each == 1).length, greaterThan(1));
        expect(taken.last, 2);
        expect(drawn, before + 1, reason: 'every strip is of one drawing');
      });

      testWidgets('starts over when it moves or changes on the way', (
        tester,
      ) async {
        await rest(tester);
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 16));
        await pump(tester, at: at * 2, scale: 4);
        expect(picture(tester).taken, 1);
        await tester.pumpAndSettle();
        expect(picture(tester).taken, 2);

        await rest(tester);
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 16));
        final before = picture(tester).taken;
        await pump(tester, at: at, scale: 4, color: const Color(0xFFFF0000));
        expect(picture(tester).taken, before + 1);
        await tester.pumpAndSettle();
        expect(picture(tester).taken, before + 1);
      });

      testWidgets('is taken whole when it grows past twice the old one on '
          'the way', (tester) async {
        await pump(tester);
        await pump(tester, at: at, scale: 4);
        await pump(tester, at: at, scale: 4.5);
        expect(picture(tester).taken, 2);
      });

      testWidgets('stops when another leaves the same picture behind', (
        tester,
      ) async {
        Future<void> show({required double scale, required bool other}) =>
            tester.pumpWidget(
              Directionality(
                textDirection: TextDirection.ltr,
                child: Stack(
                  children: [
                    for (final (i, scale) in [scale, if (other) 4.0].indexed)
                      Positioned(
                        key: ValueKey(i),
                        left: 0,
                        top: 0,
                        child: Transform.scale(
                          scale: scale,
                          alignment: Alignment.topLeft,
                          child: StillPicture(
                            look: 'a',
                            child: CustomPaint(
                              size: const Size(100, 50),
                              painter: _Painter(const Color(0xFF00FF00), () {}),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
        await show(scale: 3, other: true);
        await tester.pumpAndSettle();
        await show(scale: 4, other: true);
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.binding.hasScheduledFrame, isTrue);
        await show(scale: 4, other: false);
        // Never settles if the strips are still wanted.
        await tester.pumpAndSettle();
        expect(
          tester
              .renderObject<RenderStillPicture>(find.byType(StillPicture))
              .taken,
          1,
        );
      });

      testWidgets('looks the same in strips as whole', (tester) async {
        // The panel's own pixels, as on the console.
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        Future<List<int>> pixels() async {
          final image = await tester.runAsync(
            () => captureImage(tester.element(find.byType(Align))),
          );
          final bytes = await tester.runAsync(image!.toByteData);
          image.dispose();
          return bytes!.buffer.asUint8List();
        }

        await pump(tester, at: at, scale: 4);
        final whole = await pixels();
        await tester.pumpWidget(const SizedBox());
        await rest(tester);
        await tester.pumpAndSettle();
        expect(picture(tester).taken, 2);
        final strips = await pixels();
        expect(strips, hasLength(whole.length));
        var most = 0;
        for (final (i, each) in strips.indexed) {
          most = math.max(most, (each - whole[i]).abs());
        }
        // The smoothing of the slanted line rounds differently. A gap or an
        // overlap where two strips meet differs by far more.
        expect(most, lessThanOrEqualTo(8));
      });
    });

    testWidgets('soft is taken again, at the panel size', (tester) async {
      await pump(tester);
      await pump(tester, soft: true);
      expect(picture(tester).taken, 2);
    });

    testWidgets('draws the child itself where it is wider than a texture can '
        'be', (tester) async {
      await pump(tester);
      await pump(tester, scale: 21);
      expect(picture(tester).taken, 1);
      expect(picture(tester), isNot(paints..drawImageRect()));
    });

    group('with a look', () {
      testWidgets('is taken again when the look changes in place', (
        tester,
      ) async {
        await pump(tester, look: 'a');
        await pump(tester, look: 'b');
        expect(picture(tester).taken, 2);
      });

      testWidgets('is kept while the kept ones fit, the oldest dropped '
          'first', (tester) async {
        /// Shows [look] wide enough that a third does not fit.
        Future<int> show(String look) async {
          await tester.pumpWidget(const SizedBox());
          await pump(tester, look: look, scale: 12);
          await tester.pumpAndSettle();
          return picture(tester).taken;
        }

        for (final look in ['a', 'b', 'c', 'd', 'e', 'f', 'g']) {
          expect(await show(look), isPositive);
        }

        expect(await show('g'), 0);
        expect(await show('a'), isPositive);
      });

      testWidgets('is shown again without drawing the child', (tester) async {
        await pump(tester, look: 'a');
        await tester.pumpWidget(const SizedBox());
        await pump(tester, look: 'a');
        expect(drawn, 1);
        expect(picture(tester).taken, 0);
      });

      testWidgets('is taken again once at rest somewhere else', (tester) async {
        await pump(tester, look: 'a');
        await tester.pumpWidget(const SizedBox());
        await pump(tester, look: 'a', at: const Offset(7.5, 0));
        expect(drawn, 1);
        await tester.pumpAndSettle();
        expect(picture(tester).taken, 1);
        expect(tester.binding.hasScheduledFrame, isFalse);
      });

      testWidgets('is drawn for another look, and after forget', (
        tester,
      ) async {
        await pump(tester, look: 'a');
        await tester.pumpWidget(const SizedBox());
        await pump(tester, look: 'b');
        expect(picture(tester).taken, 1);
        await tester.pumpWidget(const SizedBox());
        StillPicture.forget();
        await pump(tester, look: 'a');
        expect(picture(tester).taken, 1);
      });
    });

    testWidgets('draws the child itself while it is turned', (tester) async {
      await pump(tester, turn: 0.2);
      expect(picture(tester).taken, 0);
      expect(drawn, 1);
      await pump(tester);
      await tester.pumpAndSettle();
      expect(picture(tester).taken, 1);
    });
  });
}

class _Painter extends CustomPainter {
  const new(this.color, this.onPaint);

  final Color color;
  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) {
    onPaint();
    canvas
      ..drawRect(Offset.zero & size, Paint()..color = color)
      ..drawLine(
        Offset.zero,
        size.bottomRight(Offset.zero),
        Paint()..strokeWidth = 3,
      );
  }

  @override
  bool shouldRepaint(_Painter oldDelegate) => oldDelegate.color != color;
}
