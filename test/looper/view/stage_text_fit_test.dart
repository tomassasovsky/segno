import 'dart:async';
import 'dart:typed_data';

import 'package:backing_repository/backing_repository.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/model/record_timing.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:segno/looper/view/stage_lock_layer.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/performance/performance.dart';
import 'package:segno/session/session.dart';
import 'package:segno/settings/appearance/cubit/appearance_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno/tuner/cubit/tuner_cubit.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';
import '../../helpers/test_log.dart';
import '../../helpers/text_fit.dart';

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockLooperRepository extends Mock implements LooperRepository;

class _MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

class _MockPerformanceRecorderCubit extends MockCubit<PerformanceRecorderState>
    implements PerformanceRecorderCubit;

class _MockAudioSetupCubit extends MockCubit<AudioSetupState>
    implements AudioSetupCubit;

class _MockTunerCubit extends MockCubit<TunerState> implements TunerCubit;

class _MockTempoCubit extends MockCubit<TempoState> implements TempoCubit;

class _MockRecordTimingCubit extends MockCubit<RecordTimingState>
    implements RecordTimingCubit;

/// The band's start rule reads the default record timing (SEG-228).
RecordTimingCubit _recordTiming([
  RecordTiming timing = RecordTiming.loopStart,
]) {
  final cubit = _MockRecordTimingCubit();
  whenListen(
    cubit,
    const Stream<RecordTimingState>.empty(),
    initialState: RecordTimingState(
      defaultTiming: timing,
      recordTimingReady: true,
    ),
  );
  return cubit;
}

/// Every text on the stage shows in full on the console's main screen, in
/// the faces the app bundles (#1524). The test font's square glyphs would
/// measure nothing the console draws, so the bundled faces are loaded.
void main() {
  setUpAll(loadBundledFonts);

  late LooperBloc bloc;
  late TracksCubit tracks;
  late AppearanceCubit appearance;
  late ControlCubit control;
  late LooperRepository repository;
  late SettingsRepository settings;
  late MixSettingsCoordinator mixSettings;

  setUp(() {
    settings = SettingsRepository(store: FakeKeyValueStore());
    bloc = _MockLooperBloc();
    tracks = TracksCubit(settings: settings);
    appearance = AppearanceCubit(settings: settings);
    repository = _MockLooperRepository();
    when(() => repository.meters).thenReturn(const MeterLevels());
    when(() => repository.meterLevels)
        .thenAnswer((_) => const Stream<MeterLevels>.empty());
    when(() => repository.playhead).thenReturn(const Playhead());
    when(() => repository.playheads)
        .thenAnswer((_) => const Stream<Playhead>.empty());
    when(() => repository.sessionRevision).thenReturn(0);
    when(() => repository.bounceRevision).thenReturn(0);
    when(() => repository.inputSetup).thenReturn(const InputSetup.empty());
    when(() => repository.laneCount(any())).thenReturn(1);
    when(() => repository.fxReplayConfirmed).thenAnswer(
      (_) => const Stream<({int mixGeneration, int sessionRevision})>.empty(),
    );
    when(() => repository.readTrackWaveform(any())).thenReturn(Float32List(0));
    when(() => repository.mixGeneration).thenReturn(0);
    when(() => repository.state).thenReturn(const LooperState());
    when(() => repository.looperState)
        .thenAnswer((_) => const Stream<LooperState>.empty());
    when(() => repository.rigReplaced).thenAnswer((_) => const Stream.empty());
    when(() => repository.allLaneChains()).thenReturn(const {});
    when(() => repository.allTrackChains()).thenReturn(const {});
    when(() => repository.allTracksEffects).thenReturn(const []);
    when(() => repository.outputEffects(any())).thenReturn(const []);
    when(() => repository.mixSettingsSnapshot)
        .thenReturn(MixSettingsSnapshot());
    when(() => repository.masterGain).thenReturn(1);
    when(() => repository.mixSettingsFailures)
        .thenAnswer((_) => const Stream.empty());
    when(() => repository.mixChanges).thenAnswer((_) => const Stream.empty());
    when(() => repository.trackPans).thenReturn(const {});
    when(() => repository.inputSetup).thenReturn(const InputSetup.empty());
    when(() => repository.monitorChanges)
        .thenAnswer((_) => const Stream<int>.empty());
    when(() => repository.monitorParamChanges)
        .thenAnswer((_) => const Stream<int>.empty());
    when(() => repository.inputChainRests(any())).thenReturn(false);
    when(() => repository.allMonitors()).thenReturn(const {});
    when(() => repository.monitorEffects(any())).thenReturn(const []);
    final pedal = PedalRepository(NoopPedalLink());
    addTearDown(pedal.dispose);
    final fade = FadeSettings(
      log: silentLog,
      repository: repository,
      settings: settings,
      blocked: () => false,
      sessionBlocked: () => false,
    );
    mixSettings = testMixSettings(repository, settings: settings);
    addTearDown(() => unawaited(mixSettings.close()));
    control = ControlCubit(
      sessions: SessionControls(),
      log: silentLog,
      fxPersistence: FxChainPersistence(looper: repository),
      looper: repository,
      mixSettings: mixSettings,
      pedal: pedal,
      settings: settings,
      performance: PerformanceRepository(
        bootId: () => '',
        storageIo: NativeStorageIo.new,
        guards: GuardRegistry(),
        engine: FakeAudioEngine(),
        exportsRoot: () async => '.',
      ),
      fadeSettings: fade,
      ownedValues: OwnedValuePort(
        looper: repository,
        clickVolume: FakeClickVolumeControl(),
        clickMode: FakeClickModeControl(),
        recordStart: FakeRecordStartControl(),
        decay: FakeDecayControl(),
        oneShot: FakeOneShotControl(),
        recordLength: FakeRecordLengthControl(),
        recordTiming: FakeRecordTimingControl(),
        fade: fade,
      ),
      tunerSettings: TunerSettings(settings: settings),
    );
    addTearDown(control.close);
  });

  /// Four tracks with the longest texts the stage prints: one recording,
  /// so its count is the empty `—`; two 128-bar loops with twelve layers,
  /// one reversed and panned hard left, one muted and panned hard right; and
  /// a loop of seven beats (1.75 bars), which counts in beats.
  void seedLongCounts() {
    Track track(int channel) => Track(
      channel: channel,
      state: channel == 0 ? TrackState.recording : TrackState.playing,
      lengthFrames: channel == 3 ? 1750 : 128000,
      peelDepth: 11,
      reversed: channel == 1,
      muted: channel == 2,
      pan: switch (channel) {
        1 => -1,
        2 => 1,
        _ => 0,
      },
    );
    final state = LooperState(
      status: const EngineStatus(
        isConnected: true,
        devicePresent: true,
        sampleRate: 48000,
        inputChannels: 2,
        outputChannels: 2,
      ),
      transport: const TransportState(masterLengthFrames: 1000, loopBars: 1),
      tracks: [for (var channel = 0; channel < 4; channel++) track(channel)],
    );
    when(() => bloc.state).thenReturn(state);
    when(() => repository.state).thenReturn(state);
    whenListen(bloc, const Stream<LooperState>.empty(), initialState: state);
  }

  /// Pumps the stage with a four-bar count-in, the longest the footer
  /// names, and [click] as the click. [large] turns on Setup › Appearance ›
  /// Text size › Large.
  Future<void> pump(
    WidgetTester tester,
    Locale locale, {
    ClickMode click = ClickMode.recFirst,
    bool large = false,
    RecordTiming timing = RecordTiming.loopStart,
    BackingCubitState backingState = const BackingCubitState(
      backing: BackingState(),
    ),
    NoticesCubit? notices,
  }) async {
    // The console's main screen: 1920 x 1080 at a device pixel ratio of 1.
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final session = _MockSessionCubit();
    when(() => session.state).thenReturn(const SessionState());
    final recorder = _MockPerformanceRecorderCubit();
    final backing = stageBacking(backingState);
    final backingMix = stageBackingMix();
    when(() => recorder.state).thenReturn(const PerformanceRecorderIdle());
    final audioSetup = _MockAudioSetupCubit();
    whenListen(
      audioSetup,
      const Stream<AudioSetupState>.empty(),
      initialState: const AudioSetupState(),
    );
    final tuner = _MockTunerCubit();
    whenListen(
      tuner,
      const Stream<TunerState>.empty(),
      initialState: const TunerState(),
    );
    final tempo = _MockTempoCubit();
    whenListen(
      tempo,
      const Stream<TempoState>.empty(),
      initialState: TempoState(
        countInBars: 4,
        recordStartReady: true,
        clickMode: click,
        clickModeReady: true,
      ),
    );
    await tester.pumpWidget(
      textSized(
        large: large,
        MaterialApp(
          locale: locale,
          theme: AppTheme.neon,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: MultiRepositoryProvider(
            providers: [
              RepositoryProvider<InstrumentRepository>.value(
                value: stageMenuInstruments(),
              ),
              RepositoryProvider<MidiDeviceRepository>.value(
                value: stageMenuMidi(),
              ),

              RepositoryProvider<LooperRepository>.value(value: repository),
              RepositoryProvider(create: (_) => SavedNoticeHold()),
              RepositoryProvider<SettingsRepository>.value(value: settings),
            ],
            child: MultiBlocProvider(
              providers: [
                if (notices != null) BlocProvider.value(value: notices),
                BlocProvider<LooperBloc>.value(value: bloc),
                BlocProvider(create: (_) => StageEditCubit()),
                BlocProvider<TracksCubit>.value(value: tracks),
                BlocProvider<AppearanceCubit>.value(value: appearance),
                BlocProvider<ControlCubit>.value(value: control),
                BlocProvider<SessionCubit>.value(value: session),
                BlocProvider<BackingCubit>.value(value: backing),
                BlocProvider<BackingMixCubit>.value(value: backingMix),
                BlocProvider<PerformanceRecorderCubit>.value(value: recorder),
                BlocProvider<InputsCubit>(
                  create: (_) =>
                      InputsCubit(settings: settings, repository: repository),
                ),
                BlocProvider<TunerCubit>.value(value: tuner),
                BlocProvider<TempoCubit>.value(value: tempo),
                BlocProvider<RecordTimingCubit>.value(
                  value: _recordTiming(timing),
                ),
                BlocProvider<MonitorCubit>(
                  create: (_) => MonitorCubit(
                    fxPersistence: FxChainPersistence(looper: repository),
                    mixSettings: mixSettings,
                    repository: repository,
                    settings: settings,
                  ),
                ),
                BlocProvider<AudioSetupCubit>.value(value: audioSetup),
              ],
              child: const TracksView(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  for (final locale in AppLocalizations.supportedLocales) {
    final language = locale.languageCode;
    for (final view in TrackView.values) {
      for (final size in StageTextSize.values) {
        testWidgets(
          'the ${view.name} view shows every text in full ($language, '
          '${size.name} text)',
          (tester) async {
            seedLongCounts();
            await appearance.choose(appearance.state.copyWith(trackView: view));
            await pump(tester, locale, large: size == StageTextSize.large);
            // The seed's longest texts are on screen to be measured: the
            // Meters count row and the Rings centre carry the counts; Waves
            // draws none.
            final l10n = lookupAppLocalizations(locale);
            switch (view) {
              case TrackView.meters:
                expect(find.text(' ${l10n.stageBeatsUnit(7)}'), findsOneWidget);
                expect(find.text(' ${l10n.stageBarsUnit(128)}'), findsWidgets);
              case TrackView.rings:
                expect(
                  find.textContaining(l10n.stageBarsUnit(128)),
                  findsWidgets,
                );
              case TrackView.waves:
                break;
            }
            expect(tester.takeException(), isNull);
            expect(clippedTexts(tester), isEmpty);
            expect(await unbundledTexts(tester), isEmpty);
          },
        );
      }
    }

    // SEG-228: the band's tempo and loop mode show in full, the mode with
    // its longest start rule.
    for (final size in StageTextSize.values) {
      testWidgets("the band's tempo and loop mode show in full ($language, "
          '${size.name} text)', (tester) async {
        seedLongCounts();
        await pump(tester, locale, large: size == StageTextSize.large);
        for (final key in const ['stage_band_tempo', 'stage_band_mode']) {
          final within = find.byKey(Key(key));
          expect(within, findsOneWidget);
          expect(clippedTexts(tester, within: within), isEmpty);
          expect(await unbundledTexts(tester, within: within), isEmpty);
        }
      });
    }

    // The backing pill's name and time show in full while no message does.
    // Beside one its name is cut short, never its time (SEG-242).
    for (final size in StageTextSize.values) {
      testWidgets('the backing pill makes way for a message and takes its '
          'width back ($language, ${size.name} text)', (tester) async {
        final notices = NoticesCubit();
        addTearDown(notices.close);
        seedLongCounts();
        await pump(
          tester,
          locale,
          large: size == StageTextSize.large,
          notices: notices,
          backingState: const BackingCubitState(
            backing: BackingState(
              loaded: BackingItem(digest: 'a', name: 'Groove in A, slow'),
              player: BackingPlayerState(
                transport: BackingTransport.playing,
                position: 72 * 48000,
                frames: 220 * 48000,
                sampleRate: 48000,
              ),
            ),
          ),
        );
        final pill = find.byKey(const Key('stage_backing_pill'));
        final time = find.text('1:12 / 3:40');
        final message = find.byKey(const Key('notice_bar_lost'));
        double width() => tester.getSize(pill).width;
        List<Rect> fixed() => [
          for (final key in const [
            'stage_session_name',
            'stage_band_tempo',
            'stage_band_mode',
            'stage_menu_button',
            'stage_lock',
          ])
            tester.getRect(find.byKey(Key(key))),
        ];
        final before = fixed();
        final timeWidth = tester.getSize(time).width;
        final full = width();
        expect(clippedTexts(tester, within: pill), isEmpty);
        expect(await unbundledTexts(tester, within: pill), isEmpty);

        /// The width of the pill at each frame of a change.
        Future<List<double>> frames(int count) async {
          final widths = [width()];
          for (var frame = 0; frame < count; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
            widths.add(width());
            expect(fixed(), before);
            // The time is whole or not there, never cut.
            if (time.evaluate().isNotEmpty) {
              expect(tester.getSize(time).width, timeWidth);
            }
            // Never one over the other.
            if (message.evaluate().isEmpty) continue;
            final opacity = tester
                .widgetList<FadeTransition>(
                  find.ancestor(
                    of: message,
                    matching: find.byType(FadeTransition),
                  ),
                )
                .fold<double>(1, (value, fade) => value * fade.opacity.value);
            if (opacity == 0) continue;
            expect(
              tester.getRect(message).right,
              lessThanOrEqualTo(tester.getRect(pill).left),
            );
          }
          return widths;
        }

        notices.raise(
          Notice(
            id: 'lost',
            tone: NoticeTone.critical,
            title: (_) => 'Audio device lost, check its cable',
          ),
        );
        await tester.pump();
        final shorter = await frames(20);
        expect(shorter.reversed, orderedEquals([...shorter]..sort()));
        expect(width(), lessThan(full));
        expect(message, findsOneWidget);
        // Spanish in Large has no room for the time beside a message that can
        // be read: the pill is its play mark there.
        expect(
          time,
          locale.languageCode == 'es' && size == StageTextSize.large
              ? findsNothing
              : findsOneWidget,
        );

        notices.clear('lost');
        await tester.pump();
        final wider = await frames(30);
        expect(wider, orderedEquals([...wider]..sort()));
        expect(width(), full);
        expect(tester.takeException(), isNull);
      });
    }

    // `Top band: icon Lock`: the held pill's words fit its 300 inside the
    // board's 20 of padding on each side.
    testWidgets('the held lock button shows its words in full ($language)', (
      tester,
    ) async {
      seedLongCounts();
      await pump(tester, locale);
      await tester.tap(find.byKey(const Key('stage_lock')));
      await tester.pumpAndSettle();
      final button = find.byKey(const Key('stage_unlock'));
      final hold = await tester.startGesture(tester.getCenter(button));
      await tester.pump();
      await tester.pump(StageLockButton.morph);
      final label = find.byKey(const Key('stage_unlock_label'));
      expect(label, findsOneWidget);
      // The pill fits its words: the same 20 of padding each side.
      final pill = tester.getRect(button);
      final words = tester.getRect(label);
      expect(
        pill.right - words.right,
        moreOrLessEquals(StageLockButton.heldPadding, epsilon: 1),
      );
      expect(clippedTexts(tester, within: button), isEmpty);
      expect(await unbundledTexts(tester, within: button), isEmpty);
      await hold.up();
      await tester.pumpAndSettle();
    });

    // The held pill grows over Menu's place and the loop mode, which fades
    // under it; it never reaches the tempo, whatever the start rule.
    for (final (timing, size) in [
      for (final timing in RecordTiming.values)
        for (final size in StageTextSize.values) (timing, size),
    ]) {
      testWidgets('the held pill stays clear of the tempo '
          '(${timing.name}, $language, ${size.name} text)', (tester) async {
        seedLongCounts();
        await pump(
          tester,
          locale,
          timing: timing,
          large: size == StageTextSize.large,
        );
        await tester.tap(find.byKey(const Key('stage_lock')));
        await tester.pumpAndSettle();
        final button = find.byKey(const Key('stage_unlock'));
        final hold = await tester.startGesture(tester.getCenter(button));
        await tester.pump();
        await tester.pump(StageLockButton.morph);
        expect(
          tester.getRect(button).left,
          greaterThanOrEqualTo(
            tester.getRect(find.byKey(const Key('stage_band_tempo'))).right,
          ),
        );
        await hold.up();
        await tester.pumpAndSettle();
      });
    }

    for (final size in StageTextSize.values) {
      testWidgets('the tempo panel shows every text in full ($language, '
          '${size.name} text)', (tester) async {
        seedLongCounts();
        await pump(tester, locale, large: size == StageTextSize.large);
        await tester.tap(find.byKey(const Key('stage_band_bpm')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        final panel = find.byKey(const Key('stage_tempo_panel'));
        expect(panel, findsOneWidget);
        expect(tester.takeException(), isNull);
        expect(clippedTexts(tester, within: panel), isEmpty);
        expect(await unbundledTexts(tester, within: panel), isEmpty);
      });
    }
  }
}
