import 'package:flutter_test/flutter_test.dart';
import 'package:segno/common/still_picture.dart';
import 'package:segno/looper/view/sound/board/board_ahead.dart';
import 'package:segno/looper/view/sound/board/board_closeup.dart';
import 'package:segno/looper/view/sound/board/board_header.dart';

import '../../../../helpers/sound_harness.dart';
import '../../../../helpers/text_fit.dart';

void main() {
  setUpAll(loadBundledFonts);
  setUp(StillPicture.forget);

  const pedals = ['t0-0 0 Compressor', 't0-0 1 Overdrive', 't0 Reverb'];
  final ahead = find.descendant(
    of: find.byType(BoardAhead),
    matching: find.byType(BoardCloseUp, skipOffstage: false),
    skipOffstage: false,
  );

  /// Runs on for [time] and returns the pedals whose controls were prepared.
  Future<Set<String>> prepared(
    WidgetTester tester, [
    Duration time = const Duration(seconds: 2),
  ]) async {
    final seen = <String>{};
    const step = Duration(milliseconds: 16);
    for (var t = Duration.zero; t < time; t += step) {
      await tester.pump(step);
      seen.addAll(
        tester.widgetList<BoardCloseUp>(ahead).map((each) => each.pedal.id),
      );
    }
    return seen;
  }

  Future<void> pump(WidgetTester tester) => SoundHarness().pump(
    tester,
    rig: soundPedalRig(),
    cursor: 0,
    moving: true,
  );

  Future<void> open(WidgetTester tester, String pedal) =>
      tester.tapAt(tester.getCenter(soundPedalArt(pedal)));

  int taken(WidgetTester tester) => tester
      .renderObjectList<RenderStillPicture>(
        find.byType(StillPicture, skipOffstage: false),
      )
      .fold(0, (sum, each) => sum + each.taken);

  group(BoardAhead, () {
    testWidgets('waits for the board to be at rest, and prepares each pedal '
        'once', (tester) async {
      await pump(tester);
      await open(tester, pedals.last);
      expect(await prepared(tester), isEmpty);
      await tester.tapAt(const Offset(960, 860));
      expect(await prepared(tester, const Duration(seconds: 3)), isNotEmpty);
      expect(find.byType(BoardCloseUp), findsNothing);
      expect(ahead, findsNothing);
      expect(await prepared(tester), isEmpty);
    });

    for (final pedal in pedals) {
      testWidgets('$pedal opens on the pictures made of it', (tester) async {
        await pump(tester);
        await prepared(tester, const Duration(seconds: 3));
        final before = taken(tester);
        await open(tester, pedal);
        await prepared(tester);
        expect(find.byType(BoardCloseUp), findsOneWidget);
        expect(taken(tester), lessThanOrEqualTo(before));
      });
    }
  });

  testWidgets('the header stays as it is when the controls have gone', (
    tester,
  ) async {
    await pump(tester);
    await open(tester, pedals.first);
    await prepared(tester);
    final header = tester.element(find.byType(BoardHeader));
    await tester.tapAt(const Offset(960, 860));
    await prepared(tester);
    expect(find.byType(BoardCloseUp), findsNothing);
    expect(tester.element(find.byType(BoardHeader)), same(header));
  });
}
