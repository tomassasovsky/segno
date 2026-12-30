import 'dart:ui';

import 'package:companion/beat/view/pad_layout.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

import '../beat_console.dart';

void main() {
  group('arrangedPads', () {
    test('puts the kick and the snare at the bottom', () {
      expect(arrangedPads(drumPads).map((pad) => pad.kind), [
        PadKind.hat,
        PadKind.clap,
        PadKind.kick,
        PadKind.snare,
      ]);
    });

    test('leaves numbered pads in their order', () {
      expect(arrangedPads([...samplePads.reversed]), samplePads);
    });
  });

  group('padRects', () {
    List<Rect> rects(int count, {bool wide = true}) => padRects(
      count,
      const Size(410, 225),
      gap: 10,
      lastRow: 1.15,
      wide: wide,
    );

    test('lays four in twos, the lower ones higher', () {
      final pads = rects(4);

      expect(pads.first, const Rect.fromLTRB(0, 0, 200, 100));
      expect(pads.last, const Rect.fromLTRB(210, 110, 410, 225));
    });

    test('lays eight in fours beside the controls, all the same', () {
      final pads = rects(8);

      expect(pads.map((pad) => pad.top).toSet(), hasLength(2));
      expect(pads.map((pad) => pad.size).toSet(), hasLength(1));
      expect(pads.last.bottomRight, const Offset(410, 225));
    });

    test('lays eight in twos over the controls', () {
      final pads = rects(8, wide: false);

      expect(pads.map((pad) => pad.top).toSet(), hasLength(4));
      expect(pads.last.bottomRight, const Offset(410, 225));
    });

    test('gives a pad alone in its row the whole row', () {
      expect(rects(3).last.width, 410);
    });
  });

  group('nearestPad', () {
    const pads = [
      Rect.fromLTWH(0, 0, 100, 100),
      Rect.fromLTWH(110, 0, 100, 100),
    ];

    test('is the pad under the finger, or the one beside it', () {
      expect(nearestPad(pads, const Offset(50, 50)), 0);
      expect(nearestPad(pads, const Offset(103, 50)), 0);
      expect(nearestPad(pads, const Offset(107, 50)), 1);
      expect(nearestPad(pads, const Offset(400, 300)), 1);
    });

    test('is none without pads', () {
      expect(nearestPad(const [], Offset.zero), isNull);
    });
  });
}
