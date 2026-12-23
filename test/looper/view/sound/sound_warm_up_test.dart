import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/still_picture.dart';
import 'package:segno/looper/view/sound/sound_page.dart';
import 'package:segno/looper/view/sound/sound_warm_up.dart';

import '../../../helpers/sound_harness.dart';
import '../../../helpers/text_fit.dart';

void main() {
  setUpAll(loadBundledFonts);
  setUp(StillPicture.forget);

  /// The board's rig with every track in [state].
  LooperState rig(TrackState state) => LooperState(
    tracks: [
      for (var i = 0; i < 8; i++)
        Track(
          channel: i,
          state: state,
          lengthFrames: 48000,
          effects: [soundPedal('t$i', 'Reverb')],
          lanes: const [Lane(lengthFrames: 48000)],
        ),
    ],
    status: soundBoardRig().status,
    outputBusCount: 2,
  );

  const stage = SoundWarmUp(child: ColoredBox(color: Color(0xFF000000)));
  final page = find.byType(SoundPage, skipOffstage: false);

  int taken(WidgetTester tester) => tester
      .renderObjectList<RenderStillPicture>(
        find.byType(StillPicture, skipOffstage: false),
      )
      .fold(0, (sum, each) => sum + each.taken);

  group(SoundWarmUp, () {
    testWidgets('lays the page out for a moment, unseen and untouchable', (
      tester,
    ) async {
      final sound = SoundHarness();
      await sound.pump(tester, rig: rig(TrackState.stopped), page: stage);
      expect(page, findsNothing);
      await tester.pump(const Duration(seconds: 2));
      expect(page, findsOneWidget);
      expect(taken(tester), 0, reason: 'a frame draws none of it at once');

      final hit = tester.hitTestOnBinding(const Offset(960, 540));
      expect(
        hit.path.map((each) => each.target).whereType<RenderStillPicture>(),
        isEmpty,
      );
      var before = 0;
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final now = taken(tester);
        expect(now - before, lessThanOrEqualTo(1));
        before = now;
      }
      expect(before, greaterThan(1));

      SnapshotController picture() => tester
          .widget<SnapshotWidget>(
            find
                .ancestor(
                  of: page,
                  matching: find.byType(SnapshotWidget, skipOffstage: false),
                )
                .first,
          )
          .controller;
      expect(picture().allowSnapshotting, isFalse);
      await tester.pump(const Duration(seconds: 3));
      expect(
        picture().allowSnapshotting,
        isTrue,
        reason: 'the last frame is the picture its way in needs',
      );
      await tester.pump();
      expect(page, findsNothing);
      await tester.pump(const Duration(seconds: 10));
      expect(page, findsNothing, reason: 'once is enough');
    });

    testWidgets('the page opens on the pictures it left', (tester) async {
      final sound = SoundHarness();
      await sound.pump(tester, rig: rig(TrackState.stopped), page: stage);
      await tester.pump(const Duration(seconds: 2));
      for (var i = 0; i < 220; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(page, findsNothing);
      await SoundHarness().pump(tester, rig: rig(TrackState.stopped));
      expect(find.byType(StillPicture), findsWidgets);
      expect(taken(tester), 0);
    });

    for (final state in [TrackState.recording, TrackState.playing]) {
      testWidgets('waits while a track is ${state.name}', (tester) async {
        final sound = SoundHarness();
        await sound.pump(tester, rig: rig(state), page: stage);
        await tester.pump(const Duration(seconds: 9));
        expect(page, findsNothing);
        await tester.pumpWidget(const SizedBox());
      });
    }
  });
}
