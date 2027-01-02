import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/common/hold_to_repeat.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/application/playback_settings.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/application/track_transport_settings.dart';
import 'package:segno/looper/cubit/track_transport_cubit.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/loop_settings/loop_recording_blocks.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_page.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/looper/view/loop_settings/loop_timing_blocks.dart';
import 'package:segno/looper/view/stage_panel.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../../helpers/double_tap.dart';
import '../../../helpers/helpers.dart';
import '../../../helpers/standard_palettes.dart';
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
  late LoopQuantize confirmedQuantize;
  late Map<int, LoopQuantize> confirmedTrackQuantize;
  late bool followRecovery;
  late RecordTiming confirmedTiming;
  late GridDivision rememberedDivision;
  late Map<int, RecordTiming> confirmedTrackTiming;
  late ClickMode confirmedClickMode;
  late bool clickModeCaptureLocked;
  late int confirmedCountIn;
  late bool confirmedSoundStart;
  late bool recordStartRecovery;
  late bool recordStartSettled;

  setUpAll(() async {
    // The Setup blocks fit their help and controls in the console's type;
    // the test font's square glyphs would wrap every line.
    await loadScreenshotFonts();
    registerFallbackValue(<int>{});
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
    registerFallbackValue(LoopQuantize.off);
    registerFallbackValue(<int, LoopQuantize>{});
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
    confirmedQuantize = LoopQuantize.off;
    confirmedTrackQuantize = {};
    followRecovery = false;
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
    when(() => repository.timingTrackGate(channel: any(named: 'channel')))
        .thenReturn(LooperModeGate.open);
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
    // Quantize (SEG-306).
    when(() => repository.defaultLoopQuantize)
        .thenAnswer((_) => confirmedQuantize);
    when(() => repository.trackLoopQuantizeOverrides)
        .thenAnswer((_) => Map.unmodifiable(confirmedTrackQuantize));
    when(() => repository.loopQuantizeRecoveryRequired).thenReturn(false);
    when(() => repository.loopQuantizeFailures)
        .thenAnswer((_) => const Stream<EngineResult>.empty());
    when(() => repository.settleLoopQuantize())
        .thenAnswer((_) async => EngineResult.ok);
    when(() => repository.loopQuantizeRestartIntent).thenAnswer(
      (_) => (
        defaultValue: confirmedQuantize,
        trackOverrides: Map<int, LoopQuantize>.unmodifiable(
          confirmedTrackQuantize,
        ),
      ),
    );
    when(
      () => repository.setLoopQuantizeSettings(
        defaultValue: any(named: 'defaultValue'),
        trackOverrides: any(named: 'trackOverrides'),
      ),
    ).thenAnswer((call) {
      confirmedQuantize = call.namedArguments[#defaultValue] as LoopQuantize;
      confirmedTrackQuantize = Map.of(
        call.namedArguments[#trackOverrides] as Map<int, LoopQuantize>,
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
          when(() => repository.setTakeSnap(enabled: any(named: 'enabled')))
              .thenReturn(EngineResult.ok),
      () =>
          when(() => repository.setRhythmTracks(any()))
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
  late TrackTransportCubit transport;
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
    Locale? locale,
    TextScaler textScaler = TextScaler.noScaling,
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
    await settings.restoreLoopQuantizeCheckpoint(
      channel: null,
      code: confirmedQuantize.code,
    );
    for (final entry in confirmedTrackQuantize.entries) {
      await settings.restoreLoopQuantizeCheckpoint(
        channel: entry.key,
        code: entry.value.code,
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
    final transportOwner = TrackTransportSettings(settings: settings);
    addTearDown(() => unawaited(transportOwner.close()));
    transport = TrackTransportCubit(settings: transportOwner);
    addTearDown(() => unawaited(transport.close()));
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
            BlocProvider.value(value: transport),
            BlocProvider.value(value: timing),
            BlocProvider.value(value: tracks),
          ],
          child: MaterialApp(
            locale: locale,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: textScaler),
              child: BlocProvider.value(value: notices, child: child),
            ),
            navigatorKey: segnoNavigatorKey,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(
              fontFamily: SurfaceTheme.displayFont,
              extensions: [
                ...standardPalettes,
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

  /// Taps [finder] after scrolling it onto the screen: the page's blocks
  /// past the board are a scroll down.
  Future<void> tapIn(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder.first);
    await tester.pump();
    await tester.tap(finder);
  }

  AppLocalizations l10nOf(WidgetTester tester) =>
      AppLocalizations.of(tester.element(find.byType(LoopSettingsPage)));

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

    await tapIn(tester, find.byKey(const Key('loop_length_bars')));
    await tester.pumpAndSettle();

    expect(said.titles, contains(l10nOf(tester).loopSettingsRefused));
    expect(
      tester.widget<Text>(find.byKey(const Key('loop_stepper_value'))).data,
      l10nOf(tester).stageBarsFigure(4),
    );
    expect(
      find.text(l10nOf(tester).loopLengthNotApplied('Auto')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<SetupOption>(find.byKey(const Key('loop_length_auto')))
          .selected,
      isTrue,
    );
    expect(options.state.defaultLengthBars, 0);
    expect(await settings.loadDefaultLengthPreset(), 0);
    // Only the settle before admission: a refused admission awaits no
    // receipt.
    verify(() => repository.settleLengthSettings()).called(1);
    // The refusal's message goes by itself.
    await tester.pump(const Duration(seconds: 7));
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

    await tapIn(tester, find.byKey(const Key('loop_length_bars')));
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
    // The refusal's message goes by itself.
    await tester.pump(const Duration(seconds: 7));
  });

  for (final (locale, large) in const [
    (Locale('en'), false),
    (Locale('en'), true),
    (Locale('es'), false),
    (Locale('es'), true),
  ]) {
    testWidgets("a refused length fits a track's page with Use default "
        '$locale, large text $large', (tester) async {
      final failures = StreamController<EngineResult>.broadcast();
      addTearDown(failures.close);
      when(() => repository.lengthSettingsFailures)
          .thenAnswer((_) => failures.stream);
      when(
        () => repository.setTrackLengthPreset(
          channel: any(named: 'channel'),
          bars: any(named: 'bars'),
        ),
      ).thenAnswer((_) {
        failures.add(EngineResult.capacity);
        return EngineResult.capacity;
      });
      await pump(
        tester,
        initial: LoopSettingsTab.recording,
        state: const LooperState(
          tracks: [Track(), Track(channel: 1, lengthPresetOverride: 8)],
          transport: TransportState(looperMode: LooperMode.song),
        ),
        locale: locale,
        textScaler: large ? const SmallTextScaler() : TextScaler.noScaling,
      );
      await tapIn(tester, find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      await tapIn(tester, find.byKey(const Key('loop_stepper_plus')));
      await tester.pumpAndSettle();
      final l10n = l10nOf(tester);
      expect(
        find.text(l10n.loopLengthCapacityNotApplied(l10n.lengthPresetBars(8))),
        findsOneWidget,
      );
      expect(find.byKey(const Key('loop_length_use_default')), findsOneWidget);
      expect(tester.takeException(), isNull);
      // The refusal's message goes by itself.
      await tester.pump(const Duration(seconds: 7));
    });
  }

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
        await tapIn(tester, find.byKey(const Key('loop_scope_track_0')));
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
        await tapIn(tester, find.byKey(const Key('loop_length_use_default')));
        await tester.pumpAndSettle();
        expect(observedReceipt, isTrue);
        expect(options.state.trackLengthPresetOverrides, {0: 6});
        if (remount) {
          pageIdentity.value = UniqueKey();
          await tester.pumpAndSettle();
          await tapIn(tester, find.byKey(const Key('loop_scope_track_0')));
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
    // The refusal's message goes by itself.
    await tester.pump(const Duration(seconds: 7));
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
            ...standardPalettes,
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
            ...standardPalettes,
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
            ...standardPalettes,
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
        tester.widget<SetupMorphButton>(find.byKey(Key(key))).label;

    testWidgets('an open mode switches at once and says so; the current one '
        'is marked', (tester) async {
      await pump(tester);
      final l10n = l10nOf(tester);
      expect(find.byKey(const Key('loop_mode_song')), findsOneWidget);
      expect(find.text(l10n.setupLoopModeMulti), findsOneWidget);
      await tapIn(tester, find.byKey(const Key('loop_mode_free')));
      await tester.pumpAndSettle();
      // The page writes the mode through the Record length owner.
      expect(confirmedMode, LooperMode.free);
      expect(store.values['looper.mode'], LooperMode.free.code);
      expect(find.byKey(const Key('loop_mode_panel')), findsNothing);

      states.add(inMode(_rig, LooperMode.free));
      await tester.pumpAndSettle();
      expect(find.text(l10n.loopModeSwitched('Free')), findsOneWidget);
    });

    testWidgets('a refused card dims its picture and says why in '
        'place of its line', (tester) async {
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
        expect(
          tester
              .widgetList<Opacity>(
                find.descendant(of: card, matching: find.byType(Opacity)),
              )
              .any((opacity) => opacity.opacity < 1),
          isTrue,
        );
      }
      // A refused card says why in place of its line.
      expect(find.text(l10n.setupLoopModeMulti), findsNothing);
      expect(find.text(l10n.setupLoopModeFree), findsOneWidget);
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
        await tapIn(tester, card);
        await tester.pumpAndSettle();
        expect(find.textContaining(undo), findsOneWidget, reason: '$current');
        await tapIn(tester, find.byKey(const Key('loop_mode_panel_keep')));
        await tester.pumpAndSettle();
      }
    });

    testWidgets('the panel says playing loops will stop when one waits to '
        'start (SEG-201)', (tester) async {
      blocked(
        LooperMode.multi,
        const LooperModeBlock(LooperModeGate.spans, channels: [2]),
      );
      await pump(tester, state: lengths);
      final l10n = l10nOf(tester);
      await tapIn(tester, find.byKey(const Key('loop_mode_multi')));
      await tester.pumpAndSettle();
      expect(find.textContaining(l10n.loopModeStopsLoops), findsNothing);
      states.add(
        LooperState(
          tracks: [
            const Track(
              state: TrackState.stopped,
              wait: TrackWait.start,
              lengthFrames: 384000,
            ),
            ...lengths.tracks.skip(1),
          ],
          transport: lengths.transport,
          status: lengths.status,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining(l10n.loopModeStopsLoops), findsOneWidget);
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
      await tapIn(tester, find.byKey(const Key('loop_mode_multi')));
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

      await tapIn(tester, find.byKey(const Key('loop_mode_panel_keep')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_mode_panel')), findsNothing);
      verifyNever(() => repository.clearLooperModeBlock(any()));
      expect(confirmedMode, LooperMode.song);

      await tapIn(tester, find.byKey(const Key('loop_mode_multi')));
      await tester.pumpAndSettle();
      await tapIn(tester, find.byKey(const Key('loop_mode_panel_fix')));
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
      await tapIn(tester, find.byKey(const Key('loop_mode_sync')));
      await tester.pumpAndSettle();

      expect(find.text(l10n.loopModeRecordingTitle(1, 'TRACK 2')), findsOne);
      expect(find.text(l10n.loopModeChipRecording('TRACK 2')), findsOne);
      expect(label(tester, 'loop_mode_panel_keep'), l10n.loopModeTakeKeep);
      expect(
        label(tester, 'loop_mode_panel_fix'),
        'Stop the take and switch to Sync',
      );

      await tapIn(tester, find.byKey(const Key('loop_mode_panel_fix')));
      await tester.pump();
      verify(() => repository.clearLooperModeBlock(LooperMode.sync)).called(1);
      expect(confirmedMode, LooperMode.song);
      expect(label(tester, 'loop_mode_panel_fix'), l10n.loopModeTakeFinishing);
      // The take is ending either way: Keep now only keeps the mode.
      expect(label(tester, 'loop_mode_panel_keep'), 'Keep Song');
      expect(
        tester
            .widget<SetupMorphButton>(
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
      await tapIn(tester, find.byKey(const Key('loop_mode_sync')));
      await tester.pumpAndSettle();
      expect(find.text(l10n.loopModeCountInTitle), findsOneWidget);
      expect(
        label(tester, 'loop_mode_panel_fix'),
        'Cancel the count-in and switch to Sync',
      );
      await tapIn(tester, find.byKey(const Key('loop_mode_panel_fix')));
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
      await tapIn(tester, find.byKey(const Key('loop_mode_free')));
      await tester.pumpAndSettle();

      expect(find.text(l10n.loopModeQueuedTitle(1, 'TRACK 3')), findsOne);
      expect(find.text(l10n.loopModeChipSound('TRACK 3')), findsOne);
      expect(label(tester, 'loop_mode_panel_keep'), l10n.consoleKeepIt);
      expect(
        label(tester, 'loop_mode_panel_fix'),
        'Cancel it and switch to Free',
      );
      expect(confirmedMode, LooperMode.song);

      await tapIn(tester, find.byKey(const Key('loop_mode_panel_fix')));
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
      await tapIn(tester, find.byKey(const Key('loop_mode_multi')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_mode_panel')), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text(l10n.modeChangeStopTitle('Multi')), findsOneWidget);
      expect(find.text(l10n.modeChangeStopBody), findsOneWidget);
      // The card is not drawn as refused: it only has to stop the loops.
      expect(find.byKey(const Key('loop_mode_multi_lock')), findsNothing);
      await tapIn(tester, find.byKey(const Key('loop_mode_panel_keep')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_mode_panel')), findsNothing);
      expect(confirmedMode, isNot(LooperMode.multi));

      await tapIn(tester, find.byKey(const Key('loop_mode_multi')));
      await tester.pumpAndSettle();
      expect(label(tester, 'loop_mode_panel_fix'), l10n.modeChangeStopConfirm);
      await tapIn(tester, find.byKey(const Key('loop_mode_panel_fix')));
      await tester.pumpAndSettle();
      expect(confirmedMode, LooperMode.multi);
      states.add(inMode(_rig, LooperMode.multi));
      await tester.pumpAndSettle();
      expect(find.text(l10n.loopModeSwitchedStopped('Multi')), findsOneWidget);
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
      await tapIn(tester, find.byKey(const Key('loop_mode_free')));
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

  group('one page (SetupLoop)', () {
    testWidgets('every part is a block on the one page, with no tabs', (
      tester,
    ) async {
      await pump(tester);
      for (final key in const [
        'loop_mode_song',
        'loop_tempo_entry',
        'loop_click_off',
        'loop_count_in_1',
        'loop_timing_immediately',
        'loop_recording_pedal',
        'loop_recording_play',
        'loop_length_auto',
        'loop_playback_loop',
        'loop_decay_slider',
        // A scroll down: what the board does not draw.
        'loop_track_start_immediate',
        'loop_track_stop_now',
        'loop_stop_in_tracks_mute',
        'loop_tempo_slider',
        'loop_tempo_clear',
        'loop_timing_quarter',
        'loop_audio_follow_on',
        'loop_audio_pitch_unchanged',
        'loop_quantize_off',
        'loop_scope_track_0',
      ]) {
        expect(find.byKey(Key(key)), findsOneWidget, reason: key);
      }
      expect(find.byType(TabBar), findsNothing);
    });

    for (final (tab, key) in const [
      (LoopSettingsTab.mode, 'loop_mode_song'),
      (LoopSettingsTab.tempo, 'loop_tempo_tap'),
    ]) {
      testWidgets('asked for $tab, the encoder starts on its block', (
        tester,
      ) async {
        await pump(tester, initial: tab);
        await tester.pumpAndSettle();
        final focused = FocusManager.instance.primaryFocus!.context!;
        expect(
          find.ancestor(
            of: find.byElementPredicate((element) => element == focused),
            matching: find.byKey(Key(key)),
          ),
          findsOneWidget,
        );
      });
    }

    testWidgets('a take recording locks how takes start and end, and the '
        'band says so', (tester) async {
      const recording = LooperState(
        tracks: [
          Track(state: TrackState.recording, lengthFrames: 10),
          Track(channel: 1),
        ],
        transport: TransportState(
          deviceRunning: true,
          tempoBpm: 120,
          looperMode: LooperMode.song,
        ),
      );
      await pump(tester, state: recording);
      expect(find.byKey(const Key('loop_recording_locked')), findsOneWidget);
      for (final key in [
        'loop_recording_pedal',
        'loop_recording_sound',
        'loop_recording_play',
        'loop_recording_overdub',
        'loop_detection_on',
        'loop_detection_off',
        'loop_length_auto',
        'loop_length_bars',
        for (final timing in RecordTiming.values) 'loop_timing_${timing.name}',
      ]) {
        expect(
          tester.widget<SetupOption>(find.byKey(Key(key))).enabled,
          isFalse,
          reason: key,
        );
      }
      // How loops play does not lock.
      expect(
        tester
            .widget<SetupOption>(find.byKey(const Key('loop_playback_once')))
            .enabled,
        isTrue,
      );
      await tapIn(tester, find.byKey(const Key('loop_recording_overdub')));
      await tester.pumpAndSettle();
      expect(options.state.recDub, isFalse);
    });
  });

  group('recording', () {
    testWidgets('how tracks start and stop is set here (SEG-201)', (
      tester,
    ) async {
      await pump(tester);
      expect(transport.state, const TrackTransport());
      for (final key in const [
        'loop_track_start_aligned',
        'loop_track_stop_fade',
        'loop_stop_in_tracks_stop',
      ]) {
        await tapIn(tester, find.byKey(Key(key)));
        await tester.pumpAndSettle();
      }
      expect(
        transport.state,
        const TrackTransport(
          start: TrackStart.aligned,
          stop: TrackStop.fade,
          stopInTracks: StopInTracks.stop,
        ),
      );
    });

    testWidgets('start and second press write the record options', (
      tester,
    ) async {
      await pump(tester, initial: LoopSettingsTab.recording);
      await tapIn(tester, find.byKey(const Key('loop_recording_sound')));
      await tester.pumpAndSettle();
      expect(tempo.state.confirmedRecordStart?.soundStart, isTrue);
      expect(tempo.state.confirmedRecordStart?.countInBars, 0);
      expect(find.text(l10nOf(tester).setupLoopCountInSound), findsOneWidget);
      await tapIn(tester, find.byKey(const Key('loop_recording_overdub')));
      await tester.pumpAndSettle();
      expect(options.state.recDub, isTrue);
    });

    testWidgets('Auto loop detection turns off, and has nothing to choose with '
        'a set first loop', (tester) async {
      await pump(tester);
      final l10n = l10nOf(tester);
      final on = find.byKey(const Key('loop_detection_on'));
      final off = find.byKey(const Key('loop_detection_off'));
      expect(tester.widget<SetupOption>(on).selected, isTrue);
      expect(find.text(l10n.setupLoopDetectionHelp), findsOneWidget);
      await tapIn(tester, off);
      await tester.pumpAndSettle();
      expect(options.state.autoLoopDetection, isFalse);
      expect(tester.widget<SetupOption>(off).selected, isTrue);
      verify(() => repository.setTakeSnap(enabled: false)).called(1);

      await options.setDefaultLengthBars(4);
      await tester.pumpAndSettle();
      expect(find.text(l10n.setupLoopDetectionHelpSet), findsOneWidget);
      expect(tester.widget<SetupOption>(on).enabled, isFalse);
      expect(tester.widget<SetupOption>(off).enabled, isFalse);
    });

    testWidgets('a set count-in says First sound turns it off', (tester) async {
      await pump(tester, initial: LoopSettingsTab.recording);
      final note = find.text(l10nOf(tester).setupLoopCountInOff);
      // The rig starts with a 1-bar count-in and Pedal press.
      expect(note, findsOneWidget);
      await tapIn(tester, find.byKey(const Key('loop_count_in_0')));
      await tester.pumpAndSettle();
      expect(note, findsNothing);
      await tapIn(tester, find.byKey(const Key('loop_count_in_2')));
      await tester.pumpAndSettle();
      expect(note, findsOneWidget);
      await tapIn(tester, find.byKey(const Key('loop_recording_sound')));
      await tester.pumpAndSettle();
      expect(note, findsNothing);
    });

    testWidgets('an unknown start has no choice made', (tester) async {
      await pump(tester, loadRecordStart: false);
      for (final key in const [
        'loop_recording_pedal',
        'loop_recording_sound',
      ]) {
        final option = tester.widget<SetupOption>(find.byKey(Key(key)));
        expect(option.selected, isFalse);
        expect(option.enabled, isFalse);
      }
      // Recording starts on and Count-in each say why they wait.
      expect(
        find.text(l10nOf(tester).recordStartUnavailable),
        findsNWidgets(2),
      );
    });

    for (final (name, transport, said) in [
      (
        'by itself',
        const TransportState(tempoBpm: 90, tempoSource: TempoSource.manual),
        (AppLocalizations l10n) => l10n.setupLoopLengthHelpSet(4),
      ),
      (
        'by a press with no tempo',
        const TransportState(),
        (AppLocalizations l10n) => l10n.setupLoopLengthHelpNoTempo,
      ),
      (
        'by a press in a session whose loops do not follow the tempo',
        const TransportState(
          tempoBpm: 90,
          tempoSource: TempoSource.manual,
          syncTempo: false,
        ),
        (AppLocalizations l10n) => l10n.setupLoopLengthHelpPress,
      ),
    ]) {
      testWidgets('a set length says the loop ends $name (SEG-290)', (
        tester,
      ) async {
        await pump(
          tester,
          initial: LoopSettingsTab.recording,
          state: LooperState(tracks: const [Track()], transport: transport),
        );
        await tapIn(tester, find.byKey(const Key('loop_length_bars')));
        await tester.pumpAndSettle();
        expect(find.text(said(l10nOf(tester))), findsOneWidget);
        if (name != 'by itself') return;
        await tapIn(tester, find.byKey(const Key('loop_click_off')));
        await tester.pumpAndSettle();
        expect(
          find.text(l10nOf(tester).setupLoopLengthHelpNoClick),
          findsOneWidget,
        );
      });
    }

    testWidgets('the timings and length write the defaults; a track writes '
        'its own on its page', (tester) async {
      await pump(tester, initial: LoopSettingsTab.recording);
      await tapIn(tester, find.byKey(const Key('loop_timing_quarter')));
      await tester.pumpAndSettle();
      expect(timing.state.defaultTiming, RecordTiming.quarter);
      await tapIn(tester, find.byKey(const Key('loop_timing_bar')));
      await tester.pumpAndSettle();
      expect(timing.state.defaultTiming, RecordTiming.bar);
      await tapIn(tester, find.byKey(const Key('loop_length_bars')));
      await tester.pumpAndSettle();
      expect(options.state.defaultLengthBars, 4);
      expect(
        find.text(l10nOf(tester).setupLoopLengthHelpSet(4)),
        findsOneWidget,
      );

      await tapIn(tester, find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      expect(find.text('TRACK 2'), findsWidgets);
      await tapIn(tester, find.byKey(const Key('loop_timing_loopStart')));
      await tester.pumpAndSettle();
      // The page writes the track through the Record timing owner.
      expect(confirmedTrackTiming[1], RecordTiming.loopStart);
      expect(
        (await settings.readRecordTimingCheckpoint()).trackOverrides[1],
        RecordTiming.loopStart.code,
      );
      await tapIn(tester, find.byKey(const Key('loop_length_auto')));
      await tester.pumpAndSettle();
      expect(options.state.trackLengthPresetOverrides[1], 0);
      expect(await settings.loadTrackLengthPreset(1), 0);

      // Back returns to the page, at its defaults.
      await tapIn(tester, find.byKey(const Key('setup_leading')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loop_mode_song')), findsOneWidget);
    });

    testWidgets('the stepper moves a set length; with Auto it is dimmed', (
      tester,
    ) async {
      await pump(tester, initial: LoopSettingsTab.recording);
      await tapIn(tester, find.byKey(const Key('loop_stepper_plus')));
      await tester.pumpAndSettle();
      expect(options.state.defaultLengthBars, 0);
      await options.setDefaultLengthBars(4);
      await tester.pumpAndSettle();
      await tapIn(tester, find.byKey(const Key('loop_stepper_plus')));
      await tester.pumpAndSettle();
      expect(options.state.defaultLengthBars, 5);
      await tapIn(tester, find.byKey(const Key('loop_stepper_minus')));
      await tester.pumpAndSettle();
      expect(options.state.defaultLengthBars, 4);
      // Auto, then Set, comes back to the count last set.
      await tapIn(tester, find.byKey(const Key('loop_length_auto')));
      await tester.pumpAndSettle();
      await tapIn(tester, find.byKey(const Key('loop_length_bars')));
      await tester.pumpAndSettle();
      expect(options.state.defaultLengthBars, 4);
    });

    group('a held stepper button', () {
      Finder button(String name) => find.byKey(Key('loop_stepper_$name'));

      Future<TestGesture> hold(WidgetTester tester, String name) async {
        await tester.ensureVisible(button(name));
        await tester.pump();
        return await tester.startGesture(tester.getCenter(button(name)));
      }

      /// The hold's wait, then [repeats] of its repeats after the first.
      Future<void> wait(WidgetTester tester, {int repeats = 0}) async {
        await tester.pump(HoldToRepeat.repeatDelay);
        for (var i = 0; i < repeats; i++) {
          await tester.pump(HoldToRepeat.repeatEvery);
        }
      }

      Future<void> pumpAt(WidgetTester tester, int bars) async {
        await pump(tester, initial: LoopSettingsTab.recording);
        await options.setDefaultLengthBars(bars);
        await tester.pumpAndSettle();
      }

      testWidgets('repeats, and its release adds no step', (tester) async {
        await pumpAt(tester, 4);
        final gesture = await hold(tester, 'plus');
        await wait(tester, repeats: 3);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(options.state.defaultLengthBars, 8);
        // The encoder's press after a hold is one step again.
        Focus.of(
          tester.element(
            find.descendant(
              of: button('plus'),
              matching: find.byType(SetupGlyphIcon),
            ),
          ),
        ).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(options.state.defaultLengthBars, 9);
      });

      for (final (name, from, limit) in [
        ('minus', 3, 1),
        ('plus', kMaxLengthPresetBars - 2, kMaxLengthPresetBars),
      ]) {
        testWidgets('$name stops at $limit', (tester) async {
          await pumpAt(tester, from);
          final gesture = await hold(tester, name);
          await wait(tester, repeats: 5);
          expect(options.state.defaultLengthBars, limit);
          await gesture.up();
          await tester.pumpAndSettle();
          expect(options.state.defaultLengthBars, limit);
          // The button that ran out under the finger is not left pressed.
          expect(
            tester
                .widget<FadeTransition>(
                  find.descendant(
                    of: button(name),
                    matching: find.byType(FadeTransition),
                  ),
                )
                .opacity
                .value,
            1,
          );
        });
      }

      String shown(WidgetTester tester) => tester
          .widget<Text>(find.byKey(const Key('loop_stepper_value')))
          .data!;

      testWidgets('counts on while an earlier step is still being answered', (
        tester,
      ) async {
        await pumpAt(tester, 4);
        final answers = <Completer<EngineResult>>[];
        when(() => repository.settleLengthSettings()).thenAnswer((_) {
          answers.add(Completer<EngineResult>());
          return answers.last.future;
        });
        final gesture = await hold(tester, 'plus');
        await wait(tester, repeats: 1);
        final l10n = l10nOf(tester);
        expect(shown(tester), l10n.stageBarsFigure(6));
        // Each answer that lands lets a step through; the count never goes
        // back to it.
        for (var i = 0; i < answers.length && i < 20; i++) {
          answers[i].complete(EngineResult.ok);
          await tester.pump();
          await tester.pump();
          expect(shown(tester), l10n.stageBarsFigure(6));
        }
        await gesture.up();
        await tester.pumpAndSettle();
        expect(options.state.defaultLengthBars, 6);
      });

      testWidgets('stops at the first length the engine refuses', (
        tester,
      ) async {
        await pumpAt(tester, 4);
        when(() => repository.setDefaultLengthPreset(any())).thenAnswer((call) {
          final bars = call.positionalArguments.single as int;
          if (bars > 6) return EngineResult.capacity;
          confirmedLength = bars;
          return EngineResult.ok;
        });
        final gesture = await hold(tester, 'plus');
        await wait(tester, repeats: 6);
        await gesture.up();
        await tester.pumpAndSettle();
        final l10n = l10nOf(tester);
        expect(shown(tester), l10n.stageBarsFigure(7));
        expect(
          find.text(l10n.loopLengthCapacityNotApplied(l10n.stageBarsFigure(6))),
          findsOneWidget,
        );
        expect(options.state.defaultLengthBars, 6);
        await tester.pump(const Duration(seconds: 7));
      });

      testWidgets('does nothing for a finger that scrolls the page', (
        tester,
      ) async {
        await pumpAt(tester, 4);
        final gesture = await hold(tester, 'plus');
        await tester.pump(const Duration(milliseconds: 50));
        // Past the touch slop, still inside where the button was.
        await gesture.moveBy(const Offset(0, -20));
        await gesture.moveBy(const Offset(0, -4));
        await tester.pump();
        await wait(tester, repeats: 3);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(options.state.defaultLengthBars, 4);
      });

      testWidgets('keeps to its first finger', (tester) async {
        await pumpAt(tester, 4);
        final gesture = await hold(tester, 'plus');
        await wait(tester);
        final other = await tester.startGesture(
          tester.getCenter(button('plus')),
          pointer: 9,
        );
        await other.up();
        await tester.pump(HoldToRepeat.repeatEvery);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(options.state.defaultLengthBars, 6);
      });

      testWidgets('stops when a take starts', (tester) async {
        await pumpAt(tester, 4);
        final gesture = await hold(tester, 'plus');
        await wait(tester, repeats: 1);
        expect(options.state.defaultLengthBars, 6);
        states.add(
          const LooperState(
            tracks: [Track(state: TrackState.recording, lengthFrames: 1)],
            transport: TransportState(
              deviceRunning: true,
              defaultLengthPresetBars: 6,
              looperMode: LooperMode.song,
            ),
          ),
        );
        await tester.pump();
        await wait(tester, repeats: 3);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(options.state.defaultLengthBars, 6);
      });
    });

    testWidgets('a track of its own says so, and Use default clears it', (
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
      expect(find.text(l10n.setupLoopTrackOwn(2)), findsOneWidget);
      await tapIn(tester, find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      // The timing block says the track has its own; the length block
      // names its bars, and both offer Use default.
      expect(find.text(l10n.loopOriginCustom), findsOneWidget);
      expect(find.byKey(const Key('loop_length_use_default')), findsOneWidget);
      await tapIn(tester, find.byKey(const Key('loop_length_use_default')));
      await tester.pumpAndSettle();
      expect(options.state.trackLengthPresetOverrides.containsKey(1), isFalse);
      expect(await settings.loadTrackLengthPreset(1), isNull);
      await tapIn(tester, find.byKey(const Key('loop_timing_use_default')));
      await tester.pumpAndSettle();
      expect(confirmedTrackTiming.containsKey(1), isFalse);
    });

    testWidgets('in Multi a track shows the shared length and cannot set '
        'its own', (tester) async {
      await pump(
        tester,
        // Multi is the transport's default mode.
        state: const LooperState(tracks: [Track(), Track(channel: 1)]),
      );
      await tapIn(tester, find.byKey(const Key('loop_scope_track_1')));
      await tester.pumpAndSettle();
      expect(find.text(l10nOf(tester).loopSharedInMulti), findsWidgets);
      expect(
        tester
            .widget<SetupOption>(find.byKey(const Key('loop_length_bars')))
            .enabled,
        isFalse,
      );
    });
  });

  group('tempo and click', () {
    Finder sheet() => find.byKey(const Key('tempo_entry_sheet'));

    Future<void> type(WidgetTester tester, String keys) async {
      for (final key in keys.split('')) {
        await tester.tap(
          find.descendant(of: sheet(), matching: find.text(key)),
        );
        await tester.pump();
      }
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

    testWidgets('a tempo a MIDI clock sets is not changed here, and why is '
        'said', (tester) async {
      await pump(
        tester,
        initial: LoopSettingsTab.tempo,
        state: const LooperState(
          tracks: [Track()],
          transport: TransportState(
            tempoBpm: 124,
            tempoSource: TempoSource.external,
            clock: ClockStatus(state: ClockState.synced, bpm: 124),
          ),
        ),
      );
      expect(
        find.textContaining('Another device sets the tempo'),
        findsNWidgets(2),
      );
      await tester.tap(find.byKey(const Key('loop_tempo_readout')));
      await tester.pumpAndSettle();
      expect(sheet(), findsNothing);
      for (final key in ['loop_tempo_minus', 'loop_tempo_plus']) {
        expect(
          tester
              .widget<StagePanelButton>(
                find.descendant(
                  of: find.byKey(Key(key)),
                  matching: find.byType(StagePanelButton),
                ),
              )
              .onTap,
          isNull,
        );
      }
      for (final key in ['loop_tempo_tap', 'loop_tempo_clear']) {
        final button = find.byKey(Key(key));
        await tester.ensureVisible(button);
        expect(tester.widget<SetupButton>(button).onTap, isNull);
      }
      expect(
        tester
            .widget<SetupSlider>(find.byKey(const Key('loop_tempo_slider')))
            .onDragBy,
        isNull,
      );
      final slider = find.byKey(const Key('loop_tempo_slider'));
      await tester.ensureVisible(slider);
      await tester.tap(slider);
      await tester.drag(slider, const Offset(200, 0));
      await tester.pumpAndSettle();
      verifyNever(() => repository.setTempo(any()));
    });

    testWidgets('a MIDI clock that takes over during a drag of the tempo '
        'drops the drag', (tester) async {
      LooperState rig(ClockState clock) => LooperState(
        tracks: const [Track()],
        transport: TransportState(
          tempoBpm: 124,
          tempoSource: TempoSource.manual,
          clock: ClockStatus(state: clock),
        ),
      );
      await pump(
        tester,
        initial: LoopSettingsTab.tempo,
        state: rig(ClockState.internal),
      );
      final slider = find.byKey(const Key('loop_tempo_slider'));
      SetupSlider shown() => tester.widget<SetupSlider>(slider);
      await tester.ensureVisible(slider);
      await tester.pump();
      final drag = await tester.startGesture(tester.getCenter(slider));
      await drag.moveBy(const Offset(30, 0));
      await drag.moveBy(const Offset(200, 0));
      await tester.pump();
      expect(shown().label, isNot('124 BPM'));
      states.add(rig(ClockState.waiting));
      await tester.pump();
      await tester.pump();
      expect(shown().onDragBy, isNull);
      await drag.up();
      await tester.pump(const Duration(seconds: 1));
      expect(shown().label, '124 BPM');
      verifyNever(() => repository.setTempo(any()));
    });

    testWidgets('click, count-in and tap reach the tempo cubit', (
      tester,
    ) async {
      await pump(tester, initial: LoopSettingsTab.tempo);
      expect(find.byKey(const Key('loop_tempo_readout')), findsOneWidget);
      await tapIn(tester, find.byKey(const Key('loop_click_playRec')));
      await tester.pumpAndSettle();
      expect(tempo.state.clickMode, ClickMode.playRec);
      await tapIn(tester, find.byKey(const Key('loop_count_in_2')));
      await tester.pumpAndSettle();
      expect(tempo.state.countInBars, 2);
      await tapIn(tester, find.byKey(const Key('loop_tempo_tap')));
      verify(repository.tapTempo).called(1);
    });

    testWidgets('the readout opens the keypad, which sets the exact tempo '
        'and keeps one size when it refuses one', (tester) async {
      await pump(tester, initial: LoopSettingsTab.tempo);
      await tapIn(tester, find.byKey(const Key('loop_tempo_entry')));
      await tester.pumpAndSettle();
      expect(sheet(), findsOneWidget);
      final size = tester.getSize(sheet());
      await type(tester, '350');
      await set(tester);
      expect(find.byKey(const Key('tempo_entry_error')), findsOneWidget);
      expect(tester.getSize(sheet()), size);
      for (var i = 0; i < 3; i++) {
        await tester.tap(
          find.descendant(
            of: sheet(),
            matching: find.byKey(const Key('keyboard_backspace')),
          ),
        );
        await tester.pump();
      }
      await type(tester, '128.47');
      await set(tester);
      expect(sheet(), findsNothing);
      verify(() => repository.setTempo(128.47)).called(1);
      expect(await settings.loadTempoBpm(), 128.47);
    });

    testWidgets('a tempo too slow for the loops is refused with why, and is '
        'not saved', (tester) async {
      when(() => repository.setTempo(any())).thenReturn(EngineResult.capacity);
      final saved = await settings.loadTempoBpm();
      await pump(tester, initial: LoopSettingsTab.tempo);
      await tapIn(tester, find.byKey(const Key('loop_tempo_entry')));
      await tester.pumpAndSettle();
      await type(tester, '40');
      await set(tester);
      final notice = notices.state.message!.notice;
      expect(notice.id, AppNoticeId.tempoRefused);
      expect(
        notice.title(lookupAppLocalizations(const Locale('en'))),
        'Too slow: the loops would be too long.',
      );
      expect(await settings.loadTempoBpm(), saved);
      // Setup shows no notices, so both tempo blocks say it while the
      // notice stands.
      const why = 'Too slow: the loops would be too long.';
      await tester.pump();
      expect(find.textContaining(why), findsNWidgets(2));
      await tester.pump(const Duration(seconds: 10));
      expect(find.textContaining(why), findsNothing);
    });

    testWidgets('the time signature sheet sets a signature', (tester) async {
      await pump(tester, initial: LoopSettingsTab.tempo);
      await tapIn(tester, find.byKey(const Key('loop_tempo_signature')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_signature_7_8')));
      await tester.pumpAndSettle();
      expect(tempo.state.tsNum, 7);
      expect(tempo.state.tsDen, 8);
      expect(find.byKey(const Key('loop_signature_7_8')), findsNothing);
      // Cancel changes nothing.
      await tapIn(tester, find.byKey(const Key('loop_tempo_signature')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_signature_cancel')));
      await tester.pumpAndSettle();
      expect(tempo.state.tsNum, 7);
    });

    testWidgets('Clear tempo returns the rig to no tempo', (tester) async {
      when(repository.clearTempo).thenReturn(EngineResult.ok);
      await pump(tester, initial: LoopSettingsTab.tempo);
      await settings.saveTempoBpm(120);
      await tapIn(tester, find.byKey(const Key('loop_tempo_clear')));
      await tester.pumpAndSettle();
      verify(repository.clearTempo).called(1);
      expect(await settings.loadTempoBpm(), 0);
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
      expect(
        tester.widget<Text>(find.byKey(const Key('loop_tempo_readout'))).data,
        l10nOf(tester).loopTempoUnset,
      );
      expect(
        tester
            .widget<SetupButton>(find.byKey(const Key('loop_tempo_clear')))
            .onTap,
        isNull,
      );
    });

    testWidgets('a refused Clear says so in a notice', (tester) async {
      when(repository.clearTempo).thenReturn(EngineResult.notReady);
      await pump(tester, initial: LoopSettingsTab.tempo);
      await settings.saveTempoBpm(120);
      await tapIn(tester, find.byKey(const Key('loop_tempo_clear')));
      await tester.pumpAndSettle();
      verify(repository.clearTempo).called(1);
      expect(said.titles, contains(l10nOf(tester).loopTempoClearRefused));
      expect(await settings.loadTempoBpm(), 120);
      await tester.pump(const Duration(seconds: 7));
    });

    testWidgets('÷2 and ×2 read a derived loop as half or twice its bars', (
      tester,
    ) async {
      when(() => repository.scaleLoopBars(double: any(named: 'double')))
          .thenReturn(EngineResult.ok);
      await pump(tester, initial: LoopSettingsTab.tempo);
      expect(
        tester
            .widget<SetupButton>(find.byKey(const Key('loop_tempo_halve')))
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
      await tapIn(tester, find.byKey(const Key('loop_tempo_halve')));
      await tapIn(tester, find.byKey(const Key('loop_tempo_double')));
      await tester.pumpAndSettle();
      verify(() => repository.scaleLoopBars(double: false)).called(1);
      verify(() => repository.scaleLoopBars(double: true)).called(1);
    });

    group('the tempo lock', () {
      LooperState rig(
        TempoFollowState follow, {
        TempoSource source = TempoSource.manual,
        ClockStatus clock = const ClockStatus(),
      }) => LooperState(
        tracks: _rig.tracks,
        tempoFollow: follow,
        transport: TransportState(
          deviceRunning: true,
          tempoBpm: 120,
          tempoSource: source,
          clock: clock,
          masterLengthFrames: 96000,
          looperMode: LooperMode.song,
        ),
      );

      Finder entry() => find.byKey(const Key('loop_tempo_entry'));
      Finder signature() => find.byKey(const Key('loop_tempo_signature'));
      Finder signatureSheet() => find.byKey(const Key('loop_signature_7_8'));
      Finder slider() => find.byKey(const Key('loop_tempo_slider'));

      Future<void> showSlider(WidgetTester tester) async {
        await tester.ensureVisible(slider());
        await tester.pumpAndSettle();
      }

      Offset sliderAt(WidgetTester tester, double x) {
        final box = tester.getRect(slider());
        return Offset(box.left + x, box.top + 20);
      }

      /// Touches every control that changes the tempo or the signature.
      Future<void> touchAll(WidgetTester tester) async {
        await tapIn(tester, find.byKey(const Key('loop_tempo_tap')));
        await tapIn(tester, entry());
        await tester.pumpAndSettle();
        if (sheet().evaluate().isNotEmpty) {
          await type(tester, '98');
          await set(tester);
        }
        await tapIn(tester, signature());
        await tester.pumpAndSettle();
        if (signatureSheet().evaluate().isNotEmpty) {
          await tester.tap(signatureSheet());
          await tester.pumpAndSettle();
        }
        await showSlider(tester);
        await tester.tapAt(sliderAt(tester, 40));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.dragFrom(sliderAt(tester, 40), const Offset(200, 0));
        await tester.pumpAndSettle();
        await tester.tapAt(sliderAt(tester, 40));
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tapAt(sliderAt(tester, 40));
        await tester.pumpAndSettle();
      }

      final l10n = lookupAppLocalizations(const Locale('en'));
      for (final (name, state, line, tempoLive, signatureLive) in [
        (
          'free',
          rig(TempoFollowState.free),
          l10n.stageTempoTypeHint(30, 300),
          true,
          true,
        ),
        (
          'retimes',
          rig(TempoFollowState.retimes),
          l10n.readoutPanelRetimes,
          true,
          false,
        ),
        (
          'no bar grid',
          rig(TempoFollowState.noGrid),
          l10n.readoutPanelNoGrid,
          false,
          false,
        ),
        (
          'no follower',
          rig(TempoFollowState.noFollower),
          l10n.readoutPanelNoFollower,
          false,
          false,
        ),
        (
          'busy',
          rig(TempoFollowState.busy),
          l10n.readoutPanelBusy,
          false,
          false,
        ),
        (
          'MIDI clock',
          rig(TempoFollowState.free, source: TempoSource.external),
          l10n.setupLoopTempoClockHelp,
          false,
          true,
        ),
        (
          'MIDI clock that has not arrived',
          rig(
            TempoFollowState.free,
            clock: const ClockStatus(state: ClockState.waiting),
          ),
          l10n.setupLoopTempoClockHelp,
          false,
          true,
        ),
        (
          'MIDI clock over loops that follow',
          rig(TempoFollowState.retimes, source: TempoSource.external),
          l10n.setupLoopTempoClockHelp,
          false,
          false,
        ),
      ]) {
        testWidgets('$name: says so, and a dimmed control reaches neither the '
            'engine nor the store', (tester) async {
          await pump(tester, initial: LoopSettingsTab.tempo, state: state);
          await settings.saveTempoBpm(120);
          await settings.saveTimeSignature(4, 4);
          // The rig holds loops, so a locked signature says how to free it.
          final help = tester.widget<Text>(
            find
                .text(
                  signatureLive
                      ? line
                      : '$line ${l10n.setupLoopSignatureLocked}',
                )
                .first,
          );
          expect(
            help.style?.color,
            tempoLive && !signatureLive
                ? SetupPalette.standard.amber
                : SetupPalette.standard.muted,
          );
          expect(
            tester
                .widget<SetupButton>(find.byKey(const Key('loop_tempo_tap')))
                .onTap,
            tempoLive ? isNotNull : isNull,
          );
          expect(
            tester.widget<SetupButton>(signature()).onTap,
            signatureLive ? isNotNull : isNull,
          );
          expect(
            tester
                .widget<SetupButton>(find.byKey(const Key('loop_tempo_clear')))
                .onTap,
            tempoLive ? isNotNull : isNull,
          );

          await touchAll(tester);

          if (tempoLive) {
            verify(repository.tapTempo).called(1);
            verify(() => repository.setTempo(98)).called(1);
            // The double tap went back to the tempo the page opened with.
            expect(await settings.loadTempoBpm(), 120);
          } else {
            verifyNever(repository.tapTempo);
            verifyNever(() => repository.setTempo(any()));
            expect(await settings.loadTempoBpm(), 120);
            expect(tempo.state.bpm, isNot(98));
          }
          if (signatureLive) {
            verify(() => repository.setTimeSignature(7, 8)).called(1);
          } else {
            verifyNever(() => repository.setTimeSignature(any(), any()));
            expect(await settings.loadTimeSignature(), (4, 4));
          }
        });
      }

      for (final locale in AppLocalizations.supportedLocales) {
        testWidgets('every line fits at the Large text size $locale', (
          tester,
        ) async {
          await pump(
            tester,
            initial: LoopSettingsTab.tempo,
            locale: locale,
            textScaler: const SmallTextScaler(),
          );
          for (final follow in TempoFollowState.values) {
            states.add(rig(follow));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull, reason: '$follow');
            final help = tester.getRect(
              find.textContaining(
                follow == TempoFollowState.free
                    ? l10nOf(tester).stageTempoTypeHint(30, 300)
                    : l10nOf(tester).setupLoopSignatureLocked,
              ),
            );
            for (final control in [
              entry(),
              find.byKey(const Key('loop_tempo_tap')),
              signature(),
            ]) {
              expect(
                tester.getRect(control).top,
                greaterThanOrEqualTo(help.bottom),
                reason: '$follow',
              );
            }
          }
        });
      }

      testWidgets('a count-in over empty tracks asks for no Clear', (
        tester,
      ) async {
        await pump(
          tester,
          initial: LoopSettingsTab.tempo,
          state: const LooperState(
            tracks: [Track()],
            tempoFollow: TempoFollowState.busy,
            transport: TransportState(
              deviceRunning: true,
              tempoBpm: 120,
              tempoSource: TempoSource.manual,
            ),
          ),
        );
        expect(tester.widget<SetupButton>(signature()).onTap, isNull);
        expect(find.text(l10n.readoutPanelBusy), findsNWidgets(2));
      });

      testWidgets('a lock that lands under the keypad or the signature sheet '
          'drops the answer', (tester) async {
        final free = rig(TempoFollowState.free);
        final busy = rig(TempoFollowState.busy);
        await pump(tester, initial: LoopSettingsTab.tempo, state: free);
        await tapIn(tester, entry());
        await tester.pumpAndSettle();
        await type(tester, '98');
        when(() => bloc.state).thenReturn(busy);
        states.add(busy);
        await tester.pump();
        await set(tester);
        verifyNever(() => repository.setTempo(any()));

        when(() => bloc.state).thenReturn(free);
        states.add(free);
        await tester.pumpAndSettle();
        await tapIn(tester, signature());
        await tester.pumpAndSettle();
        when(() => bloc.state).thenReturn(busy);
        states.add(busy);
        await tester.pump();
        await tester.tap(signatureSheet());
        await tester.pumpAndSettle();
        verifyNever(() => repository.setTimeSignature(any(), any()));
      });

      for (final liftedFirst in [true, false]) {
        testWidgets(
          'a lock that lands under a drag drops it, the finger lifted '
          '${liftedFirst ? 'before' : 'after'} the lock goes',
          (tester) async {
            await pump(
              tester,
              initial: LoopSettingsTab.tempo,
              state: rig(TempoFollowState.free),
            );
            await showSlider(tester);
            final gesture = await tester.startGesture(sliderAt(tester, 40));
            await gesture.moveBy(const Offset(60, 0));
            await gesture.moveBy(const Offset(60, 0));
            await tester.pump();
            expect(
              tester.widget<SetupSlider>(slider()).label,
              isNot('120 BPM'),
            );
            final busy = rig(TempoFollowState.busy);
            when(() => bloc.state).thenReturn(busy);
            states.add(busy);
            await tester.pump();
            await tester.pump();
            expect(tester.widget<SetupSlider>(slider()).label, '120 BPM');
            if (liftedFirst) await gesture.up();
            await tester.pumpAndSettle();
            // The dropped drag does not come back when the lock goes.
            final free = rig(TempoFollowState.free);
            when(() => bloc.state).thenReturn(free);
            states.add(free);
            await tester.pumpAndSettle();
            expect(tester.widget<SetupSlider>(slider()).label, '120 BPM');
            if (!liftedFirst) await gesture.up();
            await tester.pumpAndSettle();
            verifyNever(() => repository.setTempo(any()));
          },
        );
      }

      testWidgets('loops recorded with no tempo hold neither the tempo nor '
          'the signature', (tester) async {
        final state = rig(TempoFollowState.free, source: TempoSource.none);
        await pump(tester, initial: LoopSettingsTab.tempo, state: state);
        expect(find.text(l10n.stageTempoTypeHint(30, 300)), findsOneWidget);
        await touchAll(tester);
        verify(repository.tapTempo).called(1);
        verify(() => repository.setTempo(98)).called(1);
        // The slider's drag, too.
        verify(() => repository.setTempo(any())).called(greaterThan(0));
        verify(() => repository.setTimeSignature(7, 8)).called(1);

        // During the take itself the line names the take.
        final take = LooperState(
          tracks: const [Track(state: TrackState.recording, lengthFrames: 1)],
          tempoFollow: TempoFollowState.busy,
          transport: state.transport,
        );
        states.add(take);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<SetupButton>(find.byKey(const Key('loop_tempo_tap')))
              .onTap,
          isNull,
        );
        expect(find.textContaining(l10n.readoutPanelBusy), findsNWidgets(2));
      });

      testWidgets('asked for the tempo while it is locked, the encoder starts '
          'on the loop mode', (tester) async {
        await pump(
          tester,
          initial: LoopSettingsTab.tempo,
          state: rig(TempoFollowState.noFollower),
        );
        await tester.pumpAndSettle();
        final focused = FocusManager.instance.primaryFocus!.context!;
        expect(
          find.ancestor(
            of: find.byElementPredicate((element) => element == focused),
            matching: find.byKey(const Key('loop_mode_song')),
          ),
          findsOneWidget,
        );
      });
    });

    testWidgets('the tempo slider sets the tempo when a drag ends, and a tap '
        'on its track changes nothing (SEG-146)', (tester) async {
      await pump(tester, initial: LoopSettingsTab.tempo);
      final slider = find.byKey(const Key('loop_tempo_slider'));
      await tester.ensureVisible(slider);
      await tester.pumpAndSettle();
      final box = tester.getRect(slider);
      await tester.tapAt(Offset(box.left + 400, box.top + 20));
      await tester.pump(const Duration(milliseconds: 400));
      verifyNever(() => repository.setTempo(any()));

      final drag = await tester.startGesture(
        Offset(box.left + 100, box.top + 20),
      );
      await drag.moveBy(const Offset(30, 0));
      await drag.moveBy(const Offset(170, 0));
      await tester.pump();
      verifyNever(() => repository.setTempo(any()));
      await drag.up();
      await tester.pump(const Duration(milliseconds: 400));
      verify(() => repository.setTempo(any())).called(1);
    });

    testWidgets('minus and plus step the tempo by 1 BPM and repeat while '
        'held, keeping its hundredths (SEG-146)', (tester) async {
      await pump(
        tester,
        initial: LoopSettingsTab.tempo,
        state: const LooperState(
          tracks: [Track()],
          transport: TransportState(
            tempoBpm: 124.5,
            tempoSource: TempoSource.manual,
          ),
        ),
      );
      await tapIn(tester, find.byKey(const Key('loop_tempo_minus')));
      await tester.pump();
      verify(() => repository.setTempo(123.5)).called(1);
      await tester.pump(const Duration(seconds: 2));
      clearInteractions(repository);

      final plus = find.byKey(const Key('loop_tempo_plus'));
      final hold = await tester.startGesture(tester.getCenter(plus));
      await tester.pump(const Duration(milliseconds: 650));
      await hold.up();
      await tester.pump(const Duration(milliseconds: 400));
      verifyInOrder([
        () => repository.setTempo(any()),
        () => repository.setTempo(any()),
        () => repository.setTempo(any()),
      ]);
    });

    const exact = LooperState(
      tracks: [Track()],
      transport: TransportState(
        deviceRunning: true,
        tempoBpm: 124.5,
        tempoSource: TempoSource.manual,
      ),
    );

    for (final control in [
      'loop_tempo_clear',
      'loop_tempo_tap',
      'loop_tempo_entry',
    ]) {
      testWidgets('a step just after $control does not go on from the steps '
          'before it (SEG-146)', (tester) async {
        when(repository.clearTempo).thenReturn(EngineResult.ok);
        await pump(tester, initial: LoopSettingsTab.tempo, state: exact);
        final plus = find.byKey(const Key('loop_tempo_plus'));
        await tapIn(tester, plus);
        await tester.pump();
        verify(() => repository.setTempo(125.5)).called(1);
        // Without scrolling between the presses, which would outlast the
        // time a step stands in for the engine's tempo.
        final button = find.byKey(Key(control));
        if (control == 'loop_tempo_entry') {
          tester.widget<SetupFocusable>(button).onActivate!();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          await type(tester, '90');
          await set(tester);
        } else {
          tester.widget<SetupButton>(button).onTap!();
          await tester.pump();
        }
        clearInteractions(repository);
        tester
            .widget<StagePanelButton>(
              find.descendant(
                of: plus,
                matching: find.byType(StagePanelButton),
              ),
            )
            .onTap!();
        await tester.pump();
        verify(() => repository.setTempo(125.5)).called(1);
        await tester.pump(const Duration(seconds: 2));
      });
    }

    testWidgets('an encoder or screen reader step keeps the hundredths and '
        'counts with the buttons (SEG-146)', (tester) async {
      final semantics = tester.ensureSemantics();
      await pump(tester, initial: LoopSettingsTab.tempo, state: exact);
      final track = find.descendant(
        of: find.byKey(const Key('loop_tempo_slider')),
        matching: find.byType(SetupSliderTrack),
      );
      await tester.ensureVisible(track);
      await tester.pumpAndSettle();
      Focus.of(tester.element(track)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      verify(() => repository.setTempo(125.5)).called(1);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      verify(() => repository.setTempo(126.5)).called(1);
      await tester.pump(const Duration(seconds: 2));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      verify(() => repository.setTempo(123.5)).called(1);

      final node = find.semantics.byPredicate((node) {
        final data = node.getSemanticsData();
        return data.increasedValue.startsWith('125.5') &&
            data.decreasedValue.startsWith('123.5');
      });
      expect(node, findsOne);
      await tester.pump(const Duration(seconds: 2));
      tester.semantics.increase(node);
      await tester.pump();
      verify(() => repository.setTempo(125.5)).called(1);
      semantics.dispose();
    });

    testWidgets('holding minus at a tempo the engine refuses asks once '
        '(SEG-146)', (tester) async {
      when(() => repository.setTempo(any())).thenReturn(EngineResult.capacity);
      await pump(tester, initial: LoopSettingsTab.tempo, state: exact);
      final minus = find.byKey(const Key('loop_tempo_minus'));
      await tester.ensureVisible(minus);
      await tester.pumpAndSettle();
      clearInteractions(repository);
      final hold = await tester.startGesture(tester.getCenter(minus));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await hold.up();
      await tester.pump();
      verify(() => repository.setTempo(any())).called(1);
      await tester.pump(const Duration(seconds: 10));
    });

    for (final (name, state, bpm, set) in [
      ('moves the tempo by the whole BPM dragged', exact, -10.0, 114.5),
      ('of under half a BPM sets nothing', exact, 0.4, null),
      (
        'with no tempo set starts from 120',
        const LooperState(
          tracks: [Track()],
          transport: TransportState(deviceRunning: true),
        ),
        5.0,
        125.0,
      ),
    ]) {
      testWidgets('a drag $name, and the track keeps its width (SEG-146)', (
        tester,
      ) async {
        await pump(tester, initial: LoopSettingsTab.tempo, state: state);
        if (state != exact) {
          when(repository.clearTempo).thenReturn(EngineResult.ok);
          await tempo.clearTempo();
          await tester.pumpAndSettle();
        }
        clearInteractions(repository);
        final slider = find.byKey(const Key('loop_tempo_slider'));
        final track = find.descendant(
          of: slider,
          matching: find.byType(SetupSliderTrack),
        );
        await tester.ensureVisible(track);
        await tester.pumpAndSettle();
        final box = tester.getRect(track);
        final before = tester.widget<SetupSlider>(slider).label;
        final drag = await tester.startGesture(
          Offset(box.right - 40, box.center.dy),
        );
        // The first move only starts the drag.
        await drag.moveBy(const Offset(-20, 0));
        await tester.pump();
        expect(tester.widget<SetupSlider>(slider).label, before);
        await drag.moveBy(Offset(bpm * box.width / 270, 0));
        await tester.pump();
        expect(tester.getRect(track), box);
        await drag.up();
        await tester.pump(const Duration(milliseconds: 400));
        if (set == null) {
          verifyNever(() => repository.setTempo(any()));
        } else {
          verify(() => repository.setTempo(set)).called(1);
        }
      });
    }
  });

  group('playback', () {
    testWidgets('defaults write the playback options; a track writes its '
        'own', (tester) async {
      await pump(tester, initial: LoopSettingsTab.playback);
      await tapIn(tester, find.byKey(const Key('loop_playback_once')));
      await tester.pumpAndSettle();
      expect(playback.state.defaultOneShot, isTrue);

      await tapIn(tester, find.byKey(const Key('loop_scope_track_2')));
      await tester.pumpAndSettle();
      await tapIn(tester, find.byKey(const Key('loop_playback_loop')));
      await tester.pumpAndSettle();
      expect(playback.state.trackOneShotOverrides, {2: false});
      expect(store.values['track_one_shot.2'], isFalse);
      await tapIn(tester, find.byKey(const Key('loop_playback_use_default')));
      await tester.pumpAndSettle();
      expect(playback.state.trackOneShotOverrides, isEmpty);
    });

    testWidgets('the decay slider writes a percent on release', (tester) async {
      await pump(tester, initial: LoopSettingsTab.playback);
      final slider = find.byKey(const Key('loop_decay_slider'));
      expect(
        find.descendant(
          of: slider,
          matching: find.text(l10nOf(tester).loopDecayOff),
        ),
        findsOneWidget,
      );
      final box = tester.getRect(slider);
      await tester.tapAt(Offset(box.left + box.width / 2, box.top + 20));
      await tester.pump(const Duration(milliseconds: 400));
      expect(playback.state.overdubDecay, greaterThan(0));
    });

    testWidgets('Follow Off writes the default and keeps Pitch at Unchanged; '
        'On brings the choice back', (tester) async {
      await pump(tester, initial: LoopSettingsTab.playback);
      await tester.pumpAndSettle();
      final l10n = l10nOf(tester);
      await tapIn(tester, find.byKey(const Key('loop_audio_follow_off')));
      await tester.pumpAndSettle();
      expect(confirmedFollow, isFalse);
      expect(store.values['looper.default_follow_tempo'], isFalse);
      expect(find.textContaining(l10n.loopAudioNoteOff), findsOneWidget);
      final pitch = tester.widget<SetupOption>(
        find.byKey(const Key('loop_audio_pitch_follows')),
      );
      expect(pitch.enabled, isFalse);
      await tapIn(tester, find.byKey(const Key('loop_audio_follow_on')));
      await tester.pumpAndSettle();
      expect(confirmedFollow, isTrue);
      await tapIn(tester, find.byKey(const Key('loop_audio_pitch_follows')));
      await tester.pumpAndSettle();
      expect(confirmedPitch, PitchMode.followsSpeed);
    });
  });

  group('Quantize (SEG-306)', () {
    LooperState rig({
      LooperMode mode = LooperMode.multi,
      bool syncTempo = true,
      List<LoopQuantizeState> states = const [
        LoopQuantizeState.asPlayed,
        LoopQuantizeState.asPlayed,
      ],
      LoopQuantize? own,
    }) => LooperState(
      tracks: [
        for (final (i, state) in states.indexed)
          Track(
            channel: i,
            state: TrackState.playing,
            lengthFrames: 96000,
            loopQuantizeOverride: i == 1 ? own : null,
            loopQuantizeState: state,
          ),
      ],
      transport: TransportState(
        deviceRunning: true,
        tempoBpm: 120,
        tempoSource: TempoSource.manual,
        masterLengthFrames: 96000,
        looperMode: mode,
        syncTempo: syncTempo,
      ),
    );
    final slider = find.byKey(const Key('loop_quantize_amount'));
    SetupOption option(WidgetTester tester, String note) =>
        tester.widget(find.byKey(Key('loop_quantize_$note')));
    Future<void> openTrack(WidgetTester tester, int track) async {
      await tapIn(tester, find.byKey(Key('loop_scope_track_$track')));
      await tester.pumpAndSettle();
    }

    testWidgets('a note value and an amount write the default, and Off keeps '
        'the amount, dimmed', (tester) async {
      await pump(tester, state: rig());
      final l10n = l10nOf(tester);
      expect(find.text(l10n.loopQuantizeHelpOff), findsOneWidget);
      expect(tester.widget<SetupSlider>(slider).onChanged, isNull);

      await tapIn(tester, find.byKey(const Key('loop_quantize_eighth')));
      await tester.pumpAndSettle();
      expect(confirmedQuantize, const LoopQuantize(LoopQuantizeNote.eighth));
      expect(find.text(l10n.loopQuantizeHelpOn('1/8')), findsOneWidget);

      // A place between two steps lands on the nearest 5%.
      final track = tester.getRect(
        find.descendant(of: slider, matching: find.byType(SetupSliderTrack)),
      );
      await tester.tapAt(track.centerLeft + Offset(track.width * 0.62, 0));
      await tester.pumpAndSettle();
      expect(
        confirmedQuantize,
        const LoopQuantize(LoopQuantizeNote.eighth, amount: 60),
      );

      await tapIn(tester, find.byKey(const Key('loop_quantize_off')));
      await tester.pumpAndSettle();
      expect(
        confirmedQuantize,
        const LoopQuantize(LoopQuantizeNote.off, amount: 60),
      );
      expect(tester.widget<SetupSlider>(slider).onChanged, isNull);
      expect(tester.widget<SetupSlider>(slider).label, '60%');
      expect(confirmedTrackQuantize, isEmpty);
    });

    testWidgets('a drag shows the amount and sets it once, when it ends', (
      tester,
    ) async {
      confirmedQuantize = const LoopQuantize(LoopQuantizeNote.quarter);
      await pump(tester, state: rig());
      await tester.ensureVisible(slider);
      await tester.pump();
      final track = tester.getRect(
        find.descendant(of: slider, matching: find.byType(SetupSliderTrack)),
      );
      final drag = await tester.startGesture(track.center);
      await drag.moveBy(const Offset(-40, 0));
      await drag.moveTo(track.centerLeft + Offset(track.width * 0.25, 0));
      await tester.pump();
      expect(tester.widget<SetupSlider>(slider).label, '25%');
      expect(confirmedQuantize.amount, 100);
      await drag.up();
      await tester.pumpAndSettle();
      expect(confirmedQuantize.amount, 25);
    });

    testWidgets('a track keeps a setting of its own, and Use default clears '
        'it', (tester) async {
      confirmedQuantize = const LoopQuantize(
        LoopQuantizeNote.quarter,
        amount: 80,
      );
      await pump(tester, state: rig());
      final l10n = l10nOf(tester);
      await openTrack(tester, 1);
      expect(
        find.text(
          '${l10n.loopOriginDefault} · ${l10n.loopQuantizeHelpOn('1/4')}',
        ),
        findsOneWidget,
      );
      await tapIn(
        tester,
        find.byKey(const Key('loop_quantize_sixteenthTriplet')),
      );
      await tester.pumpAndSettle();
      expect(confirmedTrackQuantize, {
        1: const LoopQuantize(LoopQuantizeNote.sixteenthTriplet, amount: 80),
      });
      expect(
        find.text(
          '${l10n.loopOriginCustom} · '
          '${l10n.loopQuantizeHelpOn('1/16 triplet')}',
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('setup_leading')));
      await tester.pumpAndSettle();
      expect(find.text(l10n.setupLoopTrackOwn(1)), findsOneWidget);
      await openTrack(tester, 1);
      await tapIn(tester, find.byKey(const Key('loop_quantize_use_default')));
      await tester.pumpAndSettle();
      expect(confirmedTrackQuantize, isEmpty);
      expect(option(tester, 'quarter').selected, isTrue);
    });

    for (final (name, state, why) in [
      (
        'Free mode',
        rig(mode: LooperMode.free),
        (AppLocalizations l10n) => l10n.loopQuantizeNoBeat('Free'),
      ),
      (
        'Song mode',
        rig(mode: LooperMode.song),
        (AppLocalizations l10n) => l10n.loopQuantizeNoBeat('Song'),
      ),
      (
        'tempo sync off',
        rig(syncTempo: false),
        (AppLocalizations l10n) => l10n.loopQuantizeNoSync,
      ),
      (
        'tempo sync off in Free mode',
        rig(mode: LooperMode.free, syncTempo: false),
        (AppLocalizations l10n) => l10n.loopQuantizeNoSync,
      ),
    ]) {
      testWidgets('$name dims it, says why and keeps the choice', (
        tester,
      ) async {
        confirmedTrackQuantize = {
          1: const LoopQuantize(LoopQuantizeNote.eighth, amount: 70),
        };
        confirmedMode = state.transport.looperMode;
        await pump(tester, state: state);
        final l10n = l10nOf(tester);
        expect(find.text(why(l10n)), findsOneWidget);
        await openTrack(tester, 1);
        expect(find.text(why(l10n)), findsOneWidget);
        expect(
          find.byKey(const Key('loop_quantize_use_default')),
          findsNothing,
        );
        expect(option(tester, 'eighth').selected, isTrue);
        expect(option(tester, 'eighth').onTap, isNull);
        expect(option(tester, 'eighth').dimChosen, isTrue);
        expect(tester.widget<SetupSlider>(slider).onChanged, isNull);
        expect(tester.widget<SetupSlider>(slider).label, '70%');
      });
    }

    testWidgets('says Preparing until the new version plays, for the tracks '
        'the page is about', (tester) async {
      const own = LoopQuantize(LoopQuantizeNote.eighth);
      const sixteenth = LoopQuantize(LoopQuantizeNote.sixteenth);
      confirmedQuantize = sixteenth;
      confirmedTrackQuantize = {1: own};
      const corrected = LoopQuantizeState.corrected;
      const preparing = LoopQuantizeState.preparing;
      await pump(
        tester,
        state: rig(own: own, states: const [corrected, preparing]),
      );
      final l10n = l10nOf(tester);
      // Track 2 has its own setting: the defaults are in force.
      expect(find.text(l10n.loopQuantizePreparing), findsNothing);
      await openTrack(tester, 1);
      expect(
        find.text('${l10n.loopOriginCustom} · ${l10n.loopQuantizePreparing}'),
        findsOneWidget,
      );
      states.add(rig(own: own, states: const [corrected, corrected]));
      await tester.pumpAndSettle();
      expect(find.textContaining(l10n.loopQuantizePreparing), findsNothing);
    });
  });

  group('Rhythm tracks (SEG-203)', () {
    LooperState rig(LooperMode mode, {Set<int> rhythm = const {0}}) =>
        LooperState(
          tracks: [for (var i = 0; i < 8; i++) Track(channel: i)],
          transport: TransportState(looperMode: mode, rhythmTracks: rhythm),
        );

    SetupOption option(WidgetTester tester, int channel) => tester
        .widget<SetupOption>(find.byKey(Key('loop_rhythm_track_$channel')));

    testWidgets('only Band has them', (tester) async {
      await pump(tester, state: rig(LooperMode.sync));
      expect(find.byType(LoopRhythmTracksBlock), findsNothing);
      states.add(rig(LooperMode.band));
      await tester.pumpAndSettle();
      expect(find.byType(LoopRhythmTracksBlock), findsOneWidget);
    });

    testWidgets('a tap marks a track before it is recorded, another unmarks '
        'it, and both are saved', (tester) async {
      currentRig = rig(LooperMode.band);
      await pump(tester, state: currentRig);
      final l10n = l10nOf(tester);
      expect(
        [for (var i = 0; i < 8; i++) option(tester, i).selected],
        [true, ...List.filled(7, false)],
      );
      expect(option(tester, 0).sub, l10n.loopRhythmTrack);
      expect(option(tester, 1).sub, l10n.loopSectionTrack);

      await tapIn(tester, find.byKey(const Key('loop_rhythm_track_1')));
      await tester.pumpAndSettle();
      verify(() => repository.setRhythmTracks({0, 1})).called(1);
      expect(await settings.loadRhythmTracks(), 0x3);

      currentRig = rig(LooperMode.band, rhythm: {0, 1});
      states.add(currentRig);
      await tester.pumpAndSettle();
      expect(option(tester, 1).selected, isTrue);
      await tapIn(tester, find.byKey(const Key('loop_rhythm_track_0')));
      await tester.pumpAndSettle();
      verify(() => repository.setRhythmTracks({1})).called(1);
      expect(await settings.loadRhythmTracks(), 0x2);
    });
  });

  group('Timing source (SEG-94)', () {
    // Four beats, two beats and eight; track 4 is empty.
    LooperState rig({
      LooperMode mode = LooperMode.sync,
      int primary = 0,
      TrackState state = TrackState.playing,
    }) => LooperState(
      tracks: [
        Track(state: state, lengthFrames: 96000),
        Track(channel: 1, state: state, lengthFrames: 48000),
        Track(channel: 2, state: state, lengthFrames: 192000),
        const Track(channel: 3),
      ],
      transport: TransportState(
        deviceRunning: true,
        tempoBpm: 120,
        tempoSource: TempoSource.manual,
        masterLengthFrames: 96000,
        loopBars: 1,
        loopBeats: 4,
        looperMode: mode,
        primaryTrack: primary,
        primaryDesignation: primary,
      ),
      status: const EngineStatus(sampleRate: 48000),
    );

    void gate(int channel, LooperModeGate gate) =>
        when(() => repository.timingTrackGate(channel: channel))
            .thenReturn(gate);

    setUp(() {
      when(() => repository.crownPrimary(channel: any(named: 'channel')))
          .thenReturn(EngineResult.ok);
    });

    SetupOption option(WidgetTester tester, int channel) =>
        tester.widget<SetupOption>(
          find.descendant(
            of: find.byKey(Key('loop_timing_track_$channel')),
            matching: find.byType(SetupOption),
          ),
        );

    testWidgets('lists each take in beats, and only what fits can be chosen', (
      tester,
    ) async {
      gate(1, LooperModeGate.spans);
      await pump(tester, state: rig(state: TrackState.stopped));
      final l10n = l10nOf(tester);
      expect(option(tester, 0).selected, isTrue);
      expect(option(tester, 0).sub, l10n.stageBeatsFigure(4));
      expect(option(tester, 1).sub, l10n.stageBeatsFigure(2));
      expect(option(tester, 2).sub, l10n.stageBeatsFigure(8));
      expect(option(tester, 3).sub, l10n.stageTrackEmpty);
      expect(
        [for (var i = 0; i < 4; i++) option(tester, i).enabled],
        [false, false, true, false],
      );
      expect(
        find.textContaining(l10n.loopTimingSourceRecordFirst),
        findsOneWidget,
      );
      expect(
        find.textContaining(l10n.loopTimingSourceUnfitWhy),
        findsOneWidget,
      );
      verifyNever(() => repository.timingTrackGate(channel: 3));

      await tapIn(tester, find.byKey(const Key('loop_timing_track_2')));
      await tester.pumpAndSettle();
      expect(find.byType(TimingSourceSheet), findsNothing);
      verify(() => repository.crownPrimary(channel: 2)).called(1);
    });

    testWidgets('while loops play it asks: Cancel changes nothing, Stop and '
        'switch moves the timing', (tester) async {
      gate(1, LooperModeGate.playing);
      await pump(tester, state: rig(mode: LooperMode.band));
      final l10n = l10nOf(tester);
      await tapIn(tester, find.byKey(const Key('loop_timing_track_1')));
      await tester.pumpAndSettle();
      expect(
        find.text(l10n.loopTimingSwitchTitle(option(tester, 1).label)),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('loop_timing_cancel')));
      await tester.pumpAndSettle();
      expect(find.byType(TimingSourceSheet), findsNothing);
      verifyNever(
        () => repository.crownPrimary(channel: any(named: 'channel')),
      );

      await tapIn(tester, find.byKey(const Key('loop_timing_track_1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('loop_timing_switch')));
      await tester.pumpAndSettle();
      verify(() => repository.crownPrimary(channel: 1)).called(1);

      states.add(
        rig(mode: LooperMode.band, primary: 1, state: TrackState.stopped),
      );
      await tester.pumpAndSettle();
      expect(option(tester, 0).selected, isFalse);
      expect(option(tester, 1).selected, isTrue);
    });

    testWidgets('a take in progress locks it and says why; a take that ends '
        'measures it again', (tester) async {
      for (var i = 0; i < 3; i++) {
        gate(i, LooperModeGate.capturing);
      }
      await pump(tester, state: rig());
      final l10n = l10nOf(tester);
      final block = find.byType(LoopTimingSourceBlock);
      expect(option(tester, 2).enabled, isFalse);
      expect(
        find.descendant(
          of: block,
          matching: find.text(l10n.loopModeReasonCapturing),
        ),
        findsOneWidget,
      );
      for (var i = 0; i < 3; i++) {
        gate(i, LooperModeGate.queued);
      }
      states.add(rig(state: TrackState.stopped));
      await tester.pumpAndSettle();
      expect(option(tester, 2).enabled, isFalse);
      expect(
        find.descendant(
          of: block,
          matching: find.text(l10n.loopModeReasonQueued),
        ),
        findsOneWidget,
      );

      // What was queued landed, and only the take's level moved with it.
      for (var i = 0; i < 3; i++) {
        gate(i, LooperModeGate.open);
      }
      final landed = rig(state: TrackState.stopped);
      states.add(
        LooperState(
          tracks: [
            const Track(
              state: TrackState.stopped,
              lengthFrames: 96000,
              volume: .5,
            ),
            ...landed.tracks.skip(1),
          ],
          transport: landed.transport,
          status: landed.status,
        ),
      );
      await tester.pumpAndSettle();
      expect(option(tester, 2).enabled, isTrue);
    });

    testWidgets('a take cleared while it asks is not used', (tester) async {
      gate(1, LooperModeGate.playing);
      await pump(tester, state: rig());
      await tapIn(tester, find.byKey(const Key('loop_timing_track_1')));
      await tester.pumpAndSettle();
      final before = rig();
      states.add(
        LooperState(
          tracks: [
            before.tracks.first,
            const Track(channel: 1),
            ...before.tracks.skip(2),
          ],
          transport: before.transport,
          status: before.status,
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('loop_timing_switch')));
      await tester.pumpAndSettle();
      verifyNever(
        () => repository.crownPrimary(channel: any(named: 'channel')),
      );
    });

    testWidgets('a choice the engine turns down says so', (tester) async {
      when(() => repository.crownPrimary(channel: 2))
          .thenReturn(EngineResult.invalid);
      await pump(tester, state: rig(state: TrackState.stopped));
      await tapIn(tester, find.byKey(const Key('loop_timing_track_2')));
      await tester.pump();
      expect(said.titles, contains(l10nOf(tester).loopSettingsRefused));
      await tester.pump(const Duration(seconds: 7)); // the notice leaves
    });

    testWidgets('Multi, Song, Free and a stopped engine have no timing '
        'source', (tester) async {
      for (final mode in [LooperMode.multi, LooperMode.song, LooperMode.free]) {
        await pump(tester, state: rig(mode: mode));
        expect(find.byType(LoopTimingSourceBlock), findsNothing);
      }
      await pump(
        tester,
        state: const LooperState(
          transport: TransportState(looperMode: LooperMode.sync),
        ),
      );
      expect(find.byType(LoopTimingSourceBlock), findsNothing);
    });
  });
}

extension on SetupOption {
  /// Whether a tap reaches the option's owner.
  bool get enabled => onTap != null;
}
