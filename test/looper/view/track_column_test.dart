import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/track_column.dart';
import 'package:segno/looper/view/tracks_view.dart';
import 'package:segno/theme/theme.dart';

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  group('trackPedalVerb (Main: an action shows only when not select)', () {
    String? verb(
      Track track, {
      InteractionMode mode = InteractionMode.record,
      LooperMode looperMode = LooperMode.song,
      bool queued = false,
    }) => trackPedalVerb(
      l10n,
      track,
      mode: mode,
      looperMode: looperMode,
      queued: queued,
    );

    test('Mute mode names Mute, or Unmute on a muted track', () {
      const playing = Track(state: TrackState.playing, lengthFrames: 10);
      expect(verb(playing, mode: InteractionMode.mute), 'Mute');
      expect(
        verb(
          const Track(state: TrackState.playing, lengthFrames: 10, muted: true),
          mode: InteractionMode.mute,
        ),
        'Unmute',
      );
      expect(verb(const Track(), mode: InteractionMode.mute), isNull);
    });

    test('a Song names Record on an empty section and Play next on a '
        'recorded one that waits', () {
      expect(verb(const Track()), 'Record');
      expect(
        verb(const Track(state: TrackState.stopped, lengthFrames: 10)),
        'Play next',
      );
      expect(
        verb(const Track(state: TrackState.playing, lengthFrames: 10)),
        isNull,
      );
    });

    test('Multi and a queued action name nothing', () {
      expect(verb(const Track(), looperMode: LooperMode.multi), isNull);
      expect(verb(const Track(), queued: true), isNull);
    });
  });

  group(ClearingBar, () {
    testWidgets('names the track and fills as the hold does', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.neon,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SizedBox(
                width: 456,
                child: ClearingBar(
                  name: 'BOOM',
                  fillTime: Duration(seconds: 1),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text('Clearing BOOM · keep holding'), findsOneWidget);
      double fill() => tester
          .widget<FractionallySizedBox>(find.byType(FractionallySizedBox))
          .widthFactor!;
      expect(fill(), 0);
      await tester.pump(const Duration(milliseconds: 500));
      expect(fill(), closeTo(0.5, 0.01));
      await tester.pump(const Duration(milliseconds: 600));
      expect(fill(), 1);
      expect(
        tester.getSize(find.byType(ClearingBar)).height,
        ClearingBar.height,
      );
    });
  });
}
