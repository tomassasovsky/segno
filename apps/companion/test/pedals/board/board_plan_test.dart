import 'dart:ui';

import 'package:companion/pedals/board/board_plan.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_art/pedal_art.dart';

/// A cable as the drawing writes it.
String _path(CableRun cable) {
  String at(Offset point) => [
    for (final part in [point.dx, point.dy])
      part.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), ''),
  ].join(' ');
  return 'M${at(cable.from.at)}C${at(cable.from.toward)} '
      '${at(cable.to.toward)} ${at(cable.to.at)}';
}

void main() {
  group(BoardPlan, () {
    const treadle = FxStompFaceKind.treadle;

    group('on the board of the drawing', () {
      const size = Size(1146, 503);

      test('places four pedals, the button and the speaker as it does', () {
        final plan = BoardPlan.of(
          size,
          kinds: const [
            treadle,
            FxStompFaceKind.box,
            FxStompFaceKind.box,
            treadle,
          ],
          speakerHeight: 380,
        );

        expect(plan.width, 1146);
        const lefts = [133.8, 320.3, 506.9, 693.4];
        for (final (index, pedal) in plan.pedals.indexed) {
          expect(pedal.left, closeTo(lefts[index], .06));
          expect(pedal.top, closeTo(103.2, .06));
          expect(pedal.width, closeTo(144.5, .06));
          expect(pedal.height, closeTo(212.6, .06));
        }
        expect(plan.add.left, closeTo(869.5, .06));
        expect(plan.add.top, closeTo(184.5, .06));
        expect(plan.add.size, const Size(50, 50));
        expect(plan.speaker, const Offset(966, 123));
      });

      test('hangs the cables as it does', () {
        final plan = BoardPlan.of(
          size,
          kinds: List.filled(4, treadle),
          speakerHeight: 380,
        );

        expect(plan.cables, hasLength(6));
        expect(
          _path(plan.cables[0]),
          'M104 209.5C137.6 209.5 124.8 211.2 124.8 166.8',
        );
        expect(
          _path(plan.cables[1]),
          'M287.3 166.8C287.3 211.2 311.4 211.2 311.4 166.8',
        );
      });

      test('has room for the first pedal when there is none', () {
        // The drawing's header is a little lower without “Effects off”, and
        // its board that much higher.
        final plan = BoardPlan.of(
          const Size(1146, 507),
          kinds: const [],
          speakerHeight: 249,
        );

        expect(plan.add.left, closeTo(504, .06));
        expect(plan.add.top, closeTo(106.5, .06));
        expect(plan.add.size, const Size(150, 210));
        expect(plan.cables.map(_path), [
          'M104 211.5C137.6 211.5 483 211.5 504 211.5',
          'M654 211.5C675 211.5 967.7 260 967.7 215.6',
        ]);
      });
    });

    test('has one cable to the speaker without the button', () {
      final plan = BoardPlan.of(
        const Size(1146, 503),
        kinds: const [treadle],
        speakerHeight: 380,
        hasAdd: false,
      );

      expect(plan.cables, hasLength(2));
      expect(plan.plugs, hasLength(3));
      expect(plan.cables.last.to.at.dx, greaterThan(plan.speaker.dx - 20));
    });

    test('fits a phone without pedals and without the button', () {
      final plan = BoardPlan.of(
        const Size(362, 480),
        kinds: const [],
        speakerHeight: 249,
        hasAdd: false,
      );

      expect(plan.width, 362);
      expect(plan.speaker.dx, 362 - BoardPlan.speakerWidth);
    });

    test('lines up the tops of the sliders and the sockets of pedals with '
        'other faces', () {
      final plan = BoardPlan.of(
        const Size(1146, 503),
        kinds: const [
          treadle,
          FxStompFaceKind.module,
          FxStompFaceKind.window,
          FxStompFaceKind.rocker,
        ],
        speakerHeight: 249,
      );

      expect({for (final plug in plan.plugs.take(8)) plug.at.dy}, hasLength(1));
      // The treadle has its own two.
      expect(plan.sockets, hasLength(6));
      for (final pedal in plan.pedals) {
        expect(pedal.bottom, lessThanOrEqualTo(plan.sliders));
      }
    });

    test('scrolls on a phone, with the pedals no smaller than a finger '
        'needs', () {
      final plan = BoardPlan.of(
        const Size(362, 480),
        kinds: List.filled(3, treadle),
        speakerHeight: 249,
        under: 78,
      );

      expect(plan.width, greaterThan(362));
      expect(plan.speaker.dx + BoardPlan.speakerWidth, plan.width);
      for (final pedal in plan.pedals) {
        expect(pedal.width, greaterThanOrEqualTo(115.9));
      }
    });

    test('keeps room for the sliders between the small pedals of a low '
        'board', () {
      for (final height in const [180.0, 60.0]) {
        final plan = BoardPlan.of(
          Size(790, height),
          kinds: List.filled(3, treadle),
          speakerHeight: 200,
        );

        final sliders = [
          for (final (index, pedal) in plan.pedals.indexed)
            (pedal.left - plan.beside[index], pedal.right + plan.beside[index]),
        ];
        for (final (index, (left, right)) in sliders.indexed) {
          expect(plan.pedals[index].width, inInclusiveRange(43.9, 112));
          expect(right - left, greaterThanOrEqualTo(131.9));
          if (index > 0) expect(left, greaterThan(sliders[index - 1].$2));
        }
      }
    });

    test('puts the pedals of a small tablet closer together before it '
        'scrolls', () {
      final plan = BoardPlan.of(
        const Size(976, 480),
        kinds: List.filled(4, treadle),
        speakerHeight: 380,
      );

      expect(plan.width, 976);
      expect(plan.add.right, lessThan(plan.speaker.dx));
    });
  });
}
