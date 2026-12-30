import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/view/sound/board/board_deck.dart';
import 'package:segno/looper/view/sound/board/board_header.dart';
import 'package:segno/looper/view/sound/board/board_layout.dart';
import 'package:segno/looper/view/sound/board/board_scroll.dart';
import 'package:segno/looper/view/sound/board/board_strip.dart';
import 'package:segno/looper/view/sound/sound_page.dart';
import 'package:segno/theme/page_transitions.dart';

import '../../../helpers/sound_harness.dart';
import '../../../helpers/text_fit.dart';

/// The page's animations against the approved prototype's: each row holds what
/// the browser computes for the prototype at these moments.
void main() {
  setUpAll(loadBundledFonts);

  const moments = [0, 40, 80, 120, 160, 200, 240, 320, 420];
  const pedal = 't0-0 0 Compressor';

  Finder key(String name) => find.byKey(Key(name));

  /// Waits for everything but the light on the cables, which never stops.
  Future<void> calm(WidgetTester tester) async {
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 40));
    }
  }

  /// How much of [at] shows, through everything around it.
  double shown(Finder at) {
    var opacity = 1.0;
    void read(Widget widget) => opacity *= switch (widget) {
      Opacity(:final opacity) => opacity,
      FadeTransition(:final opacity) => opacity.value,
      _ => 1,
    };
    final element = at.evaluate().single;
    read(element.widget);
    element.visitAncestorElements((each) {
      read(each.widget);
      return true;
    });
    return opacity;
  }

  /// Runs on from the change just made and compares [read] with [prototype].
  Future<void> follow(
    WidgetTester tester,
    Map<String, (double Function() read, List<double> prototype, double near)>
    values,
  ) async {
    await tester.pump();
    for (final (i, at) in moments.indexed) {
      if (i > 0) {
        await tester.pump(Duration(milliseconds: at - moments[i - 1]));
      }
      for (final MapEntry(key: name, value: (read, prototype, near))
          in values.entries) {
        if (i >= prototype.length) continue;
        expect(read(), closeTo(prototype[i], near), reason: '$name at $at ms');
      }
    }
  }

  void testSound(
    String name,
    Future<void> Function(WidgetTester tester) body,
  ) => testWidgets(name, (tester) async {
    await SoundHarness().pump(
      tester,
      rig: soundPedalRig(),
      cursor: 0,
      moving: true,
    );
    await calm(tester);
    await body(tester);
  });

  Offset face(WidgetTester tester) =>
      tester.getRect(soundPedalArt(pedal)).topCenter + const Offset(0, 60);

  testWidgets('a pedal opening close up leaves the bottom row alone', (
    tester,
  ) async {
    await SoundHarness().pump(tester, rig: soundPedalRig(), cursor: 0);
    await calm(tester);
    final rebuilt = <Type>{};
    debugOnRebuildDirtyWidget = (element, _) =>
        rebuilt.add(element.widget.runtimeType);
    await tester.tapAt(tester.getCenter(soundPedalArt(pedal)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    debugOnRebuildDirtyWidget = null;
    expect(rebuilt, contains(SoundView));
    expect(rebuilt, isNot(contains(BoardStrip)));
  });

  testWidgets('the board already stands on the first frame of its page, '
      'which its way in is a picture of', (tester) async {
    const home = Key('home');
    await SoundHarness().pump(
      tester,
      rig: soundPedalRig(),
      cursor: 0,
      moving: true,
      page: const SizedBox(key: home),
    );
    Navigator.of(tester.element(key('home')))
        .push(desktopPageRoute<void>((_) => const SoundPage()))
        .ignore();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(shown(soundPedalArt(pedal)), 1);
    final stands = tester.getRect(soundPedalArt(pedal));
    await calm(tester);
    expect(tester.getRect(soundPedalArt(pedal)), stands);
  });

  testWidgets('the deck comes in under the sixth pedal, and goes again', (
    tester,
  ) async {
    final sound = LiveSound();
    await sound.pump(
      tester,
      tracks: [
        (
          inputs: [
            (0, ['Compressor']),
          ],
          shared: ['Reverb', 'Delay', 'Chorus', 'Amp'],
        ),
      ],
      page: const SoundPage(initial: FxDestination.recordedTrack(0)),
      moving: true,
    );
    double shown() => tester
        .widget<BoardDecks>(find.byType(BoardDecks))
        .motion
        .deckShown(BoardDeck.whole);
    double wide() => tester
        .widget<BoardDecks>(find.byType(BoardDecks))
        .motion
        .value('weight');
    Future<void> goes({required bool up}) async {
      var (deck, cable) = (shown(), wide());
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        // No step of it is a jump.
        expect((shown() - deck).abs(), lessThan(0.25));
        expect(up ? shown() >= deck : shown() <= deck, isTrue);
        expect(up ? wide() <= cable : wide() >= cable, isTrue);
        (deck, cable) = (shown(), wide());
      }
    }

    void have(int count) => sound.repository.setTrackEffects(
      channel: 0,
      effects: [for (var i = 0; i < count; i++) soundPedal('m$i', 'Delay')],
    );
    expect((shown(), wide()), (0, 100));
    have(5);
    sound.poll();
    await goes(up: true);
    expect((shown(), wide()), (1, 60));
    have(4);
    sound.poll();
    await goes(up: false);
    expect((shown(), wide()), (0, 100));
  });

  testSound('the close-up slides and fades in and out', (tester) async {
    final swap = key('board_swap');
    final ground = find.descendant(
      of: key('board_dim'),
      matching: find.byType(ColoredBox),
    );
    await tester.tapAt(face(tester));
    await calm(tester);
    final home = tester.getRect(swap).left;
    double by() => tester.getRect(swap).left - home;
    await tester.tap(key('sound_back'));
    await follow(tester, {
      'fade out': (
        () => shown(swap),
        [1, 0.746, 0.373, 0.156, 0.048, 0.005, 0],
        0.02,
      ),
      'slide out': (
        by,
        [0, 20.665, 34.183, 41.527, 45.51, 47.739, 48.989, 49.945],
        0.6,
      ),
      'ground out': (
        () => shown(ground),
        [1, 0.848, 0.555, 0.317, 0.166, 0.075, 0.024, 0],
        0.02,
      ),
    });
    await calm(tester);
    await tester.tapAt(face(tester));
    await follow(tester, {
      'fade in': (
        () => shown(swap),
        [0, 0.254, 0.627, 0.844, 0.952, 0.995, 1],
        0.02,
      ),
      'slide in': (
        by,
        [50, 29.335, 15.817, 8.473, 4.49, 2.261, 1.011, 0.055, 0],
        0.6,
      ),
      'ground in': (
        () => shown(ground),
        [0, 0.152, 0.445, 0.683, 0.834, 0.925, 0.976, 1],
        0.02,
      ),
    });
  });

  testSound('a pedal going back from its close-up stays in front', (
    tester,
  ) async {
    bool front() {
      final all = find.byWidgetPredicate((_) => true).evaluate().toList();
      final back = all.indexOf(key('board_dim').evaluate().single);
      final at = all.indexOf(
        find.byKey(const ValueKey(('board_pedal', pedal))).evaluate().single,
      );
      return at > back;
    }

    await tester.tapAt(face(tester));
    await calm(tester);
    await tester.tap(key('sound_back'));
    await tester.pump();
    expect(front(), isTrue);
    await tester.pump(const Duration(milliseconds: 240));
    expect(front(), isTrue);
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pump();
    expect(front(), isFalse);
    await calm(tester);
  });

  testSound('Remove comes down and the header dims as a pedal lifts', (
    tester,
  ) async {
    final finger = await tester.startGesture(face(tester));
    await finger.moveBy(const Offset(0, 30));
    await calm(tester);
    final pill = find.text('Remove').last;
    final home = tester.getRect(pill).top;
    await finger.up();
    await calm(tester);
    final again = await tester.startGesture(face(tester));
    await again.moveBy(const Offset(0, 30));
    await follow(tester, {
      'fade': (
        () => shown(pill),
        [0, 0.206, 0.552, 0.782, 0.91, 0.976, 0.999, 1],
        0.02,
      ),
      'slide': (
        () => tester.getRect(pill).top - home,
        [-120, -95.237, -53.809, -26.188, -10.765, -2.925, -0.105],
        1,
      ),
      'header': (
        () => shown(find.byType(BoardHeader)),
        [1, 0.749, 0.42, 0.248, 0.171, 0.15],
        0.02,
      ),
    });
    await again.up();
    await calm(tester);
  });

  testSound('the row grows into faders as the board goes', (tester) async {
    await tester.tap(key('board_levels'));
    await follow(tester, {
      'height': (
        () => tester.getSize(find.byType(BoardStrip)).height,
        [206, 497.812, 706.641, 823, 885.984, 921.766, 942.828, 962.5, 968],
        3,
      ),
      'board': (
        () => shown(key('board_speaker')),
        [1, 0.794, 0.448, 0.218, 0.09, 0.024, 0.001, 0],
        0.02,
      ),
    });
    await calm(tester);
  });

  testSound('a menu grows from its corner', (tester) async {
    await tester.tap(key('board_outputs'));
    await calm(tester);
    final row = key('board_output_0');
    final width = tester.getRect(row).width;
    await tester.tap(key('board_outputs'));
    await calm(tester);
    await tester.tap(key('board_outputs'));
    await follow(tester, {
      'fade': (() => shown(row), [0, 0.346, 0.741, 0.925, 0.993, 1], 0.02),
      'grow': (
        () => tester.getRect(row).width / width,
        [0.94, 0.973, 0.989, 0.996, 0.999, 1],
        0.002,
      ),
    });
    await calm(tester);
  });

  testSound('a tile shrinks under a finger at once and eases back', (
    tester,
  ) async {
    final tile = find.byKey(
      const ValueKey((
        'board_tile',
        ChainSpot(FxDestination.recordedTrack(2)) as SoundSpot,
      )),
    );
    final body = find
        .descendant(of: tile, matching: find.byType(AnimatedContainer))
        .first;
    final width = tester.getRect(body).width;
    double size() => tester.getRect(body).width / width;
    final finger = await tester.startGesture(tester.getCenter(tile));
    await tester.pump();
    expect(size(), closeTo(0.96, 0.001));
    await finger.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    // The same curve as the board's fade above: 0.552 of the way at 80 ms.
    expect(size(), closeTo(0.96 + 0.04 * 0.552, 0.002));
    await calm(tester);
    expect(size(), 1);
  });

  testSound('a finger that slides the row lets its tile go', (tester) async {
    final tile = find.byKey(
      const ValueKey((
        'board_tile',
        ChainSpot(FxDestination.recordedTrack(2)) as SoundSpot,
      )),
    );
    final finger = await tester.startGesture(tester.getCenter(tile));
    await tester.pump();
    await finger.moveBy(const Offset(kTouchSlop + 4, 0));
    await calm(tester);
    final scale = tester.widget<AnimatedScale>(
      find.descendant(of: tile, matching: find.byType(AnimatedScale)).first,
    );
    expect(scale.scale, 1);
    await finger.up();
    await calm(tester);
  });

  test('the row slides to a tile as the prototype steps', () {
    const way = 300.0;
    const glide = BoardGlide(way);
    var left = way;
    for (var frame = 1; left > 1; frame++) {
      left -= left * 0.2 + 1;
      final t = frame / 60 / (glide.duration.inMicroseconds / 1e6);
      if (t >= 1) break;
      expect(way * (1 - glide.transform(t)), closeTo(left, 0.5));
    }
  });

  test('a flick runs on as the prototype does, and stops at the end', () {
    Simulation run(double velocity, {double most = 5000}) =>
        const BoardFlick().createBallisticSimulation(
          FixedScrollMetrics(
            minScrollExtent: 0,
            maxScrollExtent: most,
            pixels: 0,
            viewportDimension: 400,
            axisDirection: AxisDirection.right,
            devicePixelRatio: 1,
          ),
          velocity,
        )!;
    var at = 0.0;
    var speed = 20.0;
    final flick = run(speed * 60);
    for (var frame = 1; frame <= 40; frame++) {
      at += speed;
      speed *= 0.94;
      expect(flick.x(frame / 60), closeTo(at, math.max(2, at * 0.04)));
    }
    expect(run(1200, most: 100).x(1), 100);
  });
}
