@Tags(['screenshots'])
library;

import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/model/audio_tempo.dart';
import 'package:segno/looper/model/one_shot.dart';
import 'package:segno/looper/model/overdub_decay.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_page.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/mock_decay_playback_settings.dart';
import '../helpers/test_log.dart';

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockLooperRepository extends Mock implements LooperRepository;

/// Three takes in Song mode at 120 BPM, track 1 with its own timing and
/// decay, as the pen's per-track examples draw.
const _rig = LooperState(
  tracks: [
    Track(state: TrackState.playing, lengthFrames: 96000),
    Track(
      channel: 1,
      state: TrackState.playing,
      lengthFrames: 96000,
      lengthPresetOverride: 8,
      recordTimingOverride: RecordTiming.quarter,
      overdubDecayOverride: 25,
      oneShotOverride: true,
    ),
    Track(channel: 2),
    Track(channel: 3),
  ],
  transport: TransportState(
    deviceRunning: true,
    tempoBpm: 84,
    tempoSource: TempoSource.manual,
    masterLengthFrames: 96000,
    looperMode: LooperMode.song,
    currentBeat: 1,
  ),
);

void main() {
  late TempoSettings tempoOwner;

  setUpAll(() async {
    registerFallbackValue(const LooperRecordPressed(0));
    registerFallbackValue(LooperMode.multi);
    registerFallbackValue(RecordTiming.immediately);
    registerFallbackValue(GridDivision.bar);
    registerFallbackValue(ClickMode.off);
    registerFallbackValue(RecordStartEditKind.restore);
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  late _MockLooperBloc bloc;
  late _MockLooperRepository repository;
  late SettingsRepository settings;
  late int confirmedLength;
  late Map<int, int> confirmedTrackLengths;
  late LooperMode confirmedMode;
  late RecordTiming confirmedTiming;
  late GridDivision confirmedDivision;
  late Map<int, RecordTiming> confirmedTrackTiming;
  late ClickMode confirmedClickMode;
  late int confirmedCountIn;
  late bool confirmedSoundStart;
  late bool recordStartCaptureLocked;
  late bool recordStartRecoveryRequired;

  setUp(() {
    bloc = _MockLooperBloc();
    repository = _MockLooperRepository();
    when(() => repository.lengthSettingsFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    confirmedLength = 0;
    confirmedTrackLengths = {1: 8};
    confirmedMode = LooperMode.song;
    confirmedTiming = RecordTiming.immediately;
    confirmedDivision = GridDivision.bar;
    confirmedTrackTiming = {1: RecordTiming.quarter};
    confirmedClickMode = ClickMode.off;
    confirmedCountIn = 1;
    confirmedSoundStart = false;
    recordStartCaptureLocked = false;
    recordStartRecoveryRequired = false;
    when(() => repository.sessionRevision).thenReturn(0);
    when(() => repository.inputSetup).thenReturn(const InputSetup.empty());
    when(() => repository.laneCount(any())).thenAnswer((call) {
      final channel = call.positionalArguments.first as int;
      return repository.state.tracks
              .where((track) => track.channel == channel)
              .firstOrNull
              ?.lanes
              .length ??
          0;
    });
    when(() => repository.mixGeneration).thenReturn(0);
    when(() => repository.lengthRecoveryRequired).thenReturn(false);
    when(() => repository.lengthSettingsSettled).thenReturn(true);
    when(() => repository.recordLengthCaptureLocked).thenReturn(false);
    when(() => repository.trackLengthPresetOverrides)
        .thenAnswer((_) => Map.unmodifiable(confirmedTrackLengths));
    when(() => repository.lengthRestartIntent).thenAnswer(
      (_) => (
        defaultBars: confirmedLength,
        trackOverrides: Map<int, int>.unmodifiable(confirmedTrackLengths),
        mode: confirmedMode,
      ),
    );
    when(
      () => repository.setLengthSettings(
        defaultBars: any(named: 'defaultBars'),
        overrides: any(named: 'overrides'),
        released: any(named: 'released'),
        mode: any(named: 'mode'),
      ),
    ).thenAnswer((call) {
      confirmedLength = call.namedArguments[#defaultBars] as int;
      confirmedTrackLengths = Map.of(
        call.namedArguments[#overrides] as Map<int, int>,
      );
      confirmedMode =
          call.namedArguments[#mode] as LooperMode? ?? confirmedMode;
      return EngineResult.ok;
    });
    when(() => repository.recordTimingSettingsSettled).thenReturn(true);
    when(() => repository.recordTimingRecoveryRequired).thenReturn(false);
    when(() => repository.recordTimingCaptureLocked).thenReturn(false);
    when(() => repository.defaultRecordTiming)
        .thenAnswer((_) => confirmedTiming);
    when(() => repository.trackRecordTimingOverrides)
        .thenAnswer((_) => Map.unmodifiable(confirmedTrackTiming));
    when(() => repository.settleRecordTimingSettings())
        .thenAnswer((_) async => EngineResult.ok);
    when(
      () => repository.setRecordTimingSettings(
        defaultTiming: any(named: 'defaultTiming'),
        rememberedDivision: any(named: 'rememberedDivision'),
        trackOverrides: any(named: 'trackOverrides'),
        released: any(named: 'released'),
        editMask: any(named: 'editMask'),
      ),
    ).thenAnswer((call) {
      confirmedTiming = call.namedArguments[#defaultTiming] as RecordTiming;
      confirmedDivision =
          call.namedArguments[#rememberedDivision] as GridDivision;
      confirmedTrackTiming = Map.of(
        call.namedArguments[#trackOverrides] as Map<int, RecordTiming>,
      );
      return EngineResult.ok;
    });
    when(() => repository.sessionTransport).thenAnswer(
      (_) => TransportState(
        defaultLengthPresetBars: confirmedLength,
        looperMode: confirmedMode,
        recordTiming: confirmedTiming,
        quantizeDiv: confirmedDivision,
        clickMode: confirmedClickMode,
        countInBars: confirmedCountIn,
        autoRecord: confirmedSoundStart,
      ),
    );
    when(() => repository.clickModeFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.clickVolumeFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.recordTimingFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.clickModeSettled).thenReturn(true);
    when(() => repository.recordStartSettingsFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.recordStartSettingsSettled).thenReturn(true);
    when(() => repository.recordStartRecoveryRequired)
        .thenAnswer((_) => recordStartRecoveryRequired);
    when(() => repository.recordStartCaptureLocked)
        .thenAnswer((_) => recordStartCaptureLocked);
    when(() => repository.recordStartSettings).thenAnswer(
      (_) => (countInBars: confirmedCountIn, soundStart: confirmedSoundStart),
    );
    when(() => repository.recordStartRestartIntent).thenAnswer(
      (_) => (countInBars: confirmedCountIn, soundStart: confirmedSoundStart),
    );
    when(() => repository.settleRecordStartSettings())
        .thenAnswer((_) async => EngineResult.ok);
    when(
      () => repository.setRecordStartSettings(
        countInBars: any(named: 'countInBars'),
        soundStart: any(named: 'soundStart'),
        editKind: any(named: 'editKind'),
        releasedSettings: any(named: 'releasedSettings'),
      ),
    ).thenAnswer((call) {
      confirmedCountIn = call.namedArguments[#countInBars] as int;
      confirmedSoundStart = call.namedArguments[#soundStart] as bool;
      return EngineResult.ok;
    });
    when(() => repository.clickModeRecoveryRequired).thenReturn(false);
    when(() => repository.clickModeCaptureLocked).thenReturn(false);
    when(() => repository.clickModeRestartIntent)
        .thenAnswer((_) => confirmedClickMode);
    when(() => repository.clickVolumeSettled).thenReturn(true);
    when(() => repository.clickVolumeRecoveryRequired).thenReturn(false);
    when(() => repository.settleClickMode())
        .thenAnswer((_) async => EngineResult.ok);
    when(() => repository.setClickMode(any())).thenAnswer((call) {
      confirmedClickMode = call.positionalArguments.single as ClickMode;
      return EngineResult.ok;
    });
    when(() => repository.settleLengthSettings())
        .thenAnswer((_) async => EngineResult.ok);
    when(() => repository.looperModeBlock(any()))
        .thenReturn(const LooperModeBlock(LooperModeGate.open));
    when(() => repository.looperState)
        .thenAnswer((_) => const Stream<LooperState>.empty());
    when(() => repository.rigReplaced)
        .thenAnswer((_) => const Stream<void>.empty());
    when(() => repository.state).thenReturn(_rig);
    for (final stub in <void Function()>[
      () => when(() => repository.setTempo(any())).thenReturn(EngineResult.ok),
      () => when(repository.tapTempo).thenReturn(EngineResult.ok),
      () =>
          when(() => repository.setTimeSignature(any(), any()))
              .thenReturn(EngineResult.ok),
      () =>
          when(() => repository.setSyncTempo(on: any(named: 'on')))
              .thenReturn(EngineResult.ok),
      () =>
          when(() => repository.setClickOutput(any()))
              .thenReturn(EngineResult.ok),
      () =>
          when(() => repository.setClickVolume(any()))
              .thenReturn(EngineResult.ok),
      () =>
          when(() => repository.setRecDub(enabled: any(named: 'enabled')))
              .thenReturn(EngineResult.ok),
      () => when(
        () => repository.setDefaultMultiple(multiple: any(named: 'multiple')),
      ).thenReturn(EngineResult.ok),
      () =>
          when(() => repository.setDefaultLengthPreset(any()))
              .thenAnswer((call) {
                confirmedLength = call.positionalArguments.single as int;
                return EngineResult.ok;
              }),
      () =>
          when(() => repository.setRecordTiming(any()))
              .thenReturn(EngineResult.ok),
      () =>
          when(() => repository.setOverdubDecay(any()))
              .thenReturn(EngineResult.ok),
      () => when(
        () => repository.setOneShotSnapshot(
          defaultOneShot: any(named: 'defaultOneShot'),
          trackOverrides: any(named: 'trackOverrides'),
          released: any(named: 'released'),
        ),
      ).thenReturn(EngineResult.ok),
    ]) {
      stub();
    }
  });

  Future<void> pump(
    WidgetTester tester, {
    required LoopSettingsTab page,
    LooperState state = _rig,
    Stream<LooperState> states = const Stream<LooperState>.empty(),
    Future<void> Function(TempoSettings tempo, RecordSettings options)? prepare,
    InheritSnapshot<bool>? followTempo,
    InheritSnapshot<PitchMode>? pitchMode,
    Locale? locale,
  }) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    recordStartCaptureLocked = state.tracks.any((track) => track.isCapturing);
    when(() => bloc.state).thenReturn(state);
    whenListen(bloc, states, initialState: state);
    // The Click checkpoint and its initial writer must share testWidgets' zone.
    final store = FakeKeyValueStore()
      ..values['looper.mode'] = LooperMode.song.code
      ..values['tempo.length_preset.1'] = 8
      ..values['track_record_timing.1'] = RecordTiming.quarter.index;
    settings = SettingsRepository(store: store);
    tempoOwner = TempoSettings(
      log: silentLog,
      repository: repository,
      settings: settings,
    );
    final closeTempoOwner = tempoOwner.close;
    addTearDown(() => unawaited(closeTempoOwner()));
    final tempo = TempoCubit(settings: tempoOwner);
    final options = RecordSettings(
      log: silentLog,
      repository: repository,
      settings: settings,
    );
    final playback = MockDecayPlaybackSettings(
      snapshot: DecaySnapshot(defaultPercent: 0, trackOverrides: const {1: 25}),
      oneShot: OneShotSnapshot(
        defaultOneShot: false,
        trackOverrides: const {1: true},
      ),
      followTempo:
          followTempo ??
          InheritSnapshot(defaultValue: true, trackOverrides: const {}),
      pitchMode:
          pitchMode ??
          InheritSnapshot(
            defaultValue: PitchMode.unchanged,
            trackOverrides: const {},
          ),
    );
    addTearDown(playback.close);
    final timingOwner = RecordTimingSettings(
      log: silentLog,
      repository: repository,
      settings: settings,
    );
    addTearDown(() => unawaited(timingOwner.close()));
    final timing = RecordTimingCubit(settings: timingOwner);
    final tracks = TracksCubit(settings: settings);
    final closeRecordOwner = options.close;
    addTearDown(() => unawaited(closeRecordOwner()));
    for (final cubit in <BlocBase<Object?>>[tempo, timing, tracks]) {
      addTearDown(() => unawaited(cubit.close()));
    }
    await tempo.setTempo(84);
    await tempoOwner.recordStartOwner.load();
    await tempoOwner.clickModeOwner.load();
    expect(tempo.state.clickModeSnapshot?.mode, ClickMode.recFirst);
    await options.load();
    await timingOwner.load();
    expect(options.state.recordLengthReady, isTrue);
    expect(timing.state.recordTimingReady, isTrue);
    await prepare?.call(tempoOwner, options);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: locale,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(
          fontFamily: SurfaceTheme.displayFont,
          extensions: [
            SurfaceTheme.dark,
            SpacingTheme.standard,
            NoticeTheme.standard,
            // The tempo keypad's Cancel is a console tap target.
            routingGraphThemeFromSurface(SurfaceTheme.dark),
          ],
        ),
        home: RepositoryProvider<LooperRepository>.value(
          value: repository,
          child: MultiBlocProvider(
            providers: [
              BlocProvider<LooperBloc>.value(value: bloc),
              BlocProvider.value(value: tempo),
              BlocProvider(
                create: (_) => RecordOptionsCubit(settings: options),
              ),
              BlocProvider<PlaybackOptionsCubit>(
                create: (_) => PlaybackOptionsCubit(settings: playback),
              ),
              BlocProvider.value(value: timing),
              BlocProvider.value(value: tracks),
            ],
            child: LoopSettingsPage(initial: page),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  // Loop mode (SEG-195, SEG-158): a refused card drawn as refused, the panel
  // under the cards for each cause, and the line after a switch.
  group('Loop mode', () {
    // Tracks 1 and 2 hold four bars and track 3 three, at 120 BPM.
    LooperState takes({
      Track third = const Track(
        channel: 2,
        state: TrackState.playing,
        lengthFrames: 288000,
      ),
      LooperMode mode = LooperMode.song,
    }) => LooperState(
      tracks: [
        const Track(state: TrackState.playing, lengthFrames: 384000),
        const Track(
          channel: 1,
          state: TrackState.playing,
          lengthFrames: 384000,
        ),
        third,
        const Track(channel: 3),
      ],
      transport: TransportState(
        deviceRunning: true,
        tempoBpm: 120,
        tempoSource: TempoSource.manual,
        looperMode: mode,
      ),
      status: const EngineStatus(sampleRate: 48000),
    );

    void blocked(LooperMode mode, LooperModeBlock block) {
      when(() => repository.looperModeBlock(mode)).thenReturn(block);
      when(() => repository.clearLooperModeBlock(mode)).thenAnswer((_) {
        when(() => repository.looperModeBlock(mode))
            .thenReturn(const LooperModeBlock(LooperModeGate.open));
        return block;
      });
    }

    for (final locale in const [Locale('en'), Locale('es')]) {
      final suffix = locale.languageCode == 'en' ? '' : '_es';
      testWidgets('refused cards, and lengths that do not fit $locale', (
        tester,
      ) async {
        blocked(
          LooperMode.multi,
          const LooperModeBlock(LooperModeGate.spans, channels: [2]),
        );
        blocked(
          LooperMode.sync,
          const LooperModeBlock(LooperModeGate.spans, channels: [2]),
        );
        final states = StreamController<LooperState>.broadcast();
        addTearDown(states.close);
        await pump(
          tester,
          page: LoopSettingsTab.mode,
          state: takes(),
          states: states.stream,
          locale: locale,
        );
        await expectLater(
          find.byType(LoopSettingsPage),
          matchesGoldenFile('goldens/loop_settings_mode$suffix.png'),
        );
        await tester.tap(find.byKey(const Key('loop_mode_multi')));
        await tester.pumpAndSettle();
        await expectLater(
          find.byType(LoopSettingsPage),
          matchesGoldenFile('goldens/loop_settings_mode_lengths$suffix.png'),
        );
        await tester.tap(find.byKey(const Key('loop_mode_panel_fix')));
        await tester.pumpAndSettle();
        states.add(
          takes(third: const Track(channel: 2), mode: LooperMode.multi),
        );
        await tester.pumpAndSettle();
        await expectLater(
          find.byType(LoopSettingsPage),
          matchesGoldenFile('goldens/loop_settings_mode_switched$suffix.png'),
        );
      }, skip: !rendersScreenshots);

      testWidgets('a take in progress, and the switch waiting for it '
          '$locale', (tester) async {
        const take = LooperModeBlock(LooperModeGate.capturing, channels: [2]);
        when(() => repository.looperModeBlock(any())).thenReturn(take);
        when(() => repository.clearLooperModeBlock(any())).thenReturn(take);
        await pump(
          tester,
          page: LoopSettingsTab.mode,
          state: takes(
            third: const Track(channel: 2, state: TrackState.recording),
          ),
          locale: locale,
        );
        await tester.tap(find.byKey(const Key('loop_mode_band')));
        await tester.pumpAndSettle();
        await expectLater(
          find.byType(LoopSettingsPage),
          matchesGoldenFile('goldens/loop_settings_mode_take$suffix.png'),
        );
        await tester.tap(find.byKey(const Key('loop_mode_panel_fix')));
        await tester.pumpAndSettle();
        await expectLater(
          find.byType(LoopSettingsPage),
          matchesGoldenFile(
            'goldens/loop_settings_mode_take_finishing$suffix.png',
          ),
        );
      }, skip: !rendersScreenshots);

      testWidgets('a queued action $locale', (tester) async {
        when(() => repository.looperModeBlock(any())).thenReturn(
          const LooperModeBlock(LooperModeGate.queued, channels: [2]),
        );
        await pump(
          tester,
          page: LoopSettingsTab.mode,
          state: takes(
            third: const Track(
              channel: 2,
              pending: true,
              pendingTrigger: ArmTrigger.grid,
            ),
          ),
          locale: locale,
        );
        await tester.tap(find.byKey(const Key('loop_mode_free')));
        await tester.pumpAndSettle();
        await expectLater(
          find.byType(LoopSettingsPage),
          matchesGoldenFile('goldens/loop_settings_mode_queued$suffix.png'),
        );
      }, skip: !rendersScreenshots);

      testWidgets('playing loops ask in the panel $locale', (tester) async {
        when(() => repository.looperModeBlock(any()))
            .thenReturn(const LooperModeBlock(LooperModeGate.playing));
        await pump(tester, page: LoopSettingsTab.mode, locale: locale);
        await tester.tap(find.byKey(const Key('loop_mode_free')));
        await tester.pumpAndSettle();
        await expectLater(
          find.byType(LoopSettingsPage),
          matchesGoldenFile('goldens/loop_settings_mode_stop$suffix.png'),
        );
      }, skip: !rendersScreenshots);
    }

    testWidgets('eight tracks, four of them to clear', (tester) async {
      when(() => repository.looperModeBlock(LooperMode.multi)).thenReturn(
        const LooperModeBlock(LooperModeGate.spans, channels: [1, 3, 5, 7]),
      );
      await pump(
        tester,
        page: LoopSettingsTab.mode,
        state: LooperState(
          tracks: [
            for (var channel = 0; channel < 8; channel++)
              Track(
                channel: channel,
                state: TrackState.stopped,
                lengthFrames: channel.isEven ? 384000 : 288000,
              ),
          ],
          transport: const TransportState(
            deviceRunning: true,
            tempoBpm: 120,
            tempoSource: TempoSource.manual,
            looperMode: LooperMode.free,
          ),
          status: const EngineStatus(sampleRate: 48000),
        ),
      );
      await tester.tap(find.byKey(const Key('loop_mode_multi')));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(LoopSettingsPage),
        matchesGoldenFile('goldens/loop_settings_mode_lengths_eight.png'),
      );
    }, skip: !rendersScreenshots);
  });

  // The merged Recording tab (#1659), in English and Spanish: Defaults with a
  // fixed length, then locked while a take records.
  for (final locale in const [Locale('en'), Locale('es')]) {
    final suffix = locale.languageCode == 'en' ? '' : '_es';
    testWidgets('Recording defaults $locale', (tester) async {
      await pump(
        tester,
        page: LoopSettingsTab.recording,
        locale: locale,
        prepare: (_, options) => options.setDefaultLengthBars(4),
      );
      await expectLater(
        find.byType(LoopSettingsPage),
        matchesGoldenFile('goldens/loop_settings_recording$suffix.png'),
      );
    }, skip: !rendersScreenshots);

    testWidgets('Recording locked $locale', (tester) async {
      await pump(
        tester,
        page: LoopSettingsTab.recording,
        locale: locale,
        state: const LooperState(
          tracks: [Track(state: TrackState.recording, lengthFrames: 10)],
          transport: TransportState(deviceRunning: true, tempoBpm: 84),
        ),
      );
      await expectLater(
        find.byType(LoopSettingsPage),
        matchesGoldenFile('goldens/loop_settings_recording_locked$suffix.png'),
      );
    }, skip: !rendersScreenshots);
  }

  testWidgets('Recording, a custom track, kept on Playback', (tester) async {
    await pump(tester, page: LoopSettingsTab.recording);
    await tester.tap(find.byKey(const Key('loop_scope_track_1')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(LoopSettingsPage),
      matchesGoldenFile('goldens/loop_settings_recording_custom.png'),
    );
    await tester.tap(find.byKey(const Key('loop_settings_tab_playback')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(LoopSettingsPage),
      matchesGoldenFile('goldens/loop_settings_playback_custom.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Author recording-start Sound and recovery captures', (
    tester,
  ) async {
    await pump(
      tester,
      page: LoopSettingsTab.recording,
      prepare: (tempo, _) async {
        expect(
          (await tempoOwner.recordStartControl.setCountInBars(0)).isOk,
          isTrue,
        );
      },
    );
    await expectLater(
      find.byType(LoopSettingsPage),
      matchesGoldenFile('goldens/recording_pedal_off.png'),
    );
    expect(
      (await tempoOwner.recordStartControl.setSoundStart(enabled: true)).isOk,
      isTrue,
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(LoopSettingsPage),
      matchesGoldenFile('goldens/recording_sound_on.png'),
    );
    recordStartRecoveryRequired = true;
    expect(
      (await tempoOwner.recordStartControl.setCountInBars(0)).isOk,
      isFalse,
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(LoopSettingsPage),
      matchesGoldenFile('goldens/recording_sound_recovery.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Tempo & click, and the time signature grid', (tester) async {
    await pump(tester, page: LoopSettingsTab.tempo);
    expect(find.byKey(const Key('loop_click_recFirst')), findsOneWidget);
    expect(confirmedClickMode, ClickMode.recFirst);
    await expectLater(
      find.byType(LoopSettingsPage),
      matchesGoldenFile('goldens/loop_settings_tempo.png'),
    );
    await tester.tap(find.byKey(const Key('loop_tempo_signature')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(LoopSettingsPage),
      matchesGoldenFile('goldens/loop_settings_signature.png'),
    );
  }, skip: !rendersScreenshots);

  // In Spanish: the signature heading over its button, both ending at the
  // content edge (#1672).
  testWidgets('Tempo & click in Spanish', (tester) async {
    await pump(tester, page: LoopSettingsTab.tempo, locale: const Locale('es'));
    await expectLater(
      find.byType(LoopSettingsPage),
      matchesGoldenFile('goldens/loop_settings_tempo_es.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Tempo keypad, and an entry out of range (#1653)', (
    tester,
  ) async {
    await pump(tester, page: LoopSettingsTab.tempo);
    await tester.tap(find.byKey(const Key('loop_tempo_entry')));
    await tester.pumpAndSettle();
    final sheet = find.byKey(const Key('tempo_entry_sheet'));
    Future<void> type(String keys) async {
      for (final key in keys.split('')) {
        await tester.tap(find.descendant(of: sheet, matching: find.text(key)));
        await tester.pump();
      }
    }

    await type('128.5');
    await expectLater(
      find.byType(Navigator),
      matchesGoldenFile('goldens/loop_settings_tempo_keypad.png'),
    );
    await tester.tap(
      find.descendant(
        of: sheet,
        matching: find.byIcon(Icons.backspace_outlined),
      ),
    );
    await tester.pump();
    await type('5');
    await tester.tap(find.descendant(of: sheet, matching: find.text('Set')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('tempo_entry_error')), findsNothing);
    await tester.tap(find.byKey(const Key('loop_tempo_entry')));
    await tester.pumpAndSettle();
    await type('350');
    await tester.tap(find.descendant(of: sheet, matching: find.text('Set')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(Navigator),
      matchesGoldenFile('goldens/loop_settings_tempo_keypad_range.png'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('Author Count-in Off and 2-bar captures', (tester) async {
    await pump(tester, page: LoopSettingsTab.tempo);
    expect(
      (await tempoOwner.recordStartControl.setCountInBars(0)).isOk,
      isTrue,
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(LoopSettingsPage),
      matchesGoldenFile('goldens/tempo_count_in_off.png'),
    );
    expect(
      (await tempoOwner.recordStartControl.setCountInBars(2)).isOk,
      isTrue,
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(LoopSettingsPage),
      matchesGoldenFile('goldens/tempo_count_in_2.png'),
    );
    expect(
      (await tempoOwner.recordStartControl.setSoundStart(enabled: true)).isOk,
      isTrue,
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(LoopSettingsPage),
      matchesGoldenFile('goldens/tempo_count_in_sound.png'),
    );
  }, skip: !rendersScreenshots);

  // The merged Playback tab (#1659) with the pen's 07/04 to 07/06 Follow
  // tempo and Pitch states, in English and Spanish.
  for (final locale in const [Locale('en'), Locale('es')]) {
    final suffix = locale.languageCode == 'en' ? '' : '_es';
    testWidgets('Playback defaults (07/04) $locale', (tester) async {
      await pump(tester, page: LoopSettingsTab.playback, locale: locale);
      await expectLater(
        find.byType(LoopSettingsPage),
        matchesGoldenFile('goldens/loop_settings_playback$suffix.png'),
      );
    }, skip: !rendersScreenshots);

    testWidgets('Playback, a track whose pitch follows speed (07/05) '
        '$locale', (tester) async {
      await pump(
        tester,
        page: LoopSettingsTab.playback,
        locale: locale,
        pitchMode: InheritSnapshot(
          defaultValue: PitchMode.unchanged,
          trackOverrides: const {1: PitchMode.followsSpeed},
        ),
      );
      await tester.tap(find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(LoopSettingsPage),
        matchesGoldenFile(
          'goldens/loop_settings_playback_pitch_follows$suffix.png',
        ),
      );
    }, skip: !rendersScreenshots);

    testWidgets('Playback, a track that keeps its recorded speed (07/06) '
        '$locale', (tester) async {
      await pump(
        tester,
        page: LoopSettingsTab.playback,
        locale: locale,
        followTempo: InheritSnapshot(
          defaultValue: true,
          trackOverrides: const {1: false},
        ),
      );
      await tester.tap(find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(LoopSettingsPage),
        matchesGoldenFile(
          'goldens/loop_settings_playback_recorded_speed$suffix.png',
        ),
      );
    }, skip: !rendersScreenshots);
  }
}
