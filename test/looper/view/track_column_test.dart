import 'dart:async';
import 'dart:typed_data';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_transpose.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/track_column.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  test('a first take held to the loop top names it, whatever Record timing '
      'says', () {
    QueueTiming timing(TrackState state, {required bool top}) => queueTimingOf(
      Track(state: state, pending: true),
      GridDivision.bar,
      startsAtLoopTop: top,
    );
    expect(timing(TrackState.empty, top: true), QueueTiming.loopStart);
    expect(timing(TrackState.empty, top: false), QueueTiming.bar);
    expect(timing(TrackState.recording, top: true), QueueTiming.bar);
  });

  group('trackPedalVerb (Main: an action shows only when not select)', () {
    String? verb(
      Track track, {
      InteractionMode mode = InteractionMode.record,
      LooperMode looperMode = LooperMode.song,
      bool? section,
      bool queued = false,
      bool parked = false,
    }) => trackPedalVerb(
      l10n,
      track,
      mode: mode,
      looperMode: looperMode,
      section:
          section ??
          (looperMode == LooperMode.song || looperMode == LooperMode.band),
      queued: queued,
      parked: parked,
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

    test('Mute names Mute and Unmute on recorded tracks, in every loop '
        'mode', () {
      const mute = InteractionMode.mute;
      const playing = Track(state: TrackState.playing, lengthFrames: 10);
      const muted = Track(
        state: TrackState.playing,
        muted: true,
        lengthFrames: 10,
      );
      for (final loop in LooperMode.values) {
        expect(verb(playing, mode: mute, looperMode: loop), 'Mute');
        expect(verb(muted, mode: mute, looperMode: loop), 'Unmute');
        expect(verb(const Track(), mode: mute, looperMode: loop), isNull);
      }
      expect(verb(playing, mode: mute, queued: true), isNull);
      expect(
        verb(const Track(state: TrackState.recording), mode: mute),
        isNull,
      );
    });

    test('Mute on a stopped track: Play while others run, and Mute once '
        'all are stopped', () {
      const stopped = Track(state: TrackState.stopped, lengthFrames: 10);
      String? word(LooperMode loop, {bool parked = false}) => verb(
        stopped,
        mode: InteractionMode.mute,
        looperMode: loop,
        parked: parked,
      );
      expect(word(LooperMode.multi), 'Play');
      expect(word(LooperMode.band), 'Play next');
      expect(word(LooperMode.multi, parked: true), 'Mute');
      // Song's Mute only mutes.
      expect(word(LooperMode.song, parked: true), 'Mute');
    });

    test('a Band rhythm track names no section action (SEG-203)', () {
      const stopped = Track(state: TrackState.stopped, lengthFrames: 10);
      String? word(Track track, InteractionMode mode) =>
          verb(track, mode: mode, looperMode: LooperMode.band, section: false);
      expect(word(stopped, InteractionMode.record), isNull);
      expect(word(const Track(), InteractionMode.record), isNull);
      expect(word(stopped, InteractionMode.mute), 'Play');
    });

    test('a foot mode, Multi and a queued action name nothing', () {
      expect(verb(const Track(), mode: InteractionMode.fade), isNull);
      expect(verb(const Track(), looperMode: LooperMode.multi), isNull);
      expect(verb(const Track(), queued: true), isNull);
    });
  });

  testWidgets('the Transpose chip keeps one width, the unit giving way to an '
      'ellipsis until the pitch is heard', (tester) async {
    Future<List<String?>> texts(int semitones, TransposeStatus status) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.neon,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Center(
            child: TransposeChip(semitones: semitones, status: status),
          ),
        ),
      );
      expect(tester.getSize(find.byType(TransposeChip)), const Size(88, 44));
      return [
        for (final text in tester.widgetList<Text>(find.byType(Text)))
          text.data,
      ];
    }

    expect(await texts(2, TransposeStatus.sounding), ['+2', 'st']);
    expect(await texts(-12, TransposeStatus.pending), ['−12', '…']);
    expect(await texts(3, TransposeStatus.refused), ['+3', 'st']);
  });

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

    testWidgets('a chain held off for room wears the FX chip of an off one', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(456, 936)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final driven = Track(
        state: TrackState.playing,
        lengthFrames: 48000,
        effects: [BuiltInEffect(type: TrackEffectType.drive)],
      );
      for (final (held, chip) in [
        (const <FxAddress>{}, FxChip.active),
        ({const FxAddress(stage: FxStage.track)}, FxChip.bypassed),
      ]) {
        when(() => bloc.state)
            .thenReturn(LooperState(tracks: [driven], fxHeld: held));
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey(chip),
            theme: AppTheme.neon,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: RepositoryProvider<LooperRepository>.value(
              value: repository,
              child: BlocProvider<LooperBloc>.value(
                value: bloc,
                child: Scaffold(
                  body: TrackColumn(
                    track: driven,
                    name: 'BOOM',
                    selected: false,
                    mode: InteractionMode.record,
                    view: TrackView.values.first,
                  ),
                ),
              ),
            ),
          ),
        );
        expect(
          tester.widget<TrackColumnHeader>(find.byType(TrackColumnHeader)).fx,
          chip,
        );
      }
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
