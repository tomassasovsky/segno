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

    test('Mute mode, Multi and a queued action name nothing: Mute and '
        'Unmute are the speaker squares', () {
      expect(verb(const Track(), mode: InteractionMode.mute), isNull);
      expect(verb(const Track(), looperMode: LooperMode.multi), isNull);
      expect(verb(const Track(), queued: true), isNull);
    });
  });

  group(TrackColumnHeader, () {
    Future<void> header(
      WidgetTester tester, {
      required bool muted,
      bool muteChip = false,
    }) => tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.neon,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Material(
          child: Center(
            child: SizedBox(
              width: 456,
              child: TrackColumnHeader(
                channel: 0,
                name: 'GUITAR',
                muted: muted,
                fx: FxChip.active,
                muteChip: muteChip,
              ),
            ),
          ),
        ),
      ),
    );

    double nameRoom(WidgetTester tester) => tester
        .getSize(
          find.ancestor(
            of: find.byKey(const Key('tracks_name_0')),
            matching: find.byType(Align),
          ),
        )
        .width;

    testWidgets('the name keeps the same room muted and unmuted, and every '
        'chip is 44 high', (tester) async {
      await header(tester, muted: false, muteChip: true);
      final unmuted = nameRoom(tester);
      expect(
        tester.getSize(find.byKey(const Key('tracks_mute_0'))),
        const Size(44, 44),
      );
      expect(
        tester.getSize(find.byKey(const Key('tracks_fx_0'))),
        const Size(56, 44),
      );
      expect(find.bySemanticsLabel('Mute GUITAR'), findsOneWidget);

      await header(tester, muted: true);
      await tester.pumpAndSettle();
      expect(nameRoom(tester), unmuted);
      expect(
        tester.getSize(find.byKey(const Key('tracks_mute_0'))),
        const Size(44, 44),
      );
      expect(find.bySemanticsLabel('Unmute GUITAR'), findsOneWidget);
    });

    testWidgets('the pedal word chip is 44 high like the other chips', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.neon,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Material(
            child: Center(
              child: SizedBox(
                width: 456,
                child: TrackColumnHeader(
                  channel: 0,
                  name: 'VERSE',
                  muted: false,
                  fx: FxChip.active,
                  pedalVerb: 'Play next',
                ),
              ),
            ),
          ),
        ),
      );
      expect(
        tester.getSize(find.byKey(const Key('tracks_verb_0'))).height,
        TrackColumnHeader.boxSize,
      );
      expect(find.text('Play next'), findsOneWidget);
    });

    testWidgets('Mute and Unmute are one button: the old glyph fades out '
        'before the new one fades in (rule 7)', (tester) async {
      await header(tester, muted: false, muteChip: true);
      final chip = find.byKey(const Key('tracks_mute_0'));
      final state = tester.state(chip);
      double glyph() => tester
          .widget<Opacity>(
            find.descendant(of: chip, matching: find.byType(Opacity)),
          )
          .opacity;
      SpeakerPainter painter() =>
          tester
                  .widget<CustomPaint>(
                    find
                        .descendant(
                          of: chip,
                          matching: find.byType(CustomPaint),
                        )
                        .last,
                  )
                  .painter!
              as SpeakerPainter;

      await header(tester, muted: true);
      expect(tester.state(chip), same(state));
      await tester.pump(const Duration(milliseconds: 40));
      expect(painter().muted, isFalse);
      expect(glyph(), lessThan(1));
      await tester.pump(const Duration(milliseconds: 80));
      expect(painter().muted, isTrue);
      await tester.pumpAndSettle();
      expect(glyph(), 1);
      expect(painter().muted, isTrue);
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

    testWidgets('starts where the hold already is', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.neon,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(
            body: SizedBox(
              width: 456,
              child: ClearingBar(
                name: 'BOOM',
                fillTime: Duration(seconds: 1),
                elapsed: Duration(milliseconds: 600),
              ),
            ),
          ),
        ),
      );
      expect(
        tester
            .widget<FractionallySizedBox>(find.byType(FractionallySizedBox))
            .widthFactor,
        closeTo(0.6, 0.01),
      );
    });
  });
}
