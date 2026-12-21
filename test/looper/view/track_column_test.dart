import 'dart:async';
import 'dart:typed_data';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/track_column.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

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

  group('the clearing bar in every view (TrackCol)', () {
    late LooperBloc bloc;
    late LooperRepository repository;
    const track = Track(state: TrackState.playing, lengthFrames: 48000);

    setUp(() {
      bloc = _MockLooperBloc();
      repository = _MockLooperRepository();
      when(() => repository.playheads)
          .thenAnswer((_) => const Stream<Playhead>.empty());
      when(() => repository.playhead).thenReturn(const Playhead());
      when(() => repository.meterLevels)
          .thenAnswer((_) => const Stream<MeterLevels>.empty());
      when(() => repository.meters).thenReturn(const MeterLevels());
      when(() => repository.readTrackWaveform(any()))
          .thenReturn(Float32List(0));
      const state = LooperState(
        status: EngineStatus(sampleRate: 48000),
        tracks: [track],
      );
      when(() => bloc.state).thenReturn(state);
      whenListen(bloc, const Stream<LooperState>.empty(), initialState: state);
    });

    for (final view in TrackView.values) {
      testWidgets('${view.name} shows Clearing while the pedal is held', (
        tester,
      ) async {
        tester.view
          ..physicalSize = const Size(456, 936)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.neon,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: RepositoryProvider<LooperRepository>.value(
              value: repository,
              child: BlocProvider<LooperBloc>.value(
                value: bloc,
                child: Scaffold(
                  body: TrackColumn(
                    track: track,
                    name: 'BOOM',
                    selected: false,
                    mode: InteractionMode.record,
                    view: view,
                    clearFill: const TrackClearHold(
                      channel: 0,
                      fillTime: Duration(seconds: 1),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        expect(find.byKey(const Key('tracks_clearing_0')), findsOneWidget);
        expect(find.text('Clearing BOOM · keep holding'), findsOneWidget);
      });
    }
  });
}

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockLooperRepository extends Mock implements LooperRepository;
