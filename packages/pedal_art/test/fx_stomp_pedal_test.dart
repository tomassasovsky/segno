import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_art/pedal_art.dart';

import 'helpers/pump_app.dart';

void main() {
  const labels = ['LEVEL', 'TONE', 'TIME', 'MIX', 'SIZE', 'DECAY'];

  FxStompFace face(
    String module,
    int knobs, {
    FxStompLed led = FxStompLed.on,
  }) => FxStompFace(
    spec: kFxStompSpecs[module]!,
    led: led,
    knobs: [
      for (var i = 0; i < knobs; i++)
        FxStompKnob(label: labels[i], setting: i / 5),
    ],
  );

  Future<void> pump(
    WidgetTester tester,
    FxStompFace face, {
    Size box = const Size(300, 300),
  }) => tester.pumpApp(
    Center(
      child: SizedBox.fromSize(
        size: box,
        child: FxStompPedal(face: face),
      ),
    ),
  );

  /// What is drawn, not the box: a tight box is filled and the pedal
  /// centred in it.
  Rect drawn(WidgetTester tester) => tester.getRect(
    find
        .descendant(of: find.byType(FxStompPedal), matching: find.byType(Stack))
        .first,
  );

  for (final (module, kind) in const [
    ('Delay', FxStompFaceKind.treadle),
    ('Reverb', FxStompFaceKind.box),
    ('Pumper', FxStompFaceKind.window),
    ('Compressor', FxStompFaceKind.module),
    ('Wah', FxStompFaceKind.rocker),
    ('Volume', FxStompFaceKind.dial),
  ]) {
    testWidgets('a ${kind.name} face keeps its own proportions', (
      tester,
    ) async {
      expect(kFxStompSpecs[module]!.face, kind);
      await pump(tester, face(module, kind.maxKnobs));

      final rect = drawn(tester);
      expect(rect.width / rect.height, closeTo(kind.size.aspectRatio, .01));
      expect(rect.center, tester.getCenter(find.byType(FxStompPedal)));
      expect(tester.takeException(), isNull);
    });
  }

  for (final count in [1, 2, 3, 4]) {
    testWidgets('a treadle draws with $count knobs', (tester) async {
      await pump(tester, face('Delay', count));
      expect(tester.takeException(), isNull);
    });
  }

  for (final count in [4, 5, 6]) {
    testWidgets('a box and a module draw with $count knobs', (tester) async {
      await pump(tester, face('Reverb', count));

      await pump(tester, face('Compressor', count));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a bypassed pedal still draws', (tester) async {
    await pump(tester, face('Delay', 3, led: FxStompLed.off));
    await pump(tester, face('Delay', 3, led: FxStompLed.still));

    expect(find.byType(FxStompPedal), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('no knob label overlaps another label, another knob or its scale, '
      'or leaves its panel, on any face', () {
    // The longest real controls, in the test font, whose glyphs are wider
    // than the app's.
    const long = [
      'OCTAVE 1 LEVEL',
      'GATE THRESHOLD',
      'AMB-DUB MIX',
      'ATTACK LENGTH',
      'SCALE ROOT',
      'OCTAVE 2 LEVEL',
    ];
    for (final kind in FxStompFaceKind.values) {
      for (var count = 1; count <= kind.maxKnobs; count++) {
        final rects = fxStompLabelBounds(kind, long.take(count).toList());
        // A module's knobs carry a scale out to 56 around their 38.
        final scale = kind == FxStompFaceKind.module ? 56.0 - 38 : 0.0;
        final knobs = [
          for (final knob in fxStompKnobBounds(kind, count))
            knob.inflate(scale),
        ];
        // A window's labels print on its panel, which ends at 350.
        if (kind == FxStompFaceKind.window) {
          for (final (i, label) in rects.indexed) {
            expect(
              label.bottom,
              lessThanOrEqualTo(350),
              reason: '${kind.name} with $count knobs: ${long[i]}',
            );
            expect(
              label.left >= 90 && label.right <= 360,
              isTrue,
              reason:
                  '${kind.name} with $count knobs: ${long[i]} leaves '
                  'the panel',
            );
          }
        }
        for (final (i, label) in rects.indexed) {
          for (final (k, knob) in knobs.indexed) {
            if (k == i) continue;
            expect(
              label.overlaps(knob),
              isFalse,
              reason:
                  '${kind.name} with $count knobs: ${long[i]} runs into '
                  'knob ${k + 1}',
            );
          }
        }
        for (var a = 0; a < rects.length; a++) {
          for (var b = a + 1; b < rects.length; b++) {
            expect(
              rects[a].overlaps(rects[b]),
              isFalse,
              reason:
                  '${kind.name} with $count knobs: ${long[a]} and '
                  '${long[b]}',
            );
          }
        }
      }
    }
  });

  group('a drawn pedal', () {
    /// The pixels of [face], drawn [width] wide.
    Future<Uint8List> pixels(
      WidgetTester tester,
      FxStompFace face, {
      double width = 90,
    }) async {
      final kind = face.spec.face;
      await tester.pumpApp(
        Center(
          child: RepaintBoundary(
            key: const Key('pedal'),
            child: SizedBox(
              width: width,
              height: width / kind.size.aspectRatio,
              child: FxStompPedal(face: face),
            ),
          ),
        ),
      );
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const Key('pedal')),
      );
      final bytes = await tester.runAsync(() async {
        final image = await boundary.toImage();
        final data = await image.toByteData(
          format: ui.ImageByteFormat.rawStraightRgba,
        );
        image.dispose();
        return data!.buffer.asUint8List();
      });
      return bytes!;
    }

    /// Draws with the finish tiles, which one load brings for the whole run.
    Future<void> loadTiles(WidgetTester tester) => tester.runAsync(
      () => FxStompTextures.instance.load(
        onError: (asset, error) => fail('$asset did not load: $error'),
      ),
    );

    testWidgets('gets its texture when the tiles arrive', (tester) async {
      await loadTiles(tester);
      final images = FxStompTextures.instance.images;
      final tiles = images.value;
      expect(tiles.keys, unorderedEquals(FxStompTextures.assets.keys));
      final hammered = kFxStompSpecs.keys.firstWhere(
        (look) => kFxStompSpecs[look]!.finish == FxStompFinish.hammer,
      );
      images.value = const {};
      final plain = await pixels(tester, face(hammered, 1));

      images.value = tiles;

      expect(await pixels(tester, face(hammered, 1)), isNot(plain));
    });

    testWidgets('gets its typeface when that arrives after it was drawn', (
      tester,
    ) async {
      expect(kFxStompSpecs['Reverb']!.font, 'Monoton');
      final before = await pixels(tester, face('Reverb', 1));

      await tester.runAsync(() {
        final font = File('lib/fonts/Monoton-Regular.ttf').readAsBytes();
        return (FontLoader(
          'Monoton',
        )..addFont(font.then(ByteData.sublistView))).load();
      });
      await tester.pump();

      expect(await pixels(tester, face('Reverb', 1)), isNot(before));
    });

    testWidgets('looks like no other pedal, for every look, with every knob '
        'its face holds', (tester) async {
      await loadTiles(tester);
      final drawn = <String, Uint8List>{};
      for (final MapEntry(key: look, value: spec) in kFxStompSpecs.entries) {
        final now = await pixels(tester, face(look, spec.face.maxKnobs));
        expect(tester.takeException(), isNull, reason: look);
        for (final MapEntry(key: other, value: before) in drawn.entries) {
          expect(now, isNot(before), reason: '$look is drawn as $other');
        }
        drawn[look] = now;
      }
    });

    testWidgets('shows its LED lit, dark and as a lens, on every face', (
      tester,
    ) async {
      for (final kind in FxStompFaceKind.values) {
        final look = kFxStompSpecs.keys.firstWhere(
          (look) => kFxStompSpecs[look]!.face == kind,
        );
        final on = await pixels(tester, face(look, 0));
        final off = await pixels(tester, face(look, 0, led: FxStompLed.off));
        final still = await pixels(
          tester,
          face(look, 0, led: FxStompLed.still),
        );

        expect(off, isNot(on), reason: kind.name);
        expect(still, isNot(on), reason: kind.name);
        expect(still, isNot(off), reason: kind.name);
      }
    });

    testWidgets('changes only its LED when it lights and only its knob when '
        'that turns, clear of the switch', (tester) async {
      // A pixel of the picture is two units of the face.
      const width = 225.0;

      /// Where two pictures differ, in the face's units.
      Rect changed(Uint8List a, Uint8List b) {
        Rect? found;
        for (var i = 0; i < a.length; i += 4) {
          if (a[i] == b[i] && a[i + 1] == b[i + 1] && a[i + 2] == b[i + 2]) {
            continue;
          }
          final at =
              Offset(
                (i ~/ 4 % width.toInt()).toDouble(),
                (i ~/ 4 ~/ width.toInt()).toDouble(),
              ) *
              2;
          final pixel = at & const Size(2, 2);
          found = found?.expandToInclude(pixel) ?? pixel;
        }
        return found!;
      }

      for (final kind in FxStompFaceKind.values) {
        final spec = kFxStompSpecs.values.firstWhere((s) => s.face == kind);
        FxStompFace at(double setting, FxStompLed led) => FxStompFace(
          spec: spec,
          led: led,
          knobs: [
            if (kind.maxKnobs > 0) FxStompKnob(label: 'MIX', setting: setting),
          ],
        );
        final start = await pixels(tester, at(0, FxStompLed.off), width: width);
        final press = fxStompSwitchBounds(kind);
        expect((Offset.zero & kind.size).contains(press.center), isTrue);

        // One pixel of the picture is its own smoothing.
        final led = fxStompLedBounds(kind);
        final lit = changed(
          start,
          await pixels(tester, at(0, FxStompLed.on), width: width),
        );
        expect(led.inflate(2).contains(lit.topLeft), isTrue, reason: '$kind');
        expect(
          led.inflate(2.1).contains(lit.bottomRight),
          isTrue,
          reason: '$kind',
        );
        expect(lit.overlaps(press), isFalse, reason: '$kind');

        for (final knob in fxStompKnobTurnBounds(
          kind,
          at(0, FxStompLed.off).knobs.length,
        )) {
          final turned = changed(
            start,
            await pixels(tester, at(.8, FxStompLed.off), width: width),
          );
          expect(knob.inflate(2).contains(turned.topLeft), isTrue);
          expect(knob.inflate(2.1).contains(turned.bottomRight), isTrue);
          expect(knob.overlaps(press), isFalse, reason: '$kind');
        }
      }
    });

    testWidgets('turns its knob, and prints the value of a dial', (
      tester,
    ) async {
      FxStompFace dial(double setting, String value) => FxStompFace(
        spec: kFxStompSpecs['Volume']!,
        knobs: [FxStompKnob(label: 'VOLUME', setting: setting, value: value)],
      );
      final start = await pixels(tester, dial(.5, '0 dB'));

      expect(await pixels(tester, dial(.9, '0 dB')), isNot(start));
      expect(await pixels(tester, dial(.5, '-12 dB')), isNot(start));
      expect(await pixels(tester, dial(.5, '0 dB')), start);
    });
  });
}
