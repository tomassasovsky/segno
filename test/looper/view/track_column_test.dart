import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/track_column.dart';
import 'package:segno/theme/theme.dart';

void main() {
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
  });
}
