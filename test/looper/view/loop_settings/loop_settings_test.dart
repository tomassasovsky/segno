import 'dart:async';
import 'dart:math' as math;

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/application/playback_settings.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_page.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../../helpers/double_tap.dart';
import '../../../helpers/helpers.dart';
import '../../../helpers/test_log.dart';

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockLooperRepository extends Mock implements LooperRepository;

/// Three playing takes at 120 BPM in Sync mode, Multi's shared length off.
const _rig = LooperState(
  tracks: [
    Track(state: TrackState.playing, lengthFrames: 96000),
    Track(channel: 1, state: TrackState.playing, lengthFrames: 96000),
    Track(channel: 2),
  ],
  transport: TransportState(
    deviceRunning: true,
    tempoBpm: 120,
    tempoSource: TempoSource.manual,
    masterLengthFrames: 96000,
    looperMode: LooperMode.song,
  ),
);

void main() {
  late NoticesCubit notices;
  late NoticeLog said;
  late TempoSettings tempoOwner;
  late _MockLooperBloc bloc;
  late _MockLooperRepository repository;
  late FakeKeyValueStore store;
  late SettingsRepository settings;
  late StreamController<LooperState> states;
  late StreamController<void> rigReplaced;
  late int confirmedLength;
  late LooperMode confirmedMode;
  late Map<int, int> confirmedTrackLengths;
  late LooperState currentRig;
  late int sessionRevision;
  late int confirmedDecay;
  late Map<int, int> confirmedTrackDecay;
  late bool confirmedOneShot;
  late Map<int, bool> confirmedTrackOneShot;
  late bool confirmedFollow;
  late Map<int, bool> confirmedTrackFollow;
  late PitchMode confirmedPitch;
  late Map<int, PitchMode> confirmedTrackPitch;
  late bool followRecovery;
  late int followRequests;
  late RecordTiming confirmedTiming;
  late GridDivision rememberedDivision;
  late Map<int, RecordTiming> confirmedTrackTiming;
  late ClickMode confirmedClickMode;
  late bool clickModeCaptureLocked;
  late int confirmedCountIn;
  late bool confirmedSoundStart;
  late bool recordStartRecovery;
  late bool recordStartSettled;

  setUpAll(() {
    registerFallbackValue(const LooperRecordPressed(0));
    registerFallbackValue(LooperMode.multi);
    registerFallbackValue(RecordTiming.immediately);
    registerFallbackValue(GridDivision.off);
    registerFallbackValue(<int, RecordTiming>{});
    registerFallbackValue(ClickMode.off);
    registerFallbackValue(RecordStartEditKind.restore);
    registerFallbackValue(PitchMode.unchanged);
    registerFallbackValue(<int, bool>{});
    registerFallbackValue(<int, PitchMode>{});
  });

  setUp(() {
    notices = NoticesCubit();
    said = NoticeLog(notices);
    addTearDown(() async {
      await said.close();
      await notices.close();
    });
    bloc = _MockLooperBloc();
    repository = _MockLooperRepository();
    when(() => repository.lengthSettingsFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    store = FakeKeyValueStore();
    settings = SettingsRepository(store: store);
    confirmedLength = 0;
    confirmedMode = LooperMode.song;
    confirmedTrackLengths = {};
    currentRig = _rig;
    sessionRevision = 0;
    confirmedDecay = 0;
    confirmedTrackDecay = {};
    confirmedOneShot = false;
    confirmedTrackOneShot = {};
    confirmedFollow = false;
    confirmedTrackFollow = {};
    confirmedPitch = PitchMode.unchanged;
    confirmedTrackPitch = {};
    followRecovery = false;
    followRequests = 0;
    confirmedTiming = RecordTiming.immediately;
    rememberedDivision = GridDivision.off;
    confirmedTrackTiming = {};
    confirmedClickMode = ClickMode.off;
    clickModeCaptureLocked = false;
    confirmedCountIn = 1;
    confirmedSoundStart = false;
    recordStartRecovery = false;
    recordStartSettled = true;
    when(() => repository.sessionRevision).thenAnswer((_) => sessionRevision);
    when(() => repository.mixGeneration).thenReturn(0);
    when(() => repository.defaultOverdubDecay)
        .thenAnswer((_) => confirmedDecay);
    when(() => repository.trackOverdubDecayOverrides)
        .thenAnswer((_) => Map.unmodifiable(confirmedTrackDecay));
    when(() => repository.decayRestartIntent).thenAnswer(
      (_) => (
        defaultPercent: confirmedDecay,
        trackOverrides: Map.unmodifiable(confirmedTrackDecay),
      ),
    );
    when(() => repository.defaultOneShot).thenAnswer((_) => confirmedOneShot);
    when(() => repository.trackOneShotOverrides)
        .thenAnswer((_) => Map.unmodifiable(confirmedTrackOneShot));
    when(() => repository.oneShotSettingsSettled).thenReturn(true);
    when(() => repository.oneShotRecoveryRequired).thenReturn(false);
    when(() => repository.oneShotFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.settleOneShot())
        .thenAnswer((_) async => EngineResult.ok);
    when(() => repository.oneShotRestartIntent).thenAnswer(
      (_) => (
        defaultOneShot: confirmedOneShot,
        trackOverrides: Map<int, bool>.unmodifiable(confirmedTrackOneShot),
      ),
    );
    when(
      () => repository.setOneShotSnapshot(
        defaultOneShot: any(named: 'defaultOneShot'),
        trackOverrides: any(named: 'trackOverrides'),
        released: any(named: 'released'),
      ),
    ).thenAnswer((call) {
      confirmedOneShot = call.namedArguments[#defaultOneShot] as bool;
      confirmedTrackOneShot = Map.of(
        call.namedArguments[#trackOverrides] as Map<int, bool>,
      );
      return EngineResult.ok;
    });

    // Audio & tempo (#1179): the repository's accepted vectors.
    when(() => repository.defaultFollowTempo)
        .thenAnswer((_) => confirmedFollow);
    when(() => repository.trackFollowTempoOverrides)
        .thenAnswer((_) => Map.unmodifiable(confirmedTrackFollow));
    when(() => repository.followTempoRecoveryRequired)
        .thenAnswer((_) => followRecovery);
    when(() => repository.followTempoFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.settleFollowTempo())
        .thenAnswer((_) async => EngineResult.ok);
    when(() => repository.followTempoRestartIntent).thenAnswer(
      (_) => (
        defaultFollow: confirmedFollow,
        trackOverrides: Map<int, bool>.unmodifiable(confirmedTrackFollow),
      ),
    );
    when(
      () => repository.setFollowTempoSettings(
        defaultFollow: any(named: 'defaultFollow'),
        trackOverrides: any(named: 'trackOverrides'),
      ),
    ).thenAnswer((call) {
      followRequests++;
      confirmedFollow = call.namedArguments[#defaultFollow] as bool;
      confirmedTrackFollow = Map.of(
        call.namedArguments[#trackOverrides] as Map<int, bool>,
      );
      return EngineResult.ok;
    });
    when(() => repository.defaultPitchMode).thenAnswer((_) => confirmedPitch);
    when(() => repository.trackPitchModeOverrides)
        .thenAnswer((_) => Map.unmodifiable(confirmedTrackPitch));
    when(() => repository.pitchModeRecoveryRequired).thenReturn(false);
    when(() => repository.pitchModeFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.settlePitchMode())
        .thenAnswer((_) async => EngineResult.ok);
    when(() => repository.pitchModeRestartIntent).thenAnswer(
      (_) => (
        defaultMode: confirmedPitch,
        trackOverrides: Map<int, PitchMode>.unmodifiable(confirmedTrackPitch),
      ),
    );
    when(
      () => repository.setPitchModeSettings(
        defaultMode: any(named: 'defaultMode'),
        trackOverrides: any(named: 'trackOverrides'),
      ),
    ).thenAnswer((call) {
      confirmedPitch = call.namedArguments[#defaultMode] as PitchMode;
      confirmedTrackPitch = Map.of(
        call.namedArguments[#trackOverrides] as Map<int, PitchMode>,
      );
      return EngineResult.ok;
    });

    when(
      () => repository.setDecayRestartIntent(
        defaultPercent: any(named: 'defaultPercent'),
        trackOverrides: any(named: 'trackOverrides'),
      ),
    ).thenAnswer((_) {});
    when(
      () => repository.setTrackOverdubDecay(
        channel: any(named: 'channel'),
        percent: any(named: 'percent'),
      ),
    ).thenAnswer((call) {
      final channel = call.namedArguments[#channel] as int;
      final percent = call.namedArguments[#percent] as int?;
      if (percent == null) {
        confirmedTrackDecay.remove(channel);
      } else {
        confirmedTrackDecay[channel] = percent;
      }
      return EngineResult.ok;
    });
    when(() => repository.clickVolumeSettled).thenReturn(true);
    when(() => repository.clickVolumeRecoveryRequired).thenReturn(false);
    when(() => repository.clickModeFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.clickVolumeFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.clickModeSettled).thenReturn(true);
    when(() => repository.clickModeRecoveryRequired).thenReturn(false);
    when(() => repository.clickModeCaptureLocked)
        .thenAnswer((_) => clickModeCaptureLocked);
    when(() => repository.clickModeRestartIntent)
        .thenAnswer((_) => confirmedClickMode);
    when(() => repository.settleClickMode())
        .thenAnswer((_) async => EngineResult.ok);
    when(() => repository.setClickMode(any())).thenAnswer((call) {
      confirmedClickMode = call.positionalArguments.single as ClickMode;
      return EngineResult.ok;
    });
    when(
      () => repository.setClickMode(
        any(),
        releasedMode: any(named: 'releasedMode'),
      ),
    ).thenAnswer((call) {
      confirmedClickMode = call.positionalArguments.single as ClickMode;
      return EngineResult.ok;
    });
    when(() => repository.recordStartSettingsFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.recordStartSettingsSettled)
        .thenAnswer((_) => recordStartSettled);
    when(() => repository.recordStartRecoveryRequired)
        .thenAnswer((_) => recordStartRecovery);
    when(() => repository.recordStartCaptureLocked)
        .thenAnswer((_) => currentRig.tracks.any((track) => track.isCapturing));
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
    when(() => repository.recordTimingFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.recordTimingCaptureLocked).thenAnswer(
      (_) => currentRig.tracks.any(
        (track) =>
            track.state == TrackState.recording ||
            track.state == TrackState.overdubbing,
      ),
    );
    when(() => repository.recordTimingSettingsSettled).thenReturn(true);
    when(() => repository.recordTimingRecoveryRequired).thenReturn(false);
    when(() => repository.defaultRecordTiming)
        .thenAnswer((_) => confirmedTiming);
    when(() => repository.trackRecordTimingOverrides)
        .thenAnswer((_) => Map.unmodifiable(confirmedTrackTiming));
    when(() => repository.recordTimingRestartIntent).thenAnswer(
      (_) => (
        defaultTiming: confirmedTiming,
        rememberedDivision: rememberedDivision,
        trackOverrides: Map.unmodifiable(confirmedTrackTiming),
      ),
    );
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
      rememberedDivision =
          call.namedArguments[#rememberedDivision] as GridDivision;
      confirmedTrackTiming = Map.of(
        call.namedArguments[#trackOverrides] as Map<int, RecordTiming>,
      );
      return EngineResult.ok;
    });
    when(
      () => repository.setRecordTiming(
        any(),
        releasedTiming: any(named: 'releasedTiming'),
      ),
    ).thenAnswer((call) {
      confirmedTiming = call.positionalArguments.single as RecordTiming;
      if (confirmedTiming.quantize) {
        rememberedDivision = confirmedTiming.division;
      }
      return EngineResult.ok;
    });
    when(
      () => repository.setTrackRecordTiming(
        channel: any(named: 'channel'),
        timing: any(named: 'timing'),
        releasedTiming: any(named: 'releasedTiming'),
      ),
    ).thenAnswer((call) {
      final channel = call.namedArguments[#channel] as int;
      final value = call.namedArguments[#timing] as RecordTiming?;
      if (value == null) {
        confirmedTrackTiming.remove(channel);
      } else {
        confirmedTrackTiming[channel] = value;
      }
      return EngineResult.ok;
    });
    when(() => repository.recordLengthCaptureLocked).thenAnswer(
      (_) => currentRig.tracks.any(
        (track) =>
            track.state == TrackState.recording ||
            track.state == TrackState.overdubbing,
      ),
    );
    when(() => repository.lengthRecoveryRequired).thenReturn(false);
    when(() => repository.lengthSettingsSettled).thenReturn(true);
    when(() => repository.trackLengthPresetOverrides)
        .thenAnswer((_) => Map.unmodifiable(confirmedTrackLengths));
    when(() => repository.lengthRestartIntent).thenAnswer(
      (_) => (
        defaultBars: confirmedLength,
        trackOverrides: Map<int, int>.unmodifiable(confirmedTrackLengths),
        mode: confirmedMode,
      ),
    );
    when(() => repository.sessionTransport).thenAnswer(
      (_) => TransportState(
        defaultLengthPresetBars: confirmedLength,
        looperMode: confirmedMode,
        recordTiming: confirmedTiming,
        quantizeDiv: rememberedDivision,
        clickMode: confirmedClickMode,
        countInBars: confirmedCountIn,
        autoRecord: confirmedSoundStart,
      ),
    );
    when(() => repository.settleLengthSettings())
        .thenAnswer((_) async => EngineResult.ok);
    states = StreamController<LooperState>.broadcast();
    rigReplaced = StreamController<void>.broadcast();
    when(() => repository.looperModeBlock(any()))
        .thenReturn(const LooperModeBlock(LooperModeGate.open));
    when(() => repository.clearLooperModeBlock(any()))
        .thenReturn(const LooperModeBlock(LooperModeGate.open));
    when(() => repository.looperState).thenAnswer(
      (_) => states.stream.map((state) {
        currentRig = state;
        clickModeCaptureLocked = state.tracks.any(
          (track) =>
              track.state == TrackState.recording ||
              track.state == TrackState.overdubbing,
        );
        return state;
      }),
    );
    when(() => repository.rigReplaced).thenAnswer((_) => rigReplaced.stream);
    when(() => repository.state).thenAnswer((_) => currentRig);
    when(
      () => repository.setLengthSettings(
        defaultBars: any(named: 'defaultBars'),
        overrides: any(named: 'overrides'),
        mode: any(named: 'mode'),
        released: any(named: 'released'),
      ),
    ).thenAnswer((call) {
      final bars = call.namedArguments[#defaultBars] as int;
      final overrides = call.namedArguments[#overrides] as Map<int, int>;
      final mode = call.namedArguments[#mode] as LooperMode?;
      // A length edit (no mode switch) changes one address; route it to that
      // address's stub, which the cases below override to refuse.
      if (mode == null) {
        if (bars != confirmedLength) {
          return repository.setDefaultLengthPreset(bars);
        }
        for (var channel = 0; channel < 8; channel++) {
          if (overrides[channel] != confirmedTrackLengths[channel]) {
            return repository.setTrackLengthPreset(
              channel: channel,
              bars: overrides[channel],
            );
          }
        }
      }
      confirmedLength = bars;
      confirmedTrackLengths = Map.of(overrides);
      confirmedMode = mode ?? confirmedMode;
      return EngineResult.ok;
    });
    when(
      () => repository.setTrackLengthPreset(
        channel: any(named: 'channel'),
        bars: any(named: 'bars'),
        releasedBars: any(named: 'releasedBars'),
      ),
    ).thenAnswer((call) {
      final channel = call.namedArguments[#channel] as int;
      final bars = call.namedArguments[#bars] as int?;
      if (bars == null) {
        confirmedTrackLengths.remove(channel);
      } else {
        confirmedTrackLengths[channel] = bars;
      }
      return EngineResult.ok;
    });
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
          when(() => repository.settleClickVolume())
              .thenAnswer((_) async => EngineResult.ok),
      () =>
          when(() => repository.setRecDub(enabled: any(named: 'enabled')))
              .thenReturn(EngineResult.ok),
      () =>
          when(() => repository.setDefaultLengthPreset(any()))
              .thenAnswer((call) {
                confirmedLength = call.positionalArguments.single as int;
                return EngineResult.ok;
              }),
      () => when(() => repository.setOverdubDecay(any())).thenAnswer((call) {
        confirmedDecay = call.positionalArguments.single as int;
        return EngineResult.ok;
      }),
    ]) {
      stub();
    }
  });

  tearDown(() async {
    await states.close();
    await rigReplaced.close();
  });

  void seed(LooperState state) {
    currentRig = state;
    confirmedLength = state.transport.defaultLengthPresetBars;
    confirmedMode = state.transport.looperMode;
    confirmedTrackLengths = {
      for (final track in state.tracks)
        if (track.lengthPresetOverride != null)
          track.channel: track.lengthPresetOverride!,
    };
    confirmedDecay = state.transport.overdubDecay;
    confirmedTrackDecay = {};
    for (final track in state.tracks) {
      final value = track.overdubDecayOverride;
      if (value != null) confirmedTrackDecay[track.channel] = value;
    }
    confirmedOneShot = state.transport.defaultOneShot;
    confirmedTrackOneShot = {
      for (final track in state.tracks)
        if (track.oneShotOverride != null)
          track.channel: track.oneShotOverride!,
    };
    confirmedTiming = state.transport.recordTiming;
    confirmedClickMode = state.transport.clickMode;
    clickModeCaptureLocked = state.tracks.any(
      (track) =>
          track.state == TrackState.recording ||
          track.state == TrackState.overdubbing,
    );
    rememberedDivision = state.transport.quantizeDiv;
    confirmedTrackTiming = {
      for (final track in state.tracks)
        if (track.recordTimingOverride != null)
          track.channel: track.recordTimingOverride!,
    };
    when(() => bloc.state).thenReturn(state);
    whenListen(bloc, states.stream, initialState: state);
  }

  late TempoCubit tempo;
  late RecordSettings options;
  late PlaybackSettings playbackOwner;
  late PlaybackOptionsCubit playback;
  late RecordTimingCubit timing;
  late TracksCubit tracks;

  Future<void> pump(
    WidgetTester tester, {
    LooperState state = _rig,
    LoopSettingsTab initial = LoopSettingsTab.mode,
    ClickMode? savedClickMode,
    int? savedCountIn,
    bool loadRecordStart = true,
    ValueNotifier<Key>? pageIdentity,
  }) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    seed(state);
    // The Click owner's startup read waits the settings writer initialized in
    // its zone. Rebind that writer inside testWidgets while retaining values
    // seeded before pump (for example the saved count-in choice).
    settings = SettingsRepository(store: store);
    if (savedClickMode != null) {
      await settings.restoreClickModeCheckpoint(savedClickMode.code);
    }
    if (savedCountIn != null) {
      await settings.saveRecordStartSettings(
        countInBars: savedCountIn,
        soundStart: false,
      );
    }
    await settings.saveLooperMode(confirmedMode.code);
    await settings.saveDefaultLengthPreset(confirmedLength);
    for (final entry in confirmedTrackLengths.entries) {
      await settings.saveTrackLengthPreset(entry.key, entry.value);
    }
    await settings.restoreDecayCheckpoint(
      channel: null,
      percent: confirmedDecay,
    );
    for (final entry in confirmedTrackDecay.entries) {
      await settings.restoreDecayCheckpoint(
        channel: entry.key,
        percent: entry.value,
      );
    }
    await settings.restoreOneShotCheckpoint(
      channel: null,
      oneShot: confirmedOneShot,
    );
    for (final entry in confirmedTrackOneShot.entries) {
      await settings.restoreOneShotCheckpoint(
        channel: entry.key,
        oneShot: entry.value,
      );
    }
    await settings.restoreRecordTimingCheckpoint((
      quantize: confirmedTiming.quantize,
      division: rememberedDivision.code,
      trackOverrides: {
        for (final entry in confirmedTrackTiming.entries)
          entry.key: entry.value.code,
      },
    ));
    tempoOwner = TempoSettings(
      log: silentLog,
      repository: repository,
      settings: settings,
    );
    final closeTempoOwner = tempoOwner.close;
    addTearDown(() => unawaited(closeTempoOwner()));
    tempo = TempoCubit(settings: tempoOwner);
    await tempoOwner.clickModeOwner.load();
    if (loadRecordStart) await tempoOwner.recordStartOwner.load();
    options = RecordSettings(
      log: silentLog,
      repository: repository,
      settings: settings,
    );
    playbackOwner = PlaybackSettings(
      log: silentLog,
      repository: repository,
      settings: settings,
    );
    final closePlaybackOwner = playbackOwner.close;
    addTearDown(() => unawaited(closePlaybackOwner()));
    await playbackOwner.load();
    playback = PlaybackOptionsCubit(settings: playbackOwner);
    await options.load();
    final timingOwner = RecordTimingSettings(
      log: silentLog,
      repository: repository,
      settings: settings,
    );
    addTearDown(() => unawaited(timingOwner.close()));
    timing = RecordTimingCubit(settings: timingOwner);
    await timingOwner.load();
    tracks = TracksCubit(settings: settings);
    resetSegnoNavigatorForTest();
    final closeRecordOwner = options.close;
    addTearDown(() => unawaited(closeRecordOwner()));
    for (final cubit in <BlocBase<Object?>>[tempo, playback, timing, tracks]) {
      addTearDown(() => unawaited(cubit.close()));
    }
    await tester.pumpWidget(
      RepositoryProvider<LooperRepository>.value(
        value: repository,
        child: MultiBlocProvider(
          providers: [
            BlocProvider<LooperBloc>.value(value: bloc),
            BlocProvider.value(value: tempo),
            BlocProvider(create: (_) => RecordOptionsCubit(settings: options)),
            BlocProvider.value(value: playback),
            BlocProvider.value(value: timing),
            BlocProvider.value(value: tracks),
          ],
          child: MaterialApp(
            builder: (context, child) =>
                BlocProvider.value(value: notices, child: child),
            navigatorKey: segnoNavigatorKey,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(
              extensions: [
                SurfaceTheme.dark,
                SpacingTheme.standard,
                NoticeTheme.standard,
                // The keypad sheet's Cancel is a console tap target.
                routingGraphThemeFromSurface(SurfaceTheme.dark),
              ],
            ),
            home: pageIdentity == null
                ? LoopSettingsPage(initial: initial)
                : ValueListenableBuilder<Key>(
                    valueListenable: pageIdentity,
                    builder: (_, key, _) =>
                        LoopSettingsPage(key: key, initial: initial),
                  ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  AppLocalizations l10nOf(WidgetTester tester) =>
      AppLocalizations.of(tester.element(find.byType(LoopSettingsPage)));

  // The decay readout showing [text]: Follow tempo's Off is on the same tab.
  Finder decayReadout(String text) => find.descendant(
    of: find.byKey(const Key('loop_decay_readout')),
    matching: find.text(text),
  );

  testWidgets('refused length tap explains failure and keeps saved choice', (
    tester,
  ) async {
    final failures = StreamController<EngineResult>.broadcast();
    addTearDown(failures.close);
    when(() => repository.lengthSettingsFailures)
        .thenAnswer((_) => failures.stream);
    when(() => repository.setDefaultLengthPreset(any())).thenAnswer((_) {
      failures.add(EngineResult.invalid);
      return EngineResult.invalid;
    });
    await pump(tester, initial: LoopSettingsTab.recording);
    clearInteractions(repository);

    await tester.tap(find.byKey(const Key('loop_length_bars')));
    await tester.pumpAndSettle();

    expect(said.titles, contains(l10nOf(tester).loopSettingsRefused));
    expect(find.byKey(const Key('loop_stepper_value')), findsOneWidget);
    expect(find.text('4'), findsOneWidget);
    expect(
      find.text(l10nOf(tester).loopLengthNotApplied('Auto')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<LoopChoiceButton>(find.byKey(const Key('loop_length_auto')))
          .selected,
      isTrue,
    );
    expect(options.state.defaultLengthBars, 0);
    expect(await settings.loadDefaultLengthPreset(), 0);
    // Only the settle before admission: a refused admission awaits no
    // receipt.
    verify(() => repository.settleLengthSettings()).called(1);
  });

  testWidgets('capacity refusal explains how to raise the loop limit', (
    tester,
  ) async {
    final failures = StreamController<EngineResult>.broadcast();
    addTearDown(failures.close);
    when(() => repository.lengthSettingsFailures)
        .thenAnswer((_) => failures.stream);
    when(() => repository.setDefaultLengthPreset(any())).thenAnswer((_) {
      failures.add(EngineResult.capacity);
      return EngineResult.capacity;
    });
    await pump(tester, initial: LoopSettingsTab.recording);
    clearInteractions(repository);

    await tester.tap(find.byKey(const Key('loop_length_bars')));
    await tester.pumpAndSettle();

    expect(
      find.text(l10nOf(tester).loopLengthCapacityNotApplied('Auto')),
      findsOneWidget,
    );
    expect(
      find.text(l10nOf(tester).loopLengthNotApplied('Auto')),
      findsNothing,
    );
    expect(options.state.defaultLengthBars, 0);
  });

  for (final remount in [false, true]) {
    testWidgets(
      'late Use default refusal belongs only to its page (remount $remount)',
      (tester) async {
        final pageIdentity = ValueNotifier<Key>(UniqueKey());
        addTearDown(pageIdentity.dispose);
        await pump(
          tester,
          initial: LoopSettingsTab.recording,
          pageIdentity: pageIdentity,
          state: const LooperState(
            tracks: [Track(lengthPresetOverride: 6)],
            transport: TransportState(looperMode: LooperMode.song),
          ),
        );
        await tester.tap(find.byKey(const Key('loop_scope_track_0')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('loop_length_use_default')),
          findsOneWidget,
        );
        final receipt = Completer<EngineResult>();
        var observedReceipt = false;
        when(() => repository.setTrackLengthPreset(channel: 0, bars: null))
            .thenReturn(EngineResult.ok);
        when(() => repository.settleLengthSettings()).thenAnswer((_) {
          observedReceipt = true;
          return receipt.future;
        });
        await tester.tap(find.byKey(const Key('loop_length_use_default')));
        await tester.pumpAndSettle();
        expect(observedReceipt, isTrue);
        expect(options.state.trackLengthPresetOverrides, {0: 6});
        if (remount) {
          pageIdentity.value = UniqueKey();
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('loop_scope_track_0')));
          await tester.pumpAndSettle();
        }
        receipt.complete(EngineResult.invalid);
        await tester.pumpAndSettle();
        final l10n = l10nOf(tester);
        expect(options.state.trackLengthPresetOverrides, {0: 6});
        expect(await settings.loadTrackLengthPreset(0), 6);
        expect(
          find.text(l10n.loopLengthNotApplied(l10n.lengthPresetBars(6))),
          remount ? findsNothing : findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('callback refusal is visible on the mode page', (tester) async {
    final failures = StreamController<EngineResult>.broadcast();
    addTearDown(failures.close);
    when(() => repository.lengthSettingsFailures)
        .thenAnswer((_) => failures.stream);
    await pump(tester);
    failures.add(EngineResult.invalid);
    await tester.pumpAndSettle();

    expect(said.titles, contains(l10nOf(tester).loopSettingsRefused));
    expect(bloc.state.transport.looperMode, LooperMode.song);
    expect(tester.takeException(), isNull);
  });

  testWidgets('slider double tap only resets; single tap and drag commit', (
    tester,
  ) async {
    final previews = <double>[];
    final commits = <double>[];
    var resets = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: const [
            SurfaceTheme.dark,
            SpacingTheme.standard,
            NoticeTheme.standard,
          ],
        ),
        home: Scaffold(
          body: Center(
            child: LoopSlider(
              key: const Key('test_loop_slider'),
              value: 0.5,
              width: 300,
              semanticLabel: 'Test level',
              onChanged: previews.add,
              onChangeEnd: commits.add,
              onDoubleTap: () => resets++,
            ),
          ),
        ),
      ),
    );
    final slider = find.byKey(const Key('test_loop_slider'));
    final tap = tester.getCenter(slider);
    await tester.tapAt(tap);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tapAt(tap);
    await tester.pump(const Duration(milliseconds: 400));
    expect(resets, 1);
    expect(previews, isEmpty);
    expect(commits, isEmpty);

    await tester.tapAt(tap);
    await tester.pump(const Duration(milliseconds: 400));
    expect(previews, hasLength(1));
    expect(commits, hasLength(1));

    await tester.drag(slider, const Offset(70, 0));
    await tester.pumpAndSettle();
    expect(previews.length, greaterThan(1));
    expect(commits, hasLength(2));
  });

  testWidgets('a double tap drops an open keyboard draft and resets', (
    tester,
  ) async {
    var value = 0.5;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: const [
            SurfaceTheme.dark,
            SpacingTheme.standard,
            NoticeTheme.standard,
          ],
        ),
        home: Scaffold(
          body: Center(
            child: StatefulBuilder(
              builder: (context, setState) => LoopSlider(
                key: const Key('test_loop_slider'),
                value: value,
                width: 300,
                semanticLabel: 'Test level',
                onChanged: (next) => setState(() => value = next),
                onEditCancel: (opening) => setState(() => value = opening),
                onDoubleTap: () => setState(() => value = 0.25),
              ),
            ),
          ),
        ),
      ),
    );
    final slider = find.byKey(const Key('test_loop_slider'));
    Focus.of(
      tester.element(
        find
            .descendant(of: slider, matching: find.byType(GestureDetector))
            .first,
      ),
    ).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(value, greaterThan(0.5));

    await doubleTap(tester, slider);
    expect(value, 0.25);
    // Nothing is left for Escape to undo.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(value, 0.25);
  });

  testWidgets('slider with a max stops there for touch, drag and keys', (
    tester,
  ) async {
    const max = 0.9;
    final previews = <double>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: const [
            SurfaceTheme.dark,
            SpacingTheme.standard,
            NoticeTheme.standard,
          ],
        ),
        home: Scaffold(
          body: Center(
            child: LoopSlider(
              key: const Key('test_loop_slider'),
              value: 0.5,
              max: max,
              width: 300,
              semanticLabel: 'Test level',
              onChanged: previews.add,
            ),
          ),
        ),
      ),
    );
    final slider = find.byKey(const Key('test_loop_slider'));
    final rect = tester.getRect(slider);
    await tester.tapAt(rect.centerRight - const Offset(1, 0));
    await tester.pump(const Duration(milliseconds: 400));
    expect(previews.last, max);

    await tester.dragFrom(rect.center, const Offset(400, 0));
    await tester.pumpAndSettle();
    expect(previews.every((value) => value <= max), isTrue);
    expect(previews.last, max);

    Focus.of(
      tester.element(
        find
            .descendant(of: slider, matching: find.byType(GestureDetector))
            .first,
      ),
    ).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    for (var i = 0; i < 80; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    }
    await tester.pump();
    expect(previews.last, max);
    expect(previews.every((value) => value <= max), isTrue);
  });

  group('the page inset (#1590 SET-1, SET-2)', () {
    double titleLeft(WidgetTester tester) =>
        tester.getTopLeft(find.byKey(const Key('loop_settings_title'))).dx;

    testWidgets('the tabs end at the content box in the title row', (
      tester,
    ) async {
      await pump(tester);
      final title = tester.getRect(
        find.byKey(const Key('loop_settings_title')),
      );
      final first = tester.getRect(
        find.byKey(const Key('loop_settings_tab_mode')),
      );
      final last = tester.getRect(
        find.byKey(const Key('loop_settings_tab_playback')),
      );
      expect(title.left, 32);
      expect(last.right, 1920 - 32);
      expect(first.center.dy, title.center.dy);
      expect(title.right, lessThan(first.left));
    });

    testWidgets('the mode cards fill the content box under the title', (
      tester,
    ) async {
      await pump(tester);
      final first = tester.getRect(
        find.byKey(Key('loop_mode_${LooperMode.values.first.name}')),
      );
      final last = tester.getRect(
        find.byKey(Key('loop_mode_${LooperMode.values.last.name}')),
      );
      expect(first.left, titleLeft(tester));
      expect(last.right, 1920 - 32);
    });

    testWidgets('Recording starts under the title', (tester) async {
      await pump(tester, initial: LoopSettingsTab.recording);
      final l10n = AppLocalizations.of(
        tester.element(find.byKey(const Key('loop_settings_title'))),
      );
      expect(
        tester.getTopLeft(find.text(l10n.loopRecordingStart)).dx,
        titleLeft(tester),
      );
    });

    testWidgets('Tempo starts under the title', (tester) async {
      await pump(tester, initial: LoopSettingsTab.tempo);
      expect(
        tester.getTopLeft(find.byKey(const Key('loop_tempo_readout'))).dx,
        titleLeft(tester),
      );
    });
  });

  group('one layout for the four tabs (#1672)', () {
    // Where each tab's first element sits: 30 under the tab row.
    const contentTop = 96 + 124.0;

    testWidgets('every tab starts its content under the tabs', (tester) async {
      await pump(tester);
      expect(
        tester.getTopLeft(find.byKey(const Key('loop_mode_multi'))).dy,
        contentTop,
      );
      await tester.tap(find.byKey(const Key('loop_settings_tab_tempo')));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.byKey(const Key('loop_tempo_entry'))).dy,
        contentTop,
      );
      await tester.tap(find.byKey(const Key('loop_settings_tab_recording')));
      await tester.pumpAndSettle();
      final l10n = AppLocalizations.of(
        tester.element(find.byKey(const Key('loop_settings_title'))),
      );
      expect(
        tester.getTopLeft(find.text(l10n.loopRecordingStart)).dy,
        contentTop,
      );
      await tester.tap(find.byKey(const Key('loop_settings_tab_playback')));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.byKey(const Key('loop_scope_defaults'))).dy,
        contentTop,
      );
    });

    testWidgets('the exact-tempo keypad is drawn at full size', (tester) async {
      await pump(tester, initial: LoopSettingsTab.tempo);
      await tester.tap(find.byKey(const Key('loop_tempo_entry')));
      await tester.pumpAndSettle();
      final sheet = find.byKey(const Key('tempo_entry_sheet'));
      final key = find
          .ancestor(
            of: find.descendant(of: sheet, matching: find.text('1')),
            matching: find.byType(SizedBox),
          )
          .first;
      expect(tester.getSize(key).height, 80);
      expect(
        tester.getSize(find.byKey(const Key('tempo_entry_cancel'))).height,
        64,
      );
    });

    testWidgets('Recording and Playback draw their choices one size', (
      tester,
    ) async {
      await pump(tester, initial: LoopSettingsTab.recording);
      final recording = [
        for (final key in [
          'loop_recording_pedal',
          'loop_recording_play',
          'loop_length_auto',
          'loop_timing_immediately',
        ])
          tester.getSize(find.byKey(Key(key))).height,
      ];
      await tester.tap(find.byKey(const Key('loop_settings_tab_playback')));
      await tester.pumpAndSettle();
      final playback = tester
          .getSize(find.byKey(const Key('loop_playback_loop')))
          .height;
      expect(recording, everyElement(playback));
    });
  });

  group('tabs (#1659)', () {
    LoopChoiceButton tab(WidgetTester tester, String name) => tester
        .widget<LoopChoiceButton>(find.byKey(Key('loop_settings_tab_$name')));

    testWidgets('four tabs replace the hub and switch the page', (
      tester,
    ) async {
      await pump(tester);
      final l10n = l10nOf(tester);
      expect(find.byKey(const Key('loop_settings_page_mode')), findsOneWidget);
      expect(find.text(l10n.loopSettingsTitle), findsOneWidget);
      expect(find.text(l10n.loopSettingsCrumb), findsOneWidget);
      for (final (name, label) in [
        ('mode', l10n.loopTabMode),
        ('tempo', l10n.loopTabTempo),
        ('recording', l10n.loopTabRecording),
        ('playback', l10n.loopTabPlayback),
      ]) {
        expect(tab(tester, name).label, label);
        await tester.tap(find.byKey(Key('loop_settings_tab_$name')));
        await tester.pumpAndSettle();
        expect(find.byKey(Key('loop_settings_page_$name')), findsOneWidget);
        for (final other in LoopSettingsTab.values) {
          expect(tab(tester, other.name).selected, other.name == name);
        }
      }
    });

    testWidgets('Enter on a focused tab switches and keeps the focus there', (
      tester,
    ) async {
      await pump(tester);
      final recording = find.byKey(const Key('loop_settings_tab_recording'));
      Focus.of(
        tester.element(
          find.descendant(of: recording, matching: find.byType(InkWell)).first,
        ),
      ).requestFocus();
      await tester.pump();
      final focused = FocusManager.instance.primaryFocus;
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('loop_settings_page_recording')),
        findsOneWidget,
      );
      expect(FocusManager.instance.primaryFocus, same(focused));
      expect(focused!.hasPrimaryFocus, isTrue);
    });

    testWidgets('opens on the tab it is asked for', (tester) async {
      await pump(tester, initial: LoopSettingsTab.playback);
      expect(
        find.byKey(const Key('loop_settings_page_playback')),
        findsOneWidget,
      );
      expect(tab(tester, 'playback').selected, isTrue);
    });

    testWidgets('Back leaves the route from any tab', (tester) async {
      await pump(tester, initial: LoopSettingsTab.recording);
      segnoNavigatorKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) =>
              const LoopSettingsPage(initial: LoopSettingsTab.tempo),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_settings_page_tempo')), findsOneWidget);
      await tester.tap(find.byKey(const Key('loop_settings_back')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_settings_page_tempo')), findsNothing);
      expect(
        find.byKey(const Key('loop_settings_page_recording')),
        findsOneWidget,
      );
    });

    testWidgets('the next visit opens on the tab last open', (tester) async {
      await pump(tester);
      unawaited(openLoopSettings());
      await tester.pumpAndSettle();
      // The pumped page is under the pushed one; only the top one is hit.
      expect(find.byKey(const Key('loop_settings_page_mode')), findsWidgets);
      await tester.tap(
        find.byKey(const Key('loop_settings_tab_recording')).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_settings_back')).last);
      await tester.pumpAndSettle();

      unawaited(openLoopSettings());
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('loop_settings_page_recording')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('loop_settings_back')).last);
      await tester.pumpAndSettle();

      // A tab asked for by name wins, and becomes the last one open.
      unawaited(openLoopSettings(initial: LoopSettingsTab.tempo));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_settings_page_tempo')), findsOneWidget);
      await tester.tap(find.byKey(const Key('loop_settings_back')).last);
      await tester.pumpAndSettle();
      unawaited(openLoopSettings());
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_settings_page_tempo')), findsOneWidget);
    });

    testWidgets('a tab switch drops an unfinished edit without committing it', (
      tester,
    ) async {
      await pump(tester, initial: LoopSettingsTab.playback);
      final slider = find.byKey(const Key('loop_decay_slider'));
      Focus.of(
        tester.element(
          find
              .descendant(of: slider, matching: find.byType(GestureDetector))
              .first,
        ),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(find.text(l10nOf(tester).loopDecayPercent(1)), findsOneWidget);

      await tester.tap(find.byKey(const Key('loop_settings_tab_recording')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_settings_tab_playback')));
      await tester.pumpAndSettle();
      expect(playback.state.overdubDecay, 0);
      expect(decayReadout(l10nOf(tester).loopDecayOff), findsOneWidget);
    });
  });

  group('one track selection for the visit (#1659)', () {
    bool scoped(WidgetTester tester, String key) => tester
        .widget<LoopChoiceButton>(find.byKey(Key('loop_scope_$key')))
        .selected;

    testWidgets('opens at Defaults on both scoped tabs', (tester) async {
      await pump(tester, initial: LoopSettingsTab.recording);
      expect(scoped(tester, 'defaults'), isTrue);
      await tester.tap(find.byKey(const Key('loop_settings_tab_playback')));
      await tester.pumpAndSettle();
      expect(scoped(tester, 'defaults'), isTrue);
    });

    testWidgets('a track picked on Recording is the one Playback shows, '
        'and back', (tester) async {
      await pump(
        tester,
        initial: LoopSettingsTab.recording,
        state: const LooperState(
          tracks: [
            Track(),
            Track(channel: 1, oneShotOverride: true),
            Track(channel: 2, lengthPresetOverride: 6),
          ],
          transport: TransportState(looperMode: LooperMode.song),
        ),
      );
      await tester.tap(find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('loop_settings_tab_playback')));
      await tester.pumpAndSettle();
      expect(scoped(tester, 'track_1'), isTrue);
      expect(scoped(tester, 'defaults'), isFalse);
      // The second track's own Once, not the default Loop.
      expect(
        tester
            .widget<LoopChoiceButton>(
              find.byKey(const Key('loop_playback_once')),
            )
            .selected,
        isTrue,
      );

      await tester.tap(find.byKey(const Key('loop_scope_track_2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_settings_tab_mode')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_settings_tab_recording')));
      await tester.pumpAndSettle();
      expect(scoped(tester, 'track_2'), isTrue);
      expect(find.byKey(const Key('loop_length_use_default')), findsOneWidget);
      expect(find.text('6'), findsOneWidget);
    });

    testWidgets('a new visit starts at Defaults again', (tester) async {
      await pump(tester);
      unawaited(openLoopSettings(initial: LoopSettingsTab.playback));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      expect(scoped(tester, 'track_1'), isTrue);
      await tester.tap(find.byKey(const Key('loop_settings_back')).last);
      await tester.pumpAndSettle();

      unawaited(openLoopSettings());
      await tester.pumpAndSettle();
      expect(scoped(tester, 'defaults'), isTrue);
    });
  });

  group('locks (#1659)', () {
    const recording = LooperState(
      tracks: [
        Track(state: TrackState.recording, lengthFrames: 10),
        Track(channel: 1),
      ],
      transport: TransportState(looperMode: LooperMode.song),
    );

    List<LoopChoiceButton> choices(WidgetTester tester, List<String> keys) => [
      for (final key in keys)
        tester.widget<LoopChoiceButton>(find.byKey(Key(key))),
    ];

    testWidgets('a take recording locks everything on Recording', (
      tester,
    ) async {
      await pump(tester, state: recording, initial: LoopSettingsTab.recording);
      expect(find.byKey(const Key('loop_lock_banner')), findsOneWidget);
      for (final button in choices(tester, [
        'loop_recording_pedal',
        'loop_recording_sound',
        'loop_recording_play',
        'loop_recording_overdub',
        'loop_length_auto',
        'loop_length_bars',
        for (final timing in RecordTiming.values) 'loop_timing_${timing.name}',
      ])) {
        expect(button.enabled, isFalse, reason: button.label);
      }
      // The selector still browses the tracks.
      expect(
        tester
            .widget<LoopChoiceButton>(
              find.byKey(const Key('loop_scope_track_1')),
            )
            .enabled,
        isTrue,
      );
      clearInteractions(repository);
      await tester.tap(find.byKey(const Key('loop_recording_overdub')));
      await tester.pumpAndSettle();
      expect(options.state.recDub, isFalse);
    });

    testWidgets('the locked Recording layout ends inside the frame', (
      tester,
    ) async {
      await pump(tester, state: recording, initial: LoopSettingsTab.recording);
      final note = tester.getRect(find.byKey(const Key('loop_timing_note')));
      expect(note.bottom, lessThanOrEqualTo(1080));
      expect(
        tester.getRect(find.byKey(const Key('loop_lock_banner'))).bottom,
        lessThan(
          tester.getRect(find.text(l10nOf(tester).loopRecordingStart)).top,
        ),
      );
    });

    testWidgets('nothing on Playback locks while a take records', (
      tester,
    ) async {
      await pump(tester, state: recording, initial: LoopSettingsTab.playback);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_lock_banner')), findsNothing);
      for (final button in choices(tester, [
        'loop_playback_loop',
        'loop_playback_once',
        'loop_audio_follow_off',
        'loop_audio_follow_on',
      ])) {
        expect(button.enabled, isTrue, reason: button.label);
      }
      await tester.tap(find.byKey(const Key('loop_playback_once')));
      await tester.pumpAndSettle();
      expect(playback.state.defaultOneShot, isTrue);
    });
  });

  group('merged pages (#1659)', () {
    testWidgets('Recording: start and second press side by side over the '
        'selector, then length and timing', (tester) async {
      await pump(tester, initial: LoopSettingsTab.recording);
      Rect at(Finder finder) => tester.getRect(finder);
      final pedal = at(find.byKey(const Key('loop_recording_pedal')));
      final play = at(find.byKey(const Key('loop_recording_play')));
      final selector = at(find.byKey(const Key('loop_scope_defaults')));
      final length = at(find.byKey(const Key('loop_length_auto')));
      final timing = at(find.byKey(const Key('loop_timing_immediately')));
      expect(pedal.top, play.top);
      expect(pedal.left, 32);
      expect(
        at(find.byKey(const Key('loop_recording_overdub'))).right,
        moreOrLessEquals(1920 - 32),
      );
      expect(
        at(find.byKey(const Key('loop_recording_note'))).bottom,
        lessThan(selector.top),
      );
      expect(selector.bottom, lessThan(length.top));
      expect(
        at(find.byKey(const Key('loop_length_note'))).bottom,
        lessThan(timing.top),
      );
      expect(
        at(find.byKey(const Key('loop_timing_sixteenth'))).right,
        moreOrLessEquals(1920 - 32),
      );
    });

    testWidgets('Playback: Follow tempo and Pitch side by side under decay', (
      tester,
    ) async {
      await pump(tester, initial: LoopSettingsTab.playback);
      await tester.pumpAndSettle();
      Rect at(Finder finder) => tester.getRect(finder);
      final follow = at(find.byKey(const Key('loop_audio_follow_off')));
      final pitch = at(find.byKey(const Key('loop_audio_pitch_unchanged')));
      expect(follow.top, pitch.top);
      expect(follow.left, 32);
      expect(
        at(find.byKey(const Key('loop_audio_pitch_follows'))).right,
        moreOrLessEquals(1920 - 32),
      );
      expect(
        at(find.byKey(const Key('loop_decay_note'))).bottom,
        lessThan(follow.top),
      );
      expect(
        at(find.byKey(const Key('loop_audio_pitch_note'))).bottom,
        lessThanOrEqualTo(1080),
      );
    });
  });

  group('Loop mode', () {
    // Track 1 and Track 2 hold four bars and Track 3 three, at 120 bpm.
    const lengths = LooperState(
      tracks: [
        Track(state: TrackState.stopped, lengthFrames: 384000),
        Track(channel: 1, state: TrackState.stopped, lengthFrames: 384000),
        Track(channel: 2, state: TrackState.stopped, lengthFrames: 288000),
      ],
      transport: TransportState(
        deviceRunning: true,
        tempoBpm: 120,
        tempoSource: TempoSource.manual,
        looperMode: LooperMode.song,
      ),
      status: EngineStatus(sampleRate: 48000),
    );

    LooperState inMode(LooperState state, LooperMode mode) => LooperState(
      tracks: state.tracks,
      transport: TransportState(
        deviceRunning: state.transport.deviceRunning,
        tempoBpm: state.transport.tempoBpm,
        tempoSource: state.transport.tempoSource,
        masterLengthFrames: state.transport.masterLengthFrames,
        looperMode: mode,
      ),
      status: state.status,
    );

    /// The engine reads [block] for [mode], and the panel's action leaves
    /// [after] behind.
    void blocked(
      LooperMode mode,
      LooperModeBlock block, {
      LooperModeBlock after = const LooperModeBlock(LooperModeGate.open),
    }) {
      when(() => repository.looperModeBlock(mode)).thenReturn(block);
      when(() => repository.clearLooperModeBlock(mode)).thenAnswer((_) {
        when(() => repository.looperModeBlock(mode)).thenReturn(after);
        return block;
      });
    }

    String label(WidgetTester tester, String key) =>
        tester.widget<LoopOutlinedButton>(find.byKey(Key(key))).label!;

    testWidgets('an open mode switches at once and says so; the current one '
        'is marked', (tester) async {
      await pump(tester);
      final l10n = l10nOf(tester);
      expect(find.byKey(const Key('loop_mode_song')), findsOneWidget);
      expect(find.text(l10n.loopModeMultiDesc), findsOneWidget);
      await tester.tap(find.byKey(const Key('loop_mode_free')));
      await tester.pumpAndSettle();
      // The page writes the mode through the Record length owner.
      expect(confirmedMode, LooperMode.free);
      expect(store.values['looper.mode'], LooperMode.free.code);
      expect(find.byKey(const Key('loop_mode_panel')), findsNothing);

      states.add(inMode(_rig, LooperMode.free));
      await tester.pumpAndSettle();
      expect(find.text(l10n.loopModeSwitched('Free')), findsOneWidget);
    });

    testWidgets('a refused card is dimmed and locked, keeps its description '
        'and says why under it', (tester) async {
      blocked(
        LooperMode.multi,
        const LooperModeBlock(LooperModeGate.spans, channels: [2]),
      );
      blocked(
        LooperMode.band,
        const LooperModeBlock(LooperModeGate.capturing, channels: [1]),
      );
      blocked(
        LooperMode.sync,
        const LooperModeBlock(LooperModeGate.queued, channels: [0]),
      );
      await pump(tester, state: lengths);
      final l10n = l10nOf(tester);
      for (final (mode, reason) in [
        (LooperMode.multi, l10n.loopModeReasonEqualLengths),
        (LooperMode.band, l10n.loopModeReasonCapturing),
        (LooperMode.sync, l10n.loopModeReasonQueued),
      ]) {
        final card = find.byKey(Key('loop_mode_${mode.name}'));
        expect(
          find.descendant(of: card, matching: find.text(reason)),
          findsOneWidget,
        );
        expect(find.byKey(Key('loop_mode_${mode.name}_lock')), findsOneWidget);
        expect(find.byKey(Key('loop_mode_${mode.name}_how')), findsOneWidget);
        expect(
          tester
              .widget<Opacity>(
                find.descendant(of: card, matching: find.byType(Opacity)),
              )
              .opacity,
          lessThan(1),
        );
      }
      expect(find.text(l10n.loopModeMultiDesc), findsOneWidget);
      expect(find.text(l10n.loopModeBandDesc), findsOneWidget);
      // An available card has neither.
      expect(find.byKey(const Key('loop_mode_free_lock')), findsNothing);
      expect(find.byKey(const Key('loop_mode_free_how')), findsNothing);
    });

    testWidgets('the Undo the panel names is one the engine takes: Song and '
        'Free take any length back, the other modes send it to Free', (
      tester,
    ) async {
      blocked(
        LooperMode.multi,
        const LooperModeBlock(LooperModeGate.spans, channels: [0]),
      );
      blocked(
        LooperMode.sync,
        const LooperModeBlock(LooperModeGate.spans, channels: [0]),
      );
      await pump(tester, state: lengths);
      for (final (current, target, undo) in [
        (LooperMode.song, LooperMode.multi, 'switch back to Song and press'),
        (LooperMode.free, LooperMode.multi, 'switch back to Free and press'),
        (LooperMode.sync, LooperMode.multi, 'switch to Free and press Undo.'),
        (LooperMode.band, LooperMode.multi, 'switch to Free and press Undo.'),
        (LooperMode.multi, LooperMode.sync, 'switch to Free and press Undo.'),
      ]) {
        states.add(inMode(lengths, current));
        await tester.pumpAndSettle();
        final card = find.byKey(Key('loop_mode_${target.name}'));
        await tester.tap(card);
        await tester.pumpAndSettle();
        expect(find.textContaining(undo), findsOneWidget, reason: '$current');
        await tester.tap(find.byKey(const Key('loop_mode_panel_keep')));
        await tester.pumpAndSettle();
      }
    });

    testWidgets('lengths that do not fit: the panel names the track, Keep '
        'changes nothing, and the action clears it and switches', (
      tester,
    ) async {
      blocked(
        LooperMode.multi,
        const LooperModeBlock(LooperModeGate.spans, channels: [2]),
      );
      await pump(tester, state: lengths);
      final l10n = l10nOf(tester);
      await tester.tap(find.byKey(const Key('loop_mode_multi')));
      await tester.pumpAndSettle();

      expect(find.text(l10n.loopModeLengthsTitle('Multi')), findsOneWidget);
      expect(
        find.textContaining('TRACK 3 does not fit the other tracks.'),
        findsOneWidget,
      );
      expect(
        find.textContaining('switch back to Song and press Undo.'),
        findsOneWidget,
      );
      expect(label(tester, 'loop_mode_panel_keep'), 'Keep Song');
      expect(label(tester, 'loop_mode_panel_fix'), 'Clear TRACK 3 and switch');
      // Each recorded track's length, the one to clear said apart.
      expect(
        find.descendant(
          of: find.byKey(const Key('loop_mode_length_0')),
          matching: find.text('4 bars'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('loop_mode_length_2')),
          matching: find.text('3 bars'),
        ),
        findsOneWidget,
      );
      expect(confirmedMode, LooperMode.song);

      await tester.tap(find.byKey(const Key('loop_mode_panel_keep')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_mode_panel')), findsNothing);
      verifyNever(() => repository.clearLooperModeBlock(any()));
      expect(confirmedMode, LooperMode.song);

      await tester.tap(find.byKey(const Key('loop_mode_multi')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_mode_panel_fix')));
      await tester.pumpAndSettle();
      verifyInOrder([
        () => repository.clearLooperModeBlock(LooperMode.multi),
        () => repository.setLengthSettings(
          defaultBars: any(named: 'defaultBars'),
          overrides: any(named: 'overrides'),
          mode: LooperMode.multi,
          released: any(named: 'released'),
        ),
      ]);
      expect(confirmedMode, LooperMode.multi);

      states.add(inMode(lengths, LooperMode.multi));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_mode_panel')), findsNothing);
      expect(
        find.text(l10n.loopModeSwitchedCleared(1, 'Multi', 'TRACK 3')),
        findsOneWidget,
      );
    });

    testWidgets('a take in progress: the action ends it, and the switch '
        'waits for the take to end', (tester) async {
      const take = LooperModeBlock(LooperModeGate.capturing, channels: [1]);
      final recording = LooperState(
        tracks: [
          lengths.tracks[0],
          const Track(channel: 1, state: TrackState.recording),
          lengths.tracks[2],
        ],
        transport: lengths.transport,
        status: lengths.status,
      );
      blocked(LooperMode.sync, take, after: take);
      await pump(tester, state: recording);
      final l10n = l10nOf(tester);
      await tester.tap(find.byKey(const Key('loop_mode_sync')));
      await tester.pumpAndSettle();

      expect(find.text(l10n.loopModeRecordingTitle(1, 'TRACK 2')), findsOne);
      expect(find.text(l10n.loopModeChipRecording('TRACK 2')), findsOne);
      expect(label(tester, 'loop_mode_panel_keep'), l10n.loopModeTakeKeep);
      expect(
        label(tester, 'loop_mode_panel_fix'),
        'Stop the take and switch to Sync',
      );

      await tester.tap(find.byKey(const Key('loop_mode_panel_fix')));
      await tester.pump();
      verify(() => repository.clearLooperModeBlock(LooperMode.sync)).called(1);
      expect(confirmedMode, LooperMode.song);
      expect(label(tester, 'loop_mode_panel_fix'), l10n.loopModeTakeFinishing);
      // The take is ending either way: Keep now only keeps the mode.
      expect(label(tester, 'loop_mode_panel_keep'), 'Keep Song');
      expect(
        tester
            .widget<LoopOutlinedButton>(
              find.byKey(const Key('loop_mode_panel_fix')),
            )
            .onTap,
        isNull,
      );

      // The take ends: the gate opens and the held switch goes through.
      when(() => repository.looperModeBlock(LooperMode.sync))
          .thenReturn(const LooperModeBlock(LooperModeGate.playing));
      states.add(
        LooperState(
          tracks: [
            lengths.tracks[0],
            const Track(
              channel: 1,
              state: TrackState.playing,
              lengthFrames: 384000,
            ),
            lengths.tracks[2],
          ],
          transport: lengths.transport,
          status: lengths.status,
        ),
      );
      await tester.pumpAndSettle();
      expect(confirmedMode, LooperMode.sync);
      verifyNever(() => repository.clearLooperModeBlock(LooperMode.sync));

      states.add(inMode(lengths, LooperMode.sync));
      await tester.pumpAndSettle();
      expect(
        find.text(l10n.loopModeSwitchedTake('TRACK 2', 'Sync')),
        findsOneWidget,
      );
    });

    testWidgets('a count-in: the panel offers to cancel it', (tester) async {
      blocked(LooperMode.sync, const LooperModeBlock(LooperModeGate.capturing));
      await pump(tester, state: lengths);
      final l10n = l10nOf(tester);
      await tester.tap(find.byKey(const Key('loop_mode_sync')));
      await tester.pumpAndSettle();
      expect(find.text(l10n.loopModeCountInTitle), findsOneWidget);
      expect(
        label(tester, 'loop_mode_panel_fix'),
        'Cancel the count-in and switch to Sync',
      );
      await tester.tap(find.byKey(const Key('loop_mode_panel_fix')));
      await tester.pumpAndSettle();
      expect(confirmedMode, LooperMode.sync);
      states.add(inMode(lengths, LooperMode.sync));
      await tester.pumpAndSettle();
      expect(find.text(l10n.loopModeSwitchedCountIn('Sync')), findsOneWidget);
    });

    testWidgets('a queued action: the panel names what the track waits for, '
        'and the action cancels it and switches', (tester) async {
      final armed = LooperState(
        tracks: [
          lengths.tracks[0],
          lengths.tracks[1],
          const Track(
            channel: 2,
            pending: true,
            pendingTrigger: ArmTrigger.sound,
          ),
        ],
        transport: lengths.transport,
        status: lengths.status,
      );
      blocked(
        LooperMode.free,
        const LooperModeBlock(LooperModeGate.queued, channels: [2]),
      );
      await pump(tester, state: armed);
      final l10n = l10nOf(tester);
      await tester.tap(find.byKey(const Key('loop_mode_free')));
      await tester.pumpAndSettle();

      expect(find.text(l10n.loopModeQueuedTitle(1, 'TRACK 3')), findsOne);
      expect(find.text(l10n.loopModeChipSound('TRACK 3')), findsOne);
      expect(label(tester, 'loop_mode_panel_keep'), l10n.consoleKeepIt);
      expect(
        label(tester, 'loop_mode_panel_fix'),
        'Cancel it and switch to Free',
      );
      expect(confirmedMode, LooperMode.song);

      await tester.tap(find.byKey(const Key('loop_mode_panel_fix')));
      await tester.pumpAndSettle();
      verify(() => repository.clearLooperModeBlock(LooperMode.free)).called(1);
      expect(confirmedMode, LooperMode.free);
      states.add(inMode(lengths, LooperMode.free));
      await tester.pumpAndSettle();
      expect(
        find.text(l10n.loopModeSwitchedQueued('TRACK 3', 'Free')),
        findsOneWidget,
      );
    });

    testWidgets('playing loops ask before the switch in the panel, with no '
        'dialog', (tester) async {
      blocked(
        LooperMode.multi,
        const LooperModeBlock(LooperModeGate.playing),
        after: const LooperModeBlock(LooperModeGate.playing),
      );
      await pump(tester);
      final l10n = l10nOf(tester);
      await tester.tap(find.byKey(const Key('loop_mode_multi')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_mode_panel')), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text(l10n.modeChangeStopTitle('Multi')), findsOneWidget);
      expect(find.text(l10n.modeChangeStopBody), findsOneWidget);
      // The card is not drawn as refused: it only has to stop the loops.
      expect(find.byKey(const Key('loop_mode_multi_lock')), findsNothing);
      await tester.tap(find.byKey(const Key('loop_mode_panel_keep')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_mode_panel')), findsNothing);
      expect(confirmedMode, isNot(LooperMode.multi));

      await tester.tap(find.byKey(const Key('loop_mode_multi')));
      await tester.pumpAndSettle();
      expect(label(tester, 'loop_mode_panel_fix'), l10n.modeChangeStopConfirm);
      await tester.tap(find.byKey(const Key('loop_mode_panel_fix')));
      await tester.pumpAndSettle();
      expect(confirmedMode, LooperMode.multi);
      states.add(inMode(_rig, LooperMode.multi));
      await tester.pumpAndSettle();
      expect(find.text(l10n.loopModeSwitchedStopped('Multi')), findsOneWidget);
    });

    testWidgets('picking another card moves the panel; the open card again '
        'closes it', (tester) async {
      blocked(
        LooperMode.multi,
        const LooperModeBlock(LooperModeGate.spans, channels: [2]),
      );
      blocked(LooperMode.sync, const LooperModeBlock(LooperModeGate.capturing));
      await pump(tester, state: lengths);
      final l10n = l10nOf(tester);
      await tester.tap(find.byKey(const Key('loop_mode_multi')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_mode_sync')));
      await tester.pumpAndSettle();
      expect(find.text(l10n.loopModeCountInTitle), findsOneWidget);
      expect(find.text(l10n.loopModeLengthsTitle('Multi')), findsNothing);
      await tester.tap(find.byKey(const Key('loop_mode_sync')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_mode_panel')), findsNothing);
    });

    testWidgets('leaving the tab closes the panel and drops a held switch', (
      tester,
    ) async {
      const take = LooperModeBlock(LooperModeGate.capturing, channels: [1]);
      blocked(LooperMode.sync, take, after: take);
      await pump(tester, state: lengths);
      await tester.tap(find.byKey(const Key('loop_mode_sync')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_mode_panel_fix')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('loop_settings_tab_recording')));
      await tester.pumpAndSettle();
      when(() => repository.looperModeBlock(LooperMode.sync))
          .thenReturn(const LooperModeBlock(LooperModeGate.open));
      await tester.tap(find.byKey(const Key('loop_settings_tab_mode')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_mode_panel')), findsNothing);
      expect(confirmedMode, LooperMode.song);
    });

    testWidgets('a switch the engine rejects says so with the mode, not the '
        'length advice (SEG-158)', (tester) async {
      final failures = StreamController<EngineResult>.broadcast(sync: true);
      addTearDown(failures.close);
      when(() => repository.lengthSettingsFailures)
          .thenAnswer((_) => failures.stream);
      when(
        () => repository.setLengthSettings(
          defaultBars: any(named: 'defaultBars'),
          overrides: any(named: 'overrides'),
          mode: LooperMode.free,
          released: any(named: 'released'),
        ),
      ).thenAnswer((_) {
        failures.add(EngineResult.invalid);
        return EngineResult.invalid;
      });
      await pump(tester);
      final l10n = l10nOf(tester);
      await tester.tap(find.byKey(const Key('loop_mode_free')));
      await tester.pumpAndSettle();

      expect(confirmedMode, LooperMode.song);
      expect(said.shown.last.id, AppNoticeId.looperMode);
      expect(said.titles.last, l10n.modeChangeRefused('Free'));
      expect(find.text(l10n.loopModeSwitched('Free')), findsNothing);
      // The length advice does not come back once the mode notice passes.
      await tester.pump(const Duration(seconds: 12));
      expect(notices.state.message, isNull);
    });

    testWidgets('a take that starts after an open gate measures again and '
        'shows the capturing reason', (tester) async {
      await pump(tester);
      final l10n = l10nOf(tester);
      expect(find.text(l10n.loopModeReasonCapturing), findsNothing);

      when(() => repository.looperModeBlock(any())).thenReturn(
        const LooperModeBlock(LooperModeGate.capturing, channels: [0]),
      );
      states.add(
        LooperState(
          tracks: [
            const Track(state: TrackState.recording, lengthFrames: 96000),
            ..._rig.tracks.skip(1),
          ],
          transport: _rig.transport,
        ),
      );
      await tester.pumpAndSettle();

      // Every card but the current mode's names the take.
      expect(
        find.text(l10n.loopModeReasonCapturing),
        findsNWidgets(LooperMode.values.length - 1),
      );
    });

    testWidgets('a change the gate does not read measures nothing', (
      tester,
    ) async {
      await pump(tester);
      await tester.pumpAndSettle();
      clearInteractions(repository);

      // Only a volume and the tempo move.
      states.add(
        const LooperState(
          tracks: [
            Track(state: TrackState.playing, lengthFrames: 96000, volume: 0.5),
            Track(channel: 1, state: TrackState.playing, lengthFrames: 96000),
            Track(channel: 2),
          ],
          transport: TransportState(
            deviceRunning: true,
            tempoBpm: 90,
            tempoSource: TempoSource.manual,
            masterLengthFrames: 96000,
            looperMode: LooperMode.song,
          ),
        ),
      );
      await tester.pumpAndSettle();

      verifyNever(() => repository.looperModeBlock(any()));
    });
  });

  group('Recording', () {
    testWidgets('unknown start has no selected method or provisional Pedal', (
      tester,
    ) async {
      await pump(
        tester,
        initial: LoopSettingsTab.recording,
        loadRecordStart: false,
      );
      final l10n = l10nOf(tester);
      expect(find.text(l10n.recordStartUnavailable), findsOneWidget);
      for (final key in const [
        'loop_recording_pedal',
        'loop_recording_sound',
      ]) {
        final button = tester.widget<LoopChoiceButton>(find.byKey(Key(key)));
        expect(button.selected, isFalse);
        expect(button.enabled, isFalse);
      }
    });

    testWidgets('the choices write the record options and the note follows', (
      tester,
    ) async {
      await pump(tester, initial: LoopSettingsTab.recording);
      final l10n = l10nOf(tester);
      expect(find.text(l10n.loopRecordingNoteCountIn(1)), findsOneWidget);
      await tester.tap(find.byKey(const Key('loop_recording_sound')));
      await tester.pumpAndSettle();
      expect(tempo.state.confirmedRecordStart?.soundStart, isTrue);
      expect(tempo.state.confirmedRecordStart?.countInBars, 0);
      expect(find.text(l10n.loopRecordingNoteSound), findsOneWidget);
      await tester.tap(find.byKey(const Key('loop_recording_overdub')));
      await tester.pumpAndSettle();
      expect(options.state.recDub, isTrue);
    });

    testWidgets('a count-in names itself in the note', (tester) async {
      await pump(tester, initial: LoopSettingsTab.recording, savedCountIn: 2);
      await tester.pumpAndSettle();
      expect(
        find.text(l10nOf(tester).loopRecordingNoteCountIn(2)),
        findsOneWidget,
      );
    });

    testWidgets('recovery keeps the last Sound selection but blocks edits', (
      tester,
    ) async {
      await pump(tester, initial: LoopSettingsTab.recording);
      await tester.tap(find.byKey(const Key('loop_recording_sound')));
      await tester.pumpAndSettle();
      expect(tempo.state.confirmedRecordStart?.soundStart, isTrue);

      recordStartRecovery = true;
      states.add(currentRig);
      await tester.pumpAndSettle();
      expect(tempo.state.recordStartSnapshot, isNull);
      final sound = tester.widget<LoopChoiceButton>(
        find.byKey(const Key('loop_recording_sound')),
      );
      expect(sound.selected, isTrue);
      expect(sound.enabled, isFalse);
      expect(find.text(l10nOf(tester).recordStartUnavailable), findsOneWidget);
    });

    testWidgets('a capture locks the rows behind the banner', (tester) async {
      await pump(
        tester,
        state: const LooperState(
          tracks: [Track(state: TrackState.recording, lengthFrames: 10)],
        ),
        initial: LoopSettingsTab.recording,
      );
      expect(find.byKey(const Key('loop_lock_banner')), findsOneWidget);
      await tester.tap(find.byKey(const Key('loop_recording_sound')));
      await tester.pumpAndSettle();
      expect(tempo.state.confirmedRecordStart?.soundStart, isFalse);
    });
  });

  group('Tempo & click', () {
    testWidgets('a capture hides the Count-in Sound note with the row', (
      tester,
    ) async {
      await pump(tester, initial: LoopSettingsTab.tempo);
      await tempo.setSoundStart(enabled: true);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_count_in_sound_note')), findsOneWidget);
      states.add(
        const LooperState(
          tracks: [Track(state: TrackState.recording, lengthFrames: 10)],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_count_in_sound_note')), findsNothing);
    });

    testWidgets('Count-in says a count-in switches a Sound start to Pedal '
        '(#1659)', (tester) async {
      await pump(tester, initial: LoopSettingsTab.tempo);
      final note = find.byKey(const Key('loop_count_in_sound_note'));
      expect(note, findsNothing);
      await tempo.setSoundStart(enabled: true);
      await tester.pumpAndSettle();
      expect(
        find.text(l10nOf(tester).loopTempoCountInSoundNote),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('loop_count_in_2')));
      await tester.pumpAndSettle();
      expect(tempo.state.confirmedRecordStart?.soundStart, isFalse);
      expect(tempo.state.confirmedRecordStart?.countInBars, 2);
      expect(note, findsNothing);
    });

    testWidgets('click, count-in and tap reach the tempo cubit', (
      tester,
    ) async {
      await pump(tester, initial: LoopSettingsTab.tempo);
      expect(find.byKey(const Key('loop_tempo_readout')), findsOneWidget);
      expect(tempo.state.clickModeSnapshot?.mode, ClickMode.recFirst);
      await tester.tap(find.byKey(const Key('loop_click_playRec')));
      await tester.pumpAndSettle();
      expect(tempo.state.clickMode, ClickMode.playRec);
      await tester.tap(find.byKey(const Key('loop_count_in_2')));
      await tester.pumpAndSettle();
      expect(tempo.state.countInBars, 2);
      await tester.tap(find.byKey(const Key('loop_tempo_tap')));
      verify(repository.tapTempo).called(1);
    });

    Color beatColor(WidgetTester tester, int beat) {
      final box = tester.widget<Container>(find.byKey(Key('loop_beat_$beat')));
      return (box.decoration! as BoxDecoration).color!;
    }

    testWidgets('the beat strip lights the beat while a track plays', (
      tester,
    ) async {
      await pump(
        tester,
        initial: LoopSettingsTab.tempo,
        state: LooperState(
          tracks: _rig.tracks,
          transport: const TransportState(
            deviceRunning: true,
            tempoBpm: 120,
            tempoSource: TempoSource.manual,
            masterLengthFrames: 96000,
            currentBeat: 2,
          ),
        ),
      );
      expect(beatColor(tester, 2), SurfaceTheme.dark.accent);
    });

    testWidgets('a stopped loop on an open device lights no beat (#1356)', (
      tester,
    ) async {
      // The appliance keeps the device open, and a stopped loop parks the
      // engine's beat at the downbeat: neither means the music is moving.
      await pump(
        tester,
        initial: LoopSettingsTab.tempo,
        state: const LooperState(
          tracks: [
            Track(state: TrackState.stopped, lengthFrames: 96000),
            Track(channel: 1, state: TrackState.stopped, lengthFrames: 96000),
            Track(channel: 2),
          ],
          transport: TransportState(
            deviceRunning: true,
            tempoBpm: 120,
            tempoSource: TempoSource.manual,
            masterLengthFrames: 96000,
          ),
        ),
      );
      for (var beat = 0; beat < 4; beat++) {
        expect(beatColor(tester, beat), SurfaceTheme.dark.control);
      }
    });

    testWidgets('unknown count-in has no provisional bar selected', (
      tester,
    ) async {
      await pump(
        tester,
        initial: LoopSettingsTab.tempo,
        loadRecordStart: false,
      );
      expect(tempo.state.confirmedRecordStart, isNull);
      for (final bars in const [0, 1, 2, 4]) {
        final choice = tester.widget<LoopChoiceButton>(
          find.byKey(Key('loop_count_in_$bars')),
        );
        expect(choice.selected, isFalse);
        expect(choice.enabled, isFalse);
      }
      expect(
        find.byKey(const Key('loop_count_in_disabled_reason')),
        findsOneWidget,
      );
    });

    testWidgets('recovery retains but disables Count-in 2', (tester) async {
      await pump(tester, initial: LoopSettingsTab.tempo, savedCountIn: 2);
      expect(tempo.state.confirmedRecordStart?.countInBars, 2);
      // A pending receipt alone no longer disables the choice: a write waits
      // for it. Only an owed pair does.
      for (final recovering in const [true]) {
        recordStartSettled = recovering;
        recordStartRecovery = recovering;
        states.add(currentRig);
        await tester.pumpAndSettle();
        expect(tempo.state.recordStartSnapshot, isNull);
        final selected = tester.widget<LoopChoiceButton>(
          find.byKey(const Key('loop_count_in_2')),
        );
        expect(selected.selected, isTrue);
        expect(selected.enabled, isFalse);
        clearInteractions(repository);
        await tester.tap(find.byKey(const Key('loop_count_in_4')));
        await tester.pumpAndSettle();
        verifyNever(
          () => repository.setRecordStartSettings(
            countInBars: any(named: 'countInBars'),
            soundStart: any(named: 'soundStart'),
            editKind: any(named: 'editKind'),
            releasedSettings: any(named: 'releasedSettings'),
          ),
        );
      }
      await tester.tap(find.byKey(const Key('loop_settings_tab_mode')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_settings_tab_tempo')));
      await tester.pumpAndSettle();
      final reopened = tester.widget<LoopChoiceButton>(
        find.byKey(const Key('loop_count_in_2')),
      );
      expect(reopened.selected, isTrue);
      expect(reopened.enabled, isFalse);
    });

    testWidgets('capture retains and locks Count-in without a write', (
      tester,
    ) async {
      await pump(tester, initial: LoopSettingsTab.tempo, savedCountIn: 2);
      states.add(
        const LooperState(tracks: [Track(state: TrackState.recording)]),
      );
      await tester.pumpAndSettle();
      expect(tempo.state.recordStartSnapshot?.captureLocked, isTrue);
      final selected = tester.widget<LoopChoiceButton>(
        find.byKey(const Key('loop_count_in_2')),
      );
      expect(selected.selected, isTrue);
      expect(selected.enabled, isFalse);
      clearInteractions(repository);
      await tester.tap(find.byKey(const Key('loop_count_in_4')));
      await tester.pumpAndSettle();
      verifyNever(
        () => repository.setRecordStartSettings(
          countInBars: any(named: 'countInBars'),
          soundStart: any(named: 'soundStart'),
          editKind: any(named: 'editKind'),
          releasedSettings: any(named: 'releasedSettings'),
        ),
      );
    });

    testWidgets('explicit Off is ready; capture retains and locks the choice', (
      tester,
    ) async {
      await pump(
        tester,
        initial: LoopSettingsTab.tempo,
        savedClickMode: ClickMode.off,
      );
      expect(tempo.state.clickModeSnapshot?.mode, ClickMode.off);
      expect(
        tester
            .widget<LoopChoiceButton>(find.byKey(const Key('loop_click_off')))
            .selected,
        isTrue,
      );
      states.add(
        const LooperState(tracks: [Track(state: TrackState.recording)]),
      );
      await tester.pumpAndSettle();
      expect(tempo.state.clickModeSnapshot?.captureLocked, isTrue);
      expect(
        tester
            .widget<LoopChoiceButton>(find.byKey(const Key('loop_click_off')))
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<LoopChoiceButton>(
              find.byKey(const Key('loop_click_playRec')),
            )
            .enabled,
        isFalse,
      );
      expect(
        find.byKey(const Key('loop_click_disabled_reason')),
        findsOneWidget,
      );
    });

    testWidgets('unconfirmed owner displays no provisional First selection', (
      tester,
    ) async {
      when(() => repository.setClickMode(any()))
          .thenReturn(EngineResult.notReady);
      await pump(tester, initial: LoopSettingsTab.tempo);
      expect(tempo.state.clickModeSnapshot, isNull);
      expect(
        tester
            .widget<LoopChoiceButton>(
              find.byKey(const Key('loop_click_recFirst')),
            )
            .selected,
        isFalse,
      );
      expect(
        tester
            .widget<LoopChoiceButton>(
              find.byKey(const Key('loop_click_recFirst')),
            )
            .enabled,
        isFalse,
      );
      expect(find.text('Hear click is unavailable.'), findsOneWidget);
    });

    testWidgets('recovery dims the last confirmed Hear click choice', (
      tester,
    ) async {
      await pump(
        tester,
        initial: LoopSettingsTab.tempo,
        savedClickMode: ClickMode.recFirst,
      );
      expect(tempo.state.clickModeSnapshot?.mode, ClickMode.recFirst);
      when(() => repository.clickModeRecoveryRequired).thenReturn(true);
      states.add(_rig);
      await tester.pumpAndSettle();
      expect(tempo.state.clickModeReady, isFalse);
      expect(tempo.state.clickMode, ClickMode.recFirst);
      final first = tester.widget<LoopChoiceButton>(
        find.byKey(const Key('loop_click_recFirst')),
      );
      expect(first.selected, isTrue);
      expect(first.enabled, isFalse);
      expect(find.text('Hear click is unavailable.'), findsOneWidget);

      await tester.tap(find.byKey(const Key('loop_settings_tab_mode')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_settings_tab_tempo')));
      await tester.pumpAndSettle();
      final reopened = tester.widget<LoopChoiceButton>(
        find.byKey(const Key('loop_click_recFirst')),
      );
      expect(reopened.selected, isTrue);
      expect(reopened.enabled, isFalse);
    });

    group('exact tempo and Clear tempo (#1653)', () {
      Finder sheet() => find.byKey(const Key('tempo_entry_sheet'));

      Future<void> type(WidgetTester tester, String keys) async {
        for (final key in keys.split('')) {
          await tester.tap(
            find.descendant(of: sheet(), matching: find.text(key)),
          );
          await tester.pump();
        }
      }

      Future<void> openKeypad(WidgetTester tester) async {
        await pump(tester, initial: LoopSettingsTab.tempo);
        await tester.tap(find.byKey(const Key('loop_tempo_entry')));
        await tester.pumpAndSettle();
        expect(sheet(), findsOneWidget);
      }

      Future<void> set(WidgetTester tester) async {
        await tester.tap(
          find.descendant(
            of: sheet(),
            matching: find.text(l10nOf(tester).loopTempoEntrySet),
          ),
        );
        await tester.pumpAndSettle();
      }

      testWidgets('the keypad sets the exact tempo', (tester) async {
        await openKeypad(tester);
        // A third decimal and a fourth whole digit are not typed.
        await type(tester, '128.475');
        expect(
          tester.widget<AppText>(find.byKey(const Key('tempo_entry_field'))),
          isA<AppText>().having((text) => text.data, 'data', '128.47'),
        );
        await set(tester);
        expect(sheet(), findsNothing);
        verify(() => repository.setTempo(128.47)).called(1);
        expect(await settings.loadTempoBpm(), 128.47);
      });

      testWidgets('an out-of-range tempo is refused and the sheet stays', (
        tester,
      ) async {
        await openKeypad(tester);
        clearInteractions(repository);
        await type(tester, '350');
        await set(tester);
        expect(sheet(), findsOneWidget);
        expect(find.byKey(const Key('tempo_entry_error')), findsOneWidget);
        await tester.tap(
          find.descendant(
            of: sheet(),
            matching: find.byIcon(Icons.backspace_outlined),
          ),
        );
        await tester.pump();
        expect(find.byKey(const Key('tempo_entry_error')), findsNothing);
        await tester.tap(
          find.descendant(
            of: sheet(),
            matching: find.byIcon(Icons.backspace_outlined),
          ),
        );
        await tester.pump();
        await set(tester); // 3 BPM
        expect(find.byKey(const Key('tempo_entry_error')), findsOneWidget);
        await tester.tap(find.byKey(const Key('tempo_entry_cancel')));
        await tester.pumpAndSettle();
        expect(sheet(), findsNothing);
        verifyNever(() => repository.setTempo(any()));
      });

      testWidgets('Clear tempo returns the rig to no tempo', (tester) async {
        when(repository.clearTempo).thenReturn(EngineResult.ok);
        await pump(tester, initial: LoopSettingsTab.tempo);
        await settings.saveTempoBpm(120);
        await tester.tap(find.byKey(const Key('loop_tempo_clear')));
        await tester.pumpAndSettle();
        verify(repository.clearTempo).called(1);
        expect(await settings.loadTempoBpm(), 0);
        expect(
          said.titles,
          isNot(contains(l10nOf(tester).loopTempoClearRefused)),
        );

        // The engine publishes no tempo: the readout says so, and there is
        // nothing left to clear.
        states.add(
          const LooperState(
            tracks: [Track(), Track(channel: 1), Track(channel: 2)],
            transport: TransportState(
              deviceRunning: true,
              looperMode: LooperMode.song,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(l10nOf(tester).loopTempoUnset), findsOneWidget);
        expect(
          tester
              .widget<LoopOutlinedButton>(
                find.byKey(const Key('loop_tempo_clear')),
              )
              .onTap,
          isNull,
        );
      });

      testWidgets('÷2 and ×2 read a derived loop as half or twice its bars '
          '(#1936)', (tester) async {
        when(() => repository.scaleLoopBars(double: any(named: 'double')))
            .thenReturn(EngineResult.ok);
        await pump(tester, initial: LoopSettingsTab.tempo);
        // A set tempo: neither applies.
        expect(
          tester
              .widget<LoopOutlinedButton>(
                find.descendant(
                  of: find.byKey(const Key('loop_tempo_halve')),
                  matching: find.byType(LoopOutlinedButton),
                ),
              )
              .onTap,
          isNull,
        );

        states.add(
          const LooperState(
            recordedTempoBpm: 120,
            tracks: [
              Track(state: TrackState.playing, lengthFrames: 96000),
              Track(channel: 1),
              Track(channel: 2),
            ],
            transport: TransportState(
              deviceRunning: true,
              masterLengthFrames: 96000,
              tempoBpm: 120,
              tempoSource: TempoSource.derived,
              loopBars: 4,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('loop_tempo_halve')));
        await tester.tap(find.byKey(const Key('loop_tempo_double')));
        await tester.pumpAndSettle();
        verify(() => repository.scaleLoopBars(double: false)).called(1);
        verify(() => repository.scaleLoopBars(double: true)).called(1);
      });

      testWidgets('a locked tempo refuses Clear with a notice', (tester) async {
        when(repository.clearTempo).thenReturn(EngineResult.notReady);
        await pump(tester, initial: LoopSettingsTab.tempo);
        await settings.saveTempoBpm(120);
        await tester.tap(find.byKey(const Key('loop_tempo_clear')));
        await tester.pumpAndSettle();
        verify(repository.clearTempo).called(1);
        expect(said.titles, contains(l10nOf(tester).loopTempoClearRefused));
        expect(await settings.loadTempoBpm(), 120);
        expect(find.text('120.00'), findsOneWidget);
      });
    });

    testWidgets('the signature button opens the grid and a pick returns', (
      tester,
    ) async {
      await pump(tester, initial: LoopSettingsTab.tempo);
      await tester.tap(find.byKey(const Key('loop_tempo_signature')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('loop_settings_page_signature')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('loop_signature_7_8')));
      await tester.pumpAndSettle();
      expect(tempo.state.tsNum, 7);
      expect(tempo.state.tsDen, 8);
      expect(find.byKey(const Key('loop_settings_page_tempo')), findsOneWidget);
    });
  });

  group('Length & quantize', () {
    testWidgets('a 30-second loop can shorten refused 4 bars to 3', (
      tester,
    ) async {
      final failures = StreamController<EngineResult>.broadcast();
      addTearDown(failures.close);
      when(() => repository.lengthSettingsFailures)
          .thenAnswer((_) => failures.stream);
      when(() => repository.setDefaultLengthPreset(any())).thenAnswer((call) {
        final bars = call.positionalArguments.single as int;
        // Four 4/4 bars at 30 BPM need 32 seconds; three need 24.
        if (bars * 8 > 30) {
          failures.add(EngineResult.invalid);
          return EngineResult.invalid;
        }
        confirmedLength = bars;
        return EngineResult.ok;
      });
      await pump(tester, initial: LoopSettingsTab.recording);

      await tester.tap(find.byKey(const Key('loop_length_bars')));
      await tester.pumpAndSettle();
      expect(options.state.defaultLengthBars, 0);
      expect(find.text('4'), findsOneWidget);
      await tester.tap(find.byKey(const Key('loop_stepper_minus')));
      await tester.pumpAndSettle();

      expect(options.state.defaultLengthBars, 3);
      expect(await settings.loadDefaultLengthPreset(), 3);
      expect(
        tester
            .widget<AppText>(find.byKey(const Key('loop_stepper_value')))
            .data,
        '3',
      );
      expect(find.textContaining('Not applied.'), findsNothing);
    });

    testWidgets('repeated refusals advance from the last candidate', (
      tester,
    ) async {
      final failures = StreamController<EngineResult>.broadcast();
      addTearDown(failures.close);
      when(() => repository.lengthSettingsFailures)
          .thenAnswer((_) => failures.stream);
      var capacityBars = 8;
      when(() => repository.setDefaultLengthPreset(any())).thenAnswer((call) {
        final bars = call.positionalArguments.single as int;
        if (bars > capacityBars) {
          failures.add(EngineResult.invalid);
          return EngineResult.invalid;
        }
        confirmedLength = bars;
        return EngineResult.ok;
      });
      await pump(tester, initial: LoopSettingsTab.recording);
      await options.setDefaultLengthBars(8);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_length_auto')));
      await tester.pumpAndSettle();
      capacityBars = 6;

      await tester.tap(find.byKey(const Key('loop_length_bars')));
      await tester.pumpAndSettle();
      expect(find.text('8'), findsOneWidget);
      await tester.tap(find.byKey(const Key('loop_stepper_minus')));
      await tester.pumpAndSettle();
      expect(find.text('7'), findsOneWidget);
      expect(options.state.defaultLengthBars, 0);
      await tester.tap(find.byKey(const Key('loop_stepper_minus')));
      await tester.pumpAndSettle();
      expect(options.state.defaultLengthBars, 6);
      expect(await settings.loadDefaultLengthPreset(), 6);
      expect(find.text('6'), findsOneWidget);
    });

    testWidgets('a refused step keeps an existing confirmed Bars choice', (
      tester,
    ) async {
      final failures = StreamController<EngineResult>.broadcast();
      addTearDown(failures.close);
      when(() => repository.lengthSettingsFailures)
          .thenAnswer((_) => failures.stream);
      when(() => repository.setDefaultLengthPreset(any())).thenAnswer((call) {
        final bars = call.positionalArguments.single as int;
        if (bars > 3) {
          failures.add(EngineResult.invalid);
          return EngineResult.invalid;
        }
        confirmedLength = bars;
        return EngineResult.ok;
      });
      await pump(tester, initial: LoopSettingsTab.recording);
      await options.setDefaultLengthBars(3);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('loop_stepper_plus')));
      await tester.pumpAndSettle();
      expect(find.text('4'), findsOneWidget);
      expect(options.state.defaultLengthBars, 3);
      expect(await settings.loadDefaultLengthPreset(), 3);
      expect(
        find.text(l10nOf(tester).loopLengthNotApplied('3 bars')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<LoopChoiceButton>(find.byKey(const Key('loop_length_bars')))
            .selected,
        isTrue,
      );
    });

    testWidgets('late refusal keeps the count and a tab switch discards it', (
      tester,
    ) async {
      final failures = StreamController<EngineResult>.broadcast();
      addTearDown(failures.close);
      when(() => repository.lengthSettingsFailures)
          .thenAnswer((_) => failures.stream);
      when(() => repository.setDefaultLengthPreset(any()))
          .thenReturn(EngineResult.invalid);
      await pump(tester, initial: LoopSettingsTab.recording);

      await tester.tap(find.byKey(const Key('loop_length_bars')));
      await tester.pump();
      expect(find.byKey(const Key('loop_stepper_value')), findsOneWidget);
      failures.add(EngineResult.invalid);
      await tester.pumpAndSettle();
      expect(
        find.text(l10nOf(tester).loopLengthNotApplied('Auto')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('loop_settings_tab_playback')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_settings_tab_recording')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_stepper_value')), findsNothing);
      expect(options.state.defaultLengthBars, 0);
    });

    testWidgets('a keyboard draft over a refused count cancels and commits', (
      tester,
    ) async {
      final failures = StreamController<EngineResult>.broadcast();
      addTearDown(failures.close);
      when(() => repository.lengthSettingsFailures)
          .thenAnswer((_) => failures.stream);
      when(() => repository.setDefaultLengthPreset(any())).thenAnswer((call) {
        final bars = call.positionalArguments.single as int;
        if (bars > 3) {
          failures.add(EngineResult.invalid);
          return EngineResult.invalid;
        }
        confirmedLength = bars;
        return EngineResult.ok;
      });
      await pump(tester, initial: LoopSettingsTab.recording);
      await tester.tap(find.byKey(const Key('loop_length_bars')));
      await tester.pumpAndSettle();
      final count = find.byKey(const Key('loop_stepper_value'));
      Focus.of(tester.element(count)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(tester.widget<AppText>(count).data, '3');
      await tester.tap(find.byKey(const Key('loop_settings_back')));
      await tester.pumpAndSettle();
      expect(tester.widget<AppText>(count).data, '4');
      expect(options.state.defaultLengthBars, 0);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(options.state.defaultLengthBars, 3);
      expect(tester.widget<AppText>(count).data, '3');
    });

    testWidgets('switching scope and starting capture discard a candidate', (
      tester,
    ) async {
      final failures = StreamController<EngineResult>.broadcast();
      addTearDown(failures.close);
      when(() => repository.lengthSettingsFailures)
          .thenAnswer((_) => failures.stream);
      when(() => repository.setDefaultLengthPreset(any())).thenAnswer((_) {
        failures.add(EngineResult.invalid);
        return EngineResult.invalid;
      });
      await pump(tester, initial: LoopSettingsTab.recording);
      await tester.tap(find.byKey(const Key('loop_length_bars')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_stepper_value')), findsNothing);
      await tester.tap(find.byKey(const Key('loop_scope_defaults')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_stepper_value')), findsNothing);

      await tester.tap(find.byKey(const Key('loop_length_bars')));
      await tester.pumpAndSettle();
      states.add(
        const LooperState(
          tracks: [Track(state: TrackState.recording)],
          transport: TransportState(looperMode: LooperMode.song),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_stepper_value')), findsNothing);
      expect(find.byKey(const Key('loop_lock_banner')), findsOneWidget);
    });

    testWidgets('a replacement session discards the previous candidate', (
      tester,
    ) async {
      final failures = StreamController<EngineResult>.broadcast();
      addTearDown(failures.close);
      when(() => repository.lengthSettingsFailures)
          .thenAnswer((_) => failures.stream);
      when(() => repository.setDefaultLengthPreset(any())).thenAnswer((_) {
        failures.add(EngineResult.invalid);
        return EngineResult.invalid;
      });
      await pump(tester, initial: LoopSettingsTab.recording);
      await tester.tap(find.byKey(const Key('loop_length_bars')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_stepper_value')), findsOneWidget);

      sessionRevision++;
      rigReplaced.add(null);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_stepper_value')), findsNothing);
      expect(options.state.defaultLengthBars, 0);
    });

    testWidgets('capture and same-value session replacement cancel bar edits', (
      tester,
    ) async {
      const positive = LooperState(
        tracks: [Track()],
        transport: TransportState(
          looperMode: LooperMode.song,
          defaultLengthPresetBars: 3,
        ),
      );
      await pump(tester, initial: LoopSettingsTab.recording);
      await options.setDefaultLengthBars(3);
      await tester.pumpAndSettle();
      final count = find.byKey(const Key('loop_stepper_value'));
      Focus.of(tester.element(count)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(tester.widget<AppText>(count).data, '4');

      states.add(
        const LooperState(
          tracks: [Track(state: TrackState.recording)],
          transport: TransportState(
            looperMode: LooperMode.song,
            defaultLengthPresetBars: 3,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<AppText>(count).data, '3');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      verifyNever(() => repository.setDefaultLengthPreset(4));

      states.add(positive);
      await tester.pumpAndSettle();
      Focus.of(tester.element(count)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(tester.widget<AppText>(count).data, '4');

      sessionRevision++;
      rigReplaced.add(null);
      await tester.pumpAndSettle();
      expect(tester.widget<AppText>(count).data, '3');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      verifyNever(() => repository.setDefaultLengthPreset(4));
      expect(options.state.defaultLengthBars, 3);
    });

    testWidgets('Auto remembers Bars separately for defaults and tracks', (
      tester,
    ) async {
      const song = LooperState(
        tracks: [
          Track(),
          Track(channel: 1, lengthPresetOverride: 4),
          Track(channel: 2, lengthPresetOverride: 6),
        ],
        transport: TransportState(looperMode: LooperMode.song),
      );
      await pump(tester, state: song, initial: LoopSettingsTab.recording);
      await options.setDefaultLengthBars(8);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_length_auto')));
      await tester.pumpAndSettle();
      expect(options.state.defaultLengthBars, 0);

      await tester.tap(find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      expect(find.text('4'), findsOneWidget);
      await tester.tap(find.byKey(const Key('loop_length_auto')));
      states.add(
        const LooperState(
          tracks: [
            Track(),
            Track(channel: 1, lengthPresetOverride: 0),
            Track(channel: 2, lengthPresetOverride: 6),
          ],
          transport: TransportState(looperMode: LooperMode.song),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_scope_track_2')));
      await tester.pumpAndSettle();
      expect(find.text('6'), findsOneWidget);

      await tester.tap(find.byKey(const Key('loop_scope_defaults')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_length_bars')));
      await tester.pumpAndSettle();
      expect(options.state.defaultLengthBars, 8);

      await tester.tap(find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_length_bars')));
      await tester.pumpAndSettle();
      expect(options.state.trackLengthPresetOverrides[1], 4);
      expect(await settings.loadTrackLengthPreset(1), 4);
      await tester.tap(find.byKey(const Key('loop_scope_track_2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_length_auto')));
      states.add(
        const LooperState(
          tracks: [
            Track(),
            Track(channel: 1, lengthPresetOverride: 0),
            Track(channel: 2, lengthPresetOverride: 0),
          ],
          transport: TransportState(looperMode: LooperMode.song),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_length_bars')));
      await tester.pumpAndSettle();
      expect(options.state.trackLengthPresetOverrides[2], 6);
      expect(await settings.loadTrackLengthPreset(2), 6);
    });

    testWidgets('bar draft cancels on Back and commits on Enter', (
      tester,
    ) async {
      await pump(tester, initial: LoopSettingsTab.recording);
      await options.setDefaultLengthBars(4);
      await tester.pumpAndSettle();
      final count = find.byKey(const Key('loop_stepper_value'));
      Focus.of(tester.element(count)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(find.text('5'), findsOneWidget);
      expect(options.state.defaultLengthBars, 4);

      await tester.tap(find.byKey(const Key('loop_settings_back')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('loop_settings_page_recording')),
        findsOneWidget,
      );
      expect(find.text('4'), findsOneWidget);
      expect(options.state.defaultLengthBars, 4);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(options.state.defaultLengthBars, 5);
    });

    testWidgets('defaults write the cubits; a track writes overrides', (
      tester,
    ) async {
      await pump(tester, initial: LoopSettingsTab.recording);
      await tester.tap(find.byKey(const Key('loop_timing_quarter')));
      await tester.pumpAndSettle();
      expect(timing.state.defaultTiming, RecordTiming.quarter);
      expect(timing.state.recordTimingReady, isTrue);
      await tester.tap(find.byKey(const Key('loop_length_bars')));
      await tester.pumpAndSettle();
      expect(options.state.defaultLengthBars, 4);

      await tester.tap(find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_timing_bar')));
      await tester.pumpAndSettle();
      // The page writes the track through the Record timing owner.
      expect(confirmedTrackTiming[1], RecordTiming.bar);
      expect(
        (await settings.readRecordTimingCheckpoint()).trackOverrides[1],
        RecordTiming.bar.code,
      );
      await tester.tap(find.byKey(const Key('loop_length_auto')));
      await tester.pumpAndSettle();
      expect(options.state.trackLengthPresetOverrides[1], 0);
      expect(await settings.loadTrackLengthPreset(1), 0);
    });

    testWidgets('the stepper moves a fixed default length', (tester) async {
      await pump(tester, initial: LoopSettingsTab.recording);
      await options.setDefaultLengthBars(4);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_stepper_value')), findsOneWidget);
      await tester.tap(find.byKey(const Key('loop_stepper_plus')));
      await tester.pumpAndSettle();
      expect(options.state.defaultLengthBars, 5);
      await tester.tap(find.byKey(const Key('loop_stepper_minus')));
      await tester.pumpAndSettle();
      expect(options.state.defaultLengthBars, 4);
    });

    testWidgets('a custom field shows its tag and Use default clears it', (
      tester,
    ) async {
      const state = LooperState(
        tracks: [
          Track(state: TrackState.playing, lengthFrames: 96000),
          Track(
            channel: 1,
            state: TrackState.playing,
            lengthFrames: 96000,
            lengthPresetOverride: 8,
            recordTimingOverride: RecordTiming.half,
          ),
        ],
        transport: TransportState(looperMode: LooperMode.song),
      );
      await pump(tester, state: state, initial: LoopSettingsTab.recording);
      final l10n = l10nOf(tester);
      await tester.tap(find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      expect(find.text(l10n.loopOriginCustom), findsNWidgets(2));
      expect(find.byKey(const Key('loop_stepper_value')), findsOneWidget);
      await tester.tap(find.byKey(const Key('loop_length_use_default')));
      await tester.pumpAndSettle();
      expect(options.state.trackLengthPresetOverrides.containsKey(1), isFalse);
      expect(await settings.loadTrackLengthPreset(1), isNull);
      await tester.tap(find.byKey(const Key('loop_timing_use_default')));
      await tester.pumpAndSettle();
      expect(confirmedTrackTiming.containsKey(1), isFalse);
    });

    testWidgets('in Multi a track shares the default length', (tester) async {
      const state = LooperState(
        tracks: [Track(state: TrackState.playing, lengthFrames: 96000)],
      );
      await pump(tester, state: state, initial: LoopSettingsTab.recording);
      await options.setDefaultLengthBars(4);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_scope_track_0')));
      await tester.pumpAndSettle();
      expect(find.text(l10nOf(tester).loopSharedInMulti), findsOneWidget);
      expect(find.byKey(const Key('loop_length_use_default')), findsNothing);
      await tester.tap(find.byKey(const Key('loop_length_auto')));
      await tester.pumpAndSettle();
      expect(confirmedTrackLengths, isEmpty);
    });

    testWidgets('a capture locks the page', (tester) async {
      await pump(
        tester,
        state: const LooperState(
          tracks: [Track(state: TrackState.recording, lengthFrames: 10)],
        ),
        initial: LoopSettingsTab.recording,
      );
      expect(find.byKey(const Key('loop_lock_banner')), findsOneWidget);
      await tester.tap(find.byKey(const Key('loop_timing_quarter')));
      await tester.pumpAndSettle();
      expect(timing.state.defaultTiming, RecordTiming.immediately);
    });

    testWidgets('Recording offers no later-tracks length (SEG-200)', (
      tester,
    ) async {
      await pump(tester, initial: LoopSettingsTab.recording);
      expect(find.byKey(const Key('loop_default_multiple')), findsNothing);
      await tester.tap(find.byKey(const Key('loop_scope_track_0')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_default_multiple')), findsNothing);
    });
  });

  // The centre of the drawn heading and, when shown, its origin tag.
  double labelCentre(WidgetTester tester, String title) {
    final label = find.ancestor(
      of: find.text(title),
      matching: find.byType(LoopFieldLabel),
    );
    final texts = find
        .descendant(of: label, matching: find.byType(AppText))
        .evaluate()
        .map((e) => tester.getRect(find.byWidget(e.widget)));
    final top = texts.map((r) => r.top).reduce(math.min);
    final bottom = texts.map((r) => r.bottom).reduce(math.max);
    return (top + bottom) / 2;
  }

  group('Playback & overdub', () {
    testWidgets('each label is centred on its control (#1590 LOOP-1)', (
      tester,
    ) async {
      await pump(
        tester,
        state: const LooperState(
          tracks: [
            Track(),
            Track(channel: 1, oneShotOverride: false, overdubDecayOverride: 0),
          ],
        ),
        initial: LoopSettingsTab.playback,
      );
      final l10n = l10nOf(tester);
      void expectCentred() {
        expect(
          labelCentre(tester, l10n.loopPlaybackLabel),
          moreOrLessEquals(
            tester.getCenter(find.byKey(const Key('loop_playback_loop'))).dy,
          ),
        );
        expect(
          labelCentre(tester, l10n.loopDecayLabel),
          moreOrLessEquals(
            tester.getCenter(find.byKey(const Key('loop_decay_slider'))).dy,
          ),
        );
      }

      // Defaults: the heading alone.
      expectCentred();
      // A track with overrides: the heading and its Custom tag, centred as
      // one block.
      await tester.tap(find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      expect(find.text(l10n.loopOriginCustom), findsNWidgets(2));
      expectCentred();
    });

    testWidgets('matching explicit overrides remain Custom per field', (
      tester,
    ) async {
      await pump(
        tester,
        state: const LooperState(
          tracks: [
            Track(),
            Track(channel: 1, oneShotOverride: false, overdubDecayOverride: 0),
          ],
        ),
        initial: LoopSettingsTab.playback,
      );
      await tester.tap(find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      expect(find.text(l10nOf(tester).loopOriginCustom), findsNWidgets(2));
      await tester.tap(find.byKey(const Key('loop_decay_use_default')));
      await tester.pumpAndSettle();
      // The page writes the track through the Decay owner, not a Bloc event.
      verify(() => repository.setTrackOverdubDecay(channel: 1, percent: null))
          .called(1);
      expect(store.values.containsKey('track_overdub_decay.1'), isFalse);
    });

    testWidgets('decay draft cancels on Back and double tap resets', (
      tester,
    ) async {
      await pump(tester, initial: LoopSettingsTab.playback);
      final slider = find.byKey(const Key('loop_decay_slider'));
      final gesture = find.descendant(
        of: slider,
        matching: find.byType(GestureDetector),
      );
      Focus.of(tester.element(gesture.first)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(playback.state.overdubDecay, 0);
      expect(find.text(l10nOf(tester).loopDecayPercent(1)), findsOneWidget);

      await tester.tap(find.byKey(const Key('loop_settings_back')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('loop_settings_page_playback')),
        findsOneWidget,
      );
      expect(playback.state.overdubDecay, 0);

      await playback.setOverdubDecay(40);
      await tester.pumpAndSettle();
      final box = tester.getRect(slider);
      final at = Offset(box.left + box.width / 2, box.center.dy);
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tapAt(at);
      await tester.pumpAndSettle();
      expect(playback.state.overdubDecay, 0);
    });

    testWidgets('changing track discards an unfinished decay edit', (
      tester,
    ) async {
      await pump(tester, initial: LoopSettingsTab.playback);
      final slider = find.byKey(const Key('loop_decay_slider'));
      final gesture = find.descendant(
        of: slider,
        matching: find.byType(GestureDetector),
      );
      Focus.of(tester.element(gesture.first)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.tap(find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      expect(playback.state.overdubDecay, 0);
      verifyNever(
        () => repository.setTrackOverdubDecay(
          channel: any(named: 'channel'),
          percent: any(named: 'percent'),
        ),
      );
    });

    testWidgets('capture transition discards an unfinished decay edit', (
      tester,
    ) async {
      await pump(tester, initial: LoopSettingsTab.playback);
      final slider = find.byKey(const Key('loop_decay_slider'));
      final gesture = find.descendant(
        of: slider,
        matching: find.byType(GestureDetector),
      );
      Focus.of(tester.element(gesture.first)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      states.add(
        const LooperState(tracks: [Track(state: TrackState.recording)]),
      );
      await tester.pumpAndSettle();
      expect(playback.state.overdubDecay, 0);
      expect(decayReadout(l10nOf(tester).loopDecayOff), findsOneWidget);
    });

    testWidgets('defaults write the playback options; a track writes '
        'overrides', (tester) async {
      await pump(tester, initial: LoopSettingsTab.playback);
      final l10n = l10nOf(tester);
      expect(decayReadout(l10n.loopDecayOff), findsOneWidget);
      await tester.tap(find.byKey(const Key('loop_playback_once')));
      await tester.pumpAndSettle();
      expect(playback.state.defaultOneShot, isTrue);
      expect(find.text(l10n.loopPlaybackNoteOnce), findsOneWidget);

      await tester.tap(find.byKey(const Key('loop_scope_track_2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_playback_loop')));
      await tester.pumpAndSettle();
      // The page writes the track through the Loop/Once owner.
      expect(playback.state.trackOneShotOverrides, {2: false});
      expect(store.values['track_one_shot.2'], isFalse);
    });

    testWidgets('the decay slider writes a percent', (tester) async {
      await pump(tester, initial: LoopSettingsTab.playback);
      final slider = find.byKey(const Key('loop_decay_slider'));
      final box = tester.getRect(slider);
      await tester.tapAt(Offset(box.left + box.width / 2, box.center.dy));
      await tester.pump(const Duration(milliseconds: 400));
      expect(playback.state.overdubDecay, 50);
      expect(find.text(l10nOf(tester).loopDecayNote(50)), findsOneWidget);
    });
  });

  group('Audio & tempo (#1179)', () {
    testWidgets('each heading sits over its row, centred on its Use '
        'default (#1659)', (tester) async {
      await pump(tester, initial: LoopSettingsTab.playback);
      await tester.pumpAndSettle();
      final l10n = l10nOf(tester);
      await tester.tap(find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_audio_follow_on')));
      await tester.tap(find.byKey(const Key('loop_audio_pitch_follows')));
      await tester.pumpAndSettle();
      for (final (title, useDefault, row) in [
        (
          l10n.loopAudioFollowLabel,
          'loop_audio_follow_use_default',
          'loop_audio_follow_on',
        ),
        (
          l10n.loopAudioPitchLabel,
          'loop_audio_pitch_use_default',
          'loop_audio_pitch_follows',
        ),
      ]) {
        final button = tester.getRect(find.byKey(Key(useDefault)));
        expect(labelCentre(tester, title), moreOrLessEquals(button.center.dy));
        expect(
          button.bottom,
          lessThan(tester.getRect(find.byKey(Key(row))).top),
        );
        expect(
          button.right,
          moreOrLessEquals(tester.getRect(find.byKey(Key(row))).right),
        );
      }
    });

    testWidgets('nothing stored restores Follow on and Pitch unchanged '
        '(07/04): no tags on Defaults, the On and Unchanged notes', (
      tester,
    ) async {
      await pump(tester, initial: LoopSettingsTab.playback);
      await tester.pumpAndSettle();
      final l10n = l10nOf(tester);
      expect(playback.state.followTempo?.defaultValue, isTrue);
      expect(playback.state.pitchMode?.defaultValue, PitchMode.unchanged);
      expect(find.text(l10n.loopAudioNoteOn), findsOneWidget);
      expect(find.text(l10n.loopAudioNotePitchKept), findsOneWidget);
      expect(find.text(l10n.loopOriginDefault), findsNothing);
      expect(find.text(l10n.loopOriginCustom), findsNothing);
      expect(
        find.byKey(const Key('loop_audio_pitch_unchanged')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('loop_audio_follow_use_default')),
        findsNothing,
      );
    });

    testWidgets('Defaults Off writes the default and turns Pitch into the '
        'recorded-pitch readout; On brings the choice back', (tester) async {
      await pump(tester, initial: LoopSettingsTab.playback);
      await tester.pumpAndSettle();
      final l10n = l10nOf(tester);
      await tester.tap(find.byKey(const Key('loop_audio_follow_off')));
      await tester.pumpAndSettle();
      expect(confirmedFollow, isFalse);
      expect(store.values['looper.default_follow_tempo'], isFalse);
      expect(find.text(l10n.loopAudioNoteOff), findsOneWidget);
      expect(find.byKey(const Key('loop_audio_pitch_readout')), findsOneWidget);
      expect(find.byKey(const Key('loop_audio_pitch_unchanged')), findsNothing);
      expect(find.text(l10n.loopAudioNotePitchUnchanged), findsOneWidget);
      await tester.tap(find.byKey(const Key('loop_audio_follow_on')));
      await tester.pumpAndSettle();
      expect(confirmedFollow, isTrue);
      expect(find.byKey(const Key('loop_audio_pitch_readout')), findsNothing);
      expect(
        find.byKey(const Key('loop_audio_pitch_unchanged')),
        findsOneWidget,
      );
    });

    testWidgets('a track inherits (Default tags), takes a Custom Pitch '
        '(07/05) and Use default removes only its override', (tester) async {
      await pump(tester, initial: LoopSettingsTab.playback);
      await tester.pumpAndSettle();
      final l10n = l10nOf(tester);
      await tester.tap(find.byKey(const Key('loop_scope_track_2')));
      await tester.pumpAndSettle();
      // Loop/Once, decay, Follow tempo and Pitch.
      expect(find.text(l10n.loopOriginDefault), findsNWidgets(4));
      await tester.tap(find.byKey(const Key('loop_audio_pitch_follows')));
      await tester.pumpAndSettle();
      expect(confirmedTrackPitch, {2: PitchMode.followsSpeed});
      expect(confirmedPitch, PitchMode.unchanged);
      expect(store.values['track_pitch_follows_speed.2'], isTrue);
      expect(find.text(l10n.loopAudioNotePitchFollows), findsOneWidget);
      expect(find.text(l10n.loopOriginCustom), findsOneWidget);
      await tester.tap(find.byKey(const Key('loop_audio_pitch_use_default')));
      await tester.pumpAndSettle();
      expect(confirmedTrackPitch, isEmpty);
      expect(store.values.containsKey('track_pitch_follows_speed.2'), isFalse);
      expect(find.text(l10n.loopAudioNotePitchKept), findsOneWidget);
      expect(
        find.byKey(const Key('loop_audio_pitch_use_default')),
        findsNothing,
      );
    });

    testWidgets('a track that keeps its recorded speed (07/06): Custom Off, '
        'the readout, and Use default back to following', (tester) async {
      await pump(tester, initial: LoopSettingsTab.playback);
      await tester.pumpAndSettle();
      final l10n = l10nOf(tester);
      await tester.tap(find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_audio_follow_off')));
      await tester.pumpAndSettle();
      expect(confirmedTrackFollow, {1: false});
      expect(confirmedFollow, isTrue);
      expect(store.values['track_follow_tempo.1'], isFalse);
      expect(find.text(l10n.loopOriginCustom), findsOneWidget);
      expect(find.byKey(const Key('loop_audio_pitch_readout')), findsOneWidget);
      // Defaults still follow.
      await tester.tap(find.byKey(const Key('loop_scope_defaults')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_audio_pitch_readout')), findsNothing);
      await tester.tap(find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_audio_follow_use_default')));
      await tester.pumpAndSettle();
      expect(confirmedTrackFollow, isEmpty);
      expect(find.byKey(const Key('loop_audio_pitch_readout')), findsNothing);
    });

    testWidgets('an owed Follow vector disables the choice: a tap requests '
        'nothing', (tester) async {
      followRecovery = true;
      await pump(tester, initial: LoopSettingsTab.playback);
      await tester.pumpAndSettle();
      expect(playback.state.followTempo, isNull);
      final before = followRequests;
      await tester.tap(find.byKey(const Key('loop_audio_follow_off')));
      await tester.pumpAndSettle();
      expect(followRequests, before);
    });
  });
}
