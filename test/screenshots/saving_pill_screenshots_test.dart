@Tags(['screenshots'])
library;

import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/stage_band_status.dart';
import 'package:segno/performance/performance.dart';
import 'package:segno/theme/theme.dart';

import '../helpers/helpers.dart';

class _Recorder extends MockCubit<PerformanceRecorderState>
    implements PerformanceRecorderCubit;

/// The REC timer and the SAVING pill at the console's size and at four
/// times it, for checking their alignment (SEG-242). Renders only with
/// `--update-goldens`, like the other suites here.
void main() {
  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  const elapsed = Duration(minutes: 3, seconds: 42);
  for (final (name, locale, large, ratio) in const [
    ('en', Locale('en'), false, 1.0),
    ('es', Locale('es'), false, 1.0),
    ('en_large', Locale('en'), true, 1.0),
    ('es_large', Locale('es'), true, 1.0),
    ('en', Locale('en'), false, 4.0),
    ('es', Locale('es'), false, 4.0),
    ('en_large', Locale('en'), true, 4.0),
    ('es_large', Locale('es'), true, 4.0),
  ]) {
    testWidgets('the saving pill, close up: $name ${ratio}x', (tester) async {
      tester.view
        ..physicalSize = const Size(400, 100) * ratio
        ..devicePixelRatio = ratio;
      addTearDown(tester.view.reset);
      final states = StreamController<PerformanceRecorderState>();
      addTearDown(states.close);
      final recorder = _Recorder();
      whenListen(
        recorder,
        states.stream,
        initialState: const PerformanceRecorderIdle(),
      );
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.neon,
          locale: locale,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: true,
              textScaler: large ? const SmallTextScaler() : null,
            ),
            child: child!,
          ),
          home: MultiRepositoryProvider(
            providers: [
              RepositoryProvider(create: (_) => SavedNoticeHold()),
              BlocProvider<PerformanceRecorderCubit>.value(value: recorder),
            ],
            child: Scaffold(
              backgroundColor: StagePalette.standard.ground,
              body: const Center(child: StageRecTimer()),
            ),
          ),
        ),
      );
      for (final (face, state) in <(String, PerformanceRecorderState)>[
        (
          'rec',
          const PerformanceRecorderArmed(elapsed: elapsed, overrun: false),
        ),
        ('stopping', const PerformanceRecorderFinalizing(elapsed: elapsed)),
        for (final percent in [3, 39, 96])
          ('$percent', PerformanceRecorderRendering(percent: percent)),
        (
          '100',
          const PerformanceRecorderCompleted(PerformanceRecordDone('/a')),
        ),
      ]) {
        states.add(state);
        await tester.pump();
        // Past the least time SAVING takes, short of the full pill's hold.
        final percent = find.byKey(const Key('stage_saving_percent'));
        for (var frame = 0; frame < 100; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          if (face == '100' && tester.widget<AppText>(percent).data == '100%') {
            break;
          }
        }
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile(
            'goldens/saving_pill_${name}_${face}_${ratio.toInt()}x.png',
          ),
        );
      }
      await tester.pumpAndSettle();
    }, skip: !rendersScreenshots);
  }
}
