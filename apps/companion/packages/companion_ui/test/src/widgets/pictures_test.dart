import 'dart:typed_data';

import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';

void main() {
  const color = Color(0xFFFFB93D);

  Future<void> pumpPicture(WidgetTester tester, Widget picture) =>
      tester.pumpLook(
        Center(child: SizedBox(width: 108, height: 60, child: picture)),
      );

  group('peakAt', () {
    test('is the loudest of the points around a place', () {
      final peaks = Uint8List.fromList([0, 51, 255, 0, 0, 0]);

      expect(peakAt(peaks, 0), 1);
      expect(peakAt(peaks, .4), 1);
      expect(peakAt(peaks, .6), 0);
      expect(peakAt(peaks, 1), 0);
    });
  });

  group(WaveBars, () {
    testWidgets('is as high as the loop is loud', (tester) async {
      await pumpPicture(
        tester,
        WaveBars(
          peaks: Uint8List.fromList(List.filled(8, 255)),
          color: color,
          step: 50,
        ),
      );

      expect(
        find.byType(WaveBars),
        paints
          ..rect(rect: const Rect.fromLTWH(4, 5, 2.1, 50), color: color)
          ..rect(rect: const Rect.fromLTWH(54, 5, 2.1, 50), color: color),
      );
    });

    testWidgets('keeps a line where it is silent, and draws nothing without a '
        'picture', (tester) async {
      await pumpPicture(tester, WaveBars(peaks: Uint8List(8), color: color));

      expect(
        find.byType(WaveBars),
        paints..rect(rect: const Rect.fromLTWH(4, 29, 2.1, 2)),
      );

      await pumpPicture(tester, WaveBars(peaks: Uint8List(0), color: color));

      expect(find.byType(WaveBars), paintsNothing);
    });

    testWidgets('repeats the loop, from where it starts', (tester) async {
      // Loud in its first half only.
      final peaks = Uint8List.fromList([
        ...List.filled(20, 255),
        ...List.filled(20, 0),
      ]);
      await pumpPicture(
        tester,
        WaveBars(peaks: peaks, color: color, from: .55, loops: 2, step: 25),
      );

      expect(
        find.byType(WaveBars),
        paints
          ..rect(rect: const Rect.fromLTWH(4, 29, 2.1, 2))
          ..rect(rect: const Rect.fromLTWH(29, 5, 2.1, 50))
          ..rect(rect: const Rect.fromLTWH(54, 29, 2.1, 2))
          ..rect(rect: const Rect.fromLTWH(79, 5, 2.1, 50)),
      );
    });
  });

  group(StackedWave, () {
    testWidgets('stacks the tracks that sound by their share', (tester) async {
      const other = Color(0xFF2FD6B0);
      final asked = <double>[];
      StackedWave wave(int version) => StackedWave(
        version: version,
        cuts: const [.5],
        sharesAt: (at) {
          asked.add(at);
          return at < .5
              ? const [
                  (color: color, loudness: .75),
                  (color: other, loudness: .25),
                ]
              : const [];
        },
      );
      await pumpPicture(tester, wave(1));

      late Rect lower;
      late Rect upper;
      expect(
        find.byType(StackedWave),
        paints
          ..something((method, arguments) {
            if (method != #drawRect) return false;
            lower = arguments[0] as Rect;
            return true;
          })
          ..something((method, arguments) {
            if (method != #drawRect) return false;
            upper = arguments[0] as Rect;
            return true;
          }),
      );
      expect(lower.height, closeTo(upper.height * 3, .001));
      expect(upper.bottom, closeTo(lower.top, .001));

      // The same version is not worked out again.
      asked.clear();
      await pumpPicture(tester, wave(1));
      expect(asked, isEmpty);

      await pumpPicture(tester, wave(2));
      expect(asked, isNotEmpty);
    });
  });

  group(Playhead, () {
    testWidgets('follows the music and is gone without it', (tester) async {
      final position = ValueNotifier<double?>(.5);
      addTearDown(position.dispose);
      await pumpPicture(tester, Playhead(position: position));

      expect(find.byType(Playhead), paints..rrect());

      position.value = null;
      await tester.pump();

      expect(find.byType(Playhead), paintsNothing);

      // Another song has a clock of its own.
      final next = ValueNotifier<double?>(.1);
      addTearDown(next.dispose);
      await pumpPicture(tester, Playhead(position: next));

      expect(find.byType(Playhead), paints..rrect());
    });
  });

  group(DashedBox, () {
    testWidgets('draws its dashes again when its corner changes', (
      tester,
    ) async {
      for (final radius in [4.0, 9.0]) {
        await pumpPicture(
          tester,
          DashedBox(radius: radius, child: const SizedBox.expand()),
        );
        expect(find.byType(DashedBox), paints..path());
      }
    });
  });
}
