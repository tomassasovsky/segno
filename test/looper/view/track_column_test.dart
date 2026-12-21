import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/track_column.dart';
import 'package:segno/theme/theme.dart';

void main() {
  group(TrackColumnHeader, () {
    Future<void> header(WidgetTester tester, {required bool muted}) =>
        tester.pumpWidget(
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

    testWidgets('a muted track wears the 44 px Unmute square, and the name '
        'keeps its room', (tester) async {
      await header(tester, muted: false);
      final unmuted = nameRoom(tester);
      expect(find.byKey(const Key('tracks_mute_0')), findsNothing);
      expect(
        tester.getSize(find.byKey(const Key('tracks_fx_0'))),
        const Size(56, 44),
      );

      await header(tester, muted: true);
      expect(
        tester.getSize(find.byKey(const Key('tracks_mute_0'))),
        const Size(44, 44),
      );
      expect(nameRoom(tester), lessThan(unmuted));
      expect(find.bySemanticsLabel('Unmute GUITAR'), findsOneWidget);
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
