import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:backing_repository/backing_repository.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/settings_mix_persistence.dart';
import 'package:segno/backing/application/session_backing.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/application/playback_settings.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/settings_families.dart';
import 'package:segno/looper/application/settings_owner.dart';
import 'package:segno/looper/application/settings_owners.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/model/audio_tempo.dart';
import 'package:segno/looper/model/one_shot.dart';
import 'package:segno/looper/model/overdub_decay.dart';
import 'package:segno/looper/model/record_length.dart';
import 'package:segno/looper/model/record_start.dart';
import 'package:segno/looper/model/record_timing.dart';
import 'package:segno/session/application/session_settings_coordinator.dart';
import 'package:segno/session/application/session_track_names.dart';
import 'package:segno/session/session.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/audio_repairs.dart';
import '../../helpers/backing_fixture.dart';
import '../../helpers/test_log.dart';

class _MockSessionRepository extends Mock implements SessionRepository;

class _MockSessionControls extends Mock implements SessionControls;

class _MockLooperRepository extends Mock implements LooperRepository;

class _MockPerformanceRepository extends Mock implements PerformanceRepository;

class _WriteThenThrowPersistence implements MixSettingsPersistence {
  String? durable = 'previous mix';
  bool refuseRestore = false;
  bool failWrite = true;
  int restores = 0;

  @override
  Future<InterfaceSetup> loadInterface(String device) async => (
    inputs: const InputSetup.empty(),
    outputs: const OutputSetup(),
    disabledOutputs: const <int>{},
  );

  @override
  Future<void> saveOutputEnabled(
    String device, {
    required int output,
    required bool enabled,
  }) async {}

  @override
  Future<String?> read(String device) async => durable;

  @override
  Future<void> write(String device, MixSettingsSnapshot candidate) async {
    durable = 'incoming mix';
    if (failWrite) {
      throw StateError('write reported failure after reaching disk');
    }
  }

  @override
  Future<void> restore(String device, String? checkpoint) async {
    restores++;
    if (refuseRestore) throw StateError('restore failed');
    durable = checkpoint;
  }
}

class _BootStore extends FakeKeyValueStore {
  final entered = Completer<void>();
  final release = Completer<void>();
  bool fail = false;

  @override
  Future<void> setString(String key, String value) async {
    if (key == 'all_tracks_fx_chain') {
      if (!entered.isCompleted) entered.complete();
      await release.future;
      if (fail) throw StateError('boot storage refused');
    }
    await super.setString(key, value);
  }
}

const _conversion = SessionConversion(
  fromVersion: 7,
  original: '{"version": 7}',
  manifest: {'version': 12},
  notes: ['monitors[0].volume: 1.5 lowered to the live-input ceiling of 1'],
  changes: {SessionConversionChange.monitorLevelLowered},
);

/// The config the console's audio ran on before an Open.
const _engineConfig = EngineConfig(sampleRate: 48000, bufferFrames: 128);

const _session = Session(
  sampleRate: 48000,
  channels: 1,
  baseLengthFrames: 0,
  tracks: [],
);

class _ClickVolumeOwner extends Fake implements SettingsOwner<double, double?> {
  @override
  double get durable => 1;
}

class _ClickModeOwner extends Fake implements SettingsOwner<ClickMode, int?> {
  @override
  ClickMode get durable => ClickMode.off;
}

class _RecordStartOwner extends Fake
    implements SettingsOwner<RecordStartSettings, StoredRecordStart> {
  @override
  RecordStartSettings get durable =>
      RecordStartSettings(countInBars: 0, soundStart: false);
}

/// The Record length owner's Session exclusion as the registry runs it:
/// it waits for a pending receipt, whatever the receipt's result.
class _LengthOwner extends Fake implements SettingsOwner<Object, Object?> {
  new(this.looper);
  final LooperRepository looper;

  @override
  Future<T> runExclusive<T>(Future<T> Function() operation) async {
    if (!looper.lengthSettingsSettled) await looper.settleLengthSettings();
    return await operation();
  }
}

class _TempoOwner extends Fake implements TempoSettings {
  @override
  final clickVolumeOwner = _ClickVolumeOwner();

  @override
  final clickModeOwner = _ClickModeOwner();

  @override
  final recordStartOwner = _RecordStartOwner();
}

class _DecayOwner extends Fake implements SettingsOwner<DecaySnapshot, int?> {
  new(this.looper);
  final LooperRepository looper;

  @override
  DecaySnapshot get durable => DecaySnapshot(
    defaultPercent: looper.defaultOverdubDecay,
    trackOverrides: looper.trackOverdubDecayOverrides,
  );
}

class _OneShotOwner extends Fake
    implements SettingsOwner<OneShotSnapshot, bool?> {
  new(this.looper);
  final LooperRepository looper;

  @override
  OneShotSnapshot get durable => OneShotSnapshot(
    defaultOneShot: looper.defaultOneShot,
    trackOverrides: looper.trackOneShotOverrides,
  );
}

class _InheritOwner<T extends Object, S extends Object> extends Fake
    implements SettingsOwner<InheritSnapshot<T>, S?> {
  new(this.durable);

  @override
  final InheritSnapshot<T> durable;
}

class _PlaybackOwner extends Fake implements PlaybackSettings {
  new(LooperRepository looper)
    : decayOwner = _DecayOwner(looper),
      oneShotOwner = _OneShotOwner(looper);

  @override
  final SettingsOwner<DecaySnapshot, int?> decayOwner;

  @override
  final SettingsOwner<OneShotSnapshot, bool?> oneShotOwner;

  @override
  final SettingsOwner<InheritSnapshot<bool>, bool?> followTempoOwner =
      _InheritOwner(
        InheritSnapshot(defaultValue: true, trackOverrides: const {}),
      );

  @override
  final SettingsOwner<InheritSnapshot<PitchMode>, bool?> pitchModeOwner =
      _InheritOwner(
        InheritSnapshot(
          defaultValue: PitchMode.unchanged,
          trackOverrides: const {},
        ),
      );

  @override
  final SettingsOwner<InheritSnapshot<LoopQuantize>, int?> loopQuantizeOwner =
      _InheritOwner(
        InheritSnapshot(
          defaultValue: LoopQuantize.off,
          trackOverrides: const {},
        ),
      );
}

class _RecordOwner extends Fake implements RecordSettings {
  new(this.looper);
  final LooperRepository looper;

  @override
  RecordLengthSnapshot get durableRecordLengthSnapshot => RecordLengthSnapshot(
    defaultBars: looper.sessionTransport.defaultLengthPresetBars,
    trackOverrides: looper.trackLengthPresetOverrides,
    mode: looper.sessionTransport.looperMode,
    captureLocked: false,
  );
}

class _TimingOwner extends Fake implements RecordTimingSettings {
  new(this.looper);
  final LooperRepository looper;

  @override
  RecordTimingSnapshot get durableRecordTimingSnapshot => RecordTimingSnapshot(
    defaultTiming: looper.defaultRecordTiming,
    rememberedDivision: looper.sessionTransport.quantizeDiv,
    trackOverrides: looper.trackRecordTimingOverrides,
    captureLocked: false,
  );
}

void main() {
  late SessionRepository repository;

  /// What the mocked repository's fingerprint of the live rig reads; a test
  /// changes it to stand for an edit.
  var liveFingerprint = 'fp';

  /// What [SessionRepository.editsFingerprint] reads; null follows
  /// [liveFingerprint].
  String? liveEdits;
  late LooperRepository looper;
  late PerformanceRepository performance;
  late MixSettingsCoordinator mixSettings;
  late RecordingLog log;
  late FxChainPersistence fxPersistence;
  late SessionSettingsCoordinator captureSettings;
  late MixSettingsPersistence mixPersistence;
  late SettingsRepository settings;
  late FadeSettings fade;
  late StreamController<LooperState> looperStates;

  setUpAll(() {
    registerFallbackValue(const SessionRig());
    registerFallbackValue(const InputSetup.empty());
    registerFallbackValue(const SessionChains());
    registerFallbackValue(const SessionSettings());
    registerFallbackValue(_conversion);
    registerFallbackValue(<SessionId>{});
  });

  SessionSettingsCoordinator buildCapture({
    SessionTrackNamesPort? trackNames,
  }) => SessionSettingsCoordinator(
    trackNames: trackNames,
    fade: fade,
    looper: looper,
    mix: mixSettings,
    fx: fxPersistence,
    owners: SettingsOwners([_LengthOwner(looper), ...fade.owners]),
    tempo: _TempoOwner(),
    playback: _PlaybackOwner(looper),
    record: _RecordOwner(looper),
    timing: _TimingOwner(looper),
  );

  setUp(() async {
    liveFingerprint = 'fp';
    liveEdits = null;
    repository = _MockSessionRepository();
    when(repository.stopAudition).thenReturn(EngineResult.ok);
    when(repository.newSessionId).thenAnswer((_) async => 'new');
    when(repository.listFolders).thenAnswer((_) async => const []);
    when(
      () => repository.fingerprint(
        settings: any(named: 'settings'),
        chains: any(named: 'chains'),
      ),
    ).thenAnswer((_) => liveFingerprint);
    when(
      () => repository.editsFingerprint(
        settings: any(named: 'settings'),
        stopMuted: any(named: 'stopMuted'),
        chains: any(named: 'chains'),
      ),
    ).thenAnswer((_) => liveEdits ?? liveFingerprint);
    when(() => repository.releaseSessionId(any())).thenAnswer((_) async {});
    looper = _MockLooperRepository();
    performance = _MockPerformanceRepository();
    looperStates = StreamController<LooperState>.broadcast();
    when(() => looper.looperState).thenAnswer((_) => looperStates.stream);
    when(() => looper.sessionRevision).thenReturn(0);
    when(() => looper.recordRetryPending(any())).thenReturn(false);
    when(() => looper.stopMutedLanes).thenReturn(const {});
    when(() => looper.mixGeneration).thenReturn(0);
    when(() => looper.loopsFit(any(), freed: any(named: 'freed')))
        .thenReturn(true);
    addTearDown(looperStates.close);
    settings = SettingsRepository(store: FakeKeyValueStore());
    fade = FadeSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
      blocked: () => false,
      sessionBlocked: () => false,
    );
    await fade.load();
    addTearDown(fade.close);
    mixPersistence = SettingsMixPersistence(settings);
    // Default chain getters so the save path's _captureChains() has something
    // to read; individual tests override as needed.
    when(looper.allLaneChains).thenReturn(const {});
    when(() => looper.laneMuted(any(), any())).thenReturn(false);
    when(looper.allTrackChains).thenReturn(const {});
    when(looper.allOutputChains).thenReturn(const {});
    when(looper.allTracksChainEnvelope).thenReturn(const FxChainEnvelope());
    when(looper.allMonitors).thenReturn(const {});
    when(looper.allMonitorThrough).thenReturn(const {});
    when(() => looper.sessionTransport).thenReturn(const TransportState());
    when(() => looper.lengthSettingsSettled).thenReturn(true);
    when(() => looper.mixSettingsSettled).thenReturn(true);
    when(looper.settleBounce).thenAnswer((_) async {});
    when(() => looper.mixRecoveryRequired).thenReturn(false);
    when(() => looper.mixSettingsFailures)
        .thenAnswer((_) => const Stream.empty());
    when(() => looper.sessionRevision).thenReturn(0);
    when(() => looper.mixGeneration).thenReturn(0);
    when(() => looper.mixSettingsSnapshot).thenReturn(MixSettingsSnapshot());
    when(() => looper.inputSetup).thenReturn(const InputSetup.empty());
    when(looper.stopEngine).thenReturn(EngineResult.ok);
    when(() => looper.defaultRecordTiming).thenReturn(RecordTiming.immediately);
    when(() => looper.defaultOverdubDecay).thenReturn(0);
    when(() => looper.defaultOneShot).thenReturn(false);
    when(() => looper.trackRecordTimingOverrides).thenReturn(const {});
    when(() => looper.trackOverdubDecayOverrides).thenReturn(const {});
    when(() => looper.trackOneShotOverrides).thenReturn(const {});
    when(() => looper.trackLengthPresetOverrides).thenReturn(const {});
    when(() => looper.state).thenReturn(const LooperState());
    mixSettings = MixSettingsCoordinator(
      log: silentLog,
      repository: looper,
      persistence: mixPersistence,
      device: () => looper.state.status.deviceName,
    );
    fxPersistence = FxChainPersistence(looper: looper);
    addTearDown(fxPersistence.close);
    captureSettings = buildCapture();
    // open's auto-disarm-before-load orchestration; a no-op success by
    // default since nothing is armed in these tests.
    when(performance.disarmForSessionChange)
        .thenAnswer((_) async => EngineResult.ok);
  });

  SessionCubit build({SessionControls? controls, RecordingLog? log}) =>
      SessionCubit(
        controls: controls ?? SessionControls(),
        log: log?.sink ?? silentLog,
        guards: GuardRegistry(),
        captureSettings: captureSettings,
        fxPersistence: fxPersistence,
        settings: settings,
        repository: repository,
        looper: looper,
        performance: performance,
        mixSettings: mixSettings,
        mixPersistence: mixPersistence,
      );

  for (final accepted in [true, false]) {
    test('Save waits for a pending length receipt, and writes the requested '
        'value even when it ends owed; accepted=$accepted', () async {
      final settled = Completer<EngineResult>();
      when(() => looper.lengthSettingsSettled).thenReturn(false);
      when(() => looper.settleLengthSettings())
          .thenAnswer((_) => settled.future);
      when(repository.listSessions).thenAnswer((_) async => []);
      when(() => repository.bundlePathOf('new'))
          .thenAnswer((_) async => '/tmp/pending');
      when(
        () => repository.save(
          any(),
          chains: any(named: 'chains'),
          settings: any(named: 'settings'),
          name: any(named: 'name'),
          captureStillValid: any(named: 'captureStillValid'),
        ),
      ).thenAnswer((_) async => _session);
      final cubit = build();
      addTearDown(cubit.close);
      final save = cubit.saveAs('pending');
      await Future<void>.delayed(Duration.zero);
      verifyNever(
        () => repository.save(
          any(),
          chains: any(named: 'chains'),
          settings: any(named: 'settings'),
          name: any(named: 'name'),
          captureStillValid: any(named: 'captureStillValid'),
        ),
      );
      when(() => looper.sessionTransport)
          .thenReturn(const TransportState(defaultLengthPresetBars: 8));
      settled.complete(accepted ? EngineResult.ok : EngineResult.invalid);
      await save;
      // An owed value is the durable one: Save never refuses it.
      expect(cubit.state.status, SessionStatus.success);
      final settings =
          verify(
                () => repository.save(
                  '/tmp/pending',
                  chains: any(named: 'chains'),
                  settings: captureAny(named: 'settings'),
                  name: any(named: 'name'),
                  captureStillValid: any(named: 'captureStillValid'),
                ),
              ).captured.single
              as SessionSettings;
      expect(settings.defaultLengthPresetBars, 8);
    });
  }

  test(
    'session replacement supersedes pending save after successful settlement',
    () async {
      final settled = Completer<EngineResult>();
      when(() => looper.lengthSettingsSettled).thenReturn(false);
      when(() => looper.settleLengthSettings())
          .thenAnswer((_) => settled.future);
      when(repository.listSessions).thenAnswer((_) async => []);
      when(() => repository.bundlePathOf('new'))
          .thenAnswer((_) async => '/tmp/pending');
      final cubit = build();
      addTearDown(cubit.close);
      final save = cubit.saveAs('pending');
      await Future<void>.delayed(Duration.zero);
      verify(() => looper.settleLengthSettings()).called(1);
      when(() => looper.sessionRevision).thenReturn(1);
      settled.complete(EngineResult.ok);
      await save;
      expect(cubit.state.status, SessionStatus.failure);
      verifyNever(
        () => repository.save(
          any(),
          chains: any(named: 'chains'),
          settings: any(named: 'settings'),
          name: any(named: 'name'),
          captureStillValid: any(named: 'captureStillValid'),
        ),
      );
    },
  );

  test(
    'session save waits for confirmed mix and refuses a replaced rig',
    () async {
      final settled = Completer<EngineResult>();
      when(() => looper.mixSettingsSettled).thenReturn(false);
      when(() => looper.settleMixSettings()).thenAnswer((_) => settled.future);
      when(repository.listSessions).thenAnswer((_) async => []);
      when(() => repository.bundlePathOf('new'))
          .thenAnswer((_) async => '/tmp/mix');
      final cubit = build();
      addTearDown(cubit.close);

      final save = cubit.saveAs('mix');
      await Future<void>.delayed(Duration.zero);
      verify(() => looper.settleMixSettings()).called(1);
      verifyNever(
        () => repository.save(
          any(),
          chains: any(named: 'chains'),
          settings: any(named: 'settings'),
          name: any(named: 'name'),
          captureStillValid: any(named: 'captureStillValid'),
        ),
      );
      when(() => looper.sessionRevision).thenReturn(1);
      settled.complete(EngineResult.ok);
      await save;
      expect(cubit.state.status, SessionStatus.failure);
      verifyNever(
        () => repository.save(
          any(),
          chains: any(named: 'chains'),
          settings: any(named: 'settings'),
          name: any(named: 'name'),
          captureStillValid: any(named: 'captureStillValid'),
        ),
      );
    },
  );

  test('Save As keeps the invocation rig through catalog lookup', () async {
    final catalog = Completer<List<SessionSummary>>();
    when(repository.listSessions).thenAnswer((_) => catalog.future);
    when(() => repository.bundlePathOf('new'))
        .thenAnswer((_) async => '/tmp/new');
    final cubit = build();
    addTearDown(cubit.close);

    final save = cubit.saveAs('new');
    await Future<void>.delayed(Duration.zero);
    when(() => looper.sessionRevision).thenReturn(1);
    catalog.complete([]);
    await save;
    expect(cubit.state.status, SessionStatus.failure);
    verifyNever(
      () => repository.save(
        any(),
        chains: any(named: 'chains'),
        settings: any(named: 'settings'),
        name: any(named: 'name'),
        captureStillValid: any(named: 'captureStillValid'),
      ),
    );
    // The id was reserved before the refusal; giving it back keeps an empty
    // directory from listing as a folder.
    verify(() => repository.releaseSessionId('new')).called(1);
  });

  group('load failure classification', () {
    void stubRead(Object error) {
      when(() => repository.bundlePathOf(any()))
          .thenAnswer((_) async => '/root/x');
      when(
        () => repository.open(any(), liveSettings: any(named: 'liveSettings')),
      ).thenThrow(error);
    }

    blocTest<SessionCubit, SessionState>(
      'an Open that fails names the session it tried',
      setUp: () => stubRead(StateError('audio device must be running')),
      build: build,
      act: (cubit) => cubit.open('X'),
      skip: 1,
      expect: () => [
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.failure)
            .having((s) => s.failedSessionId, 'failed', 'X'),
      ],
    );

    blocTest<SessionCubit, SessionState>(
      'open rejects a newer version without replacing the open rig',
      setUp: () =>
          stubRead(const SessionUnsupportedVersion(version: 13, supported: 12)),
      build: build,
      seed: () => const SessionState(
        currentSessionId: 'Current',
        currentSessionName: 'Current',
      ),
      act: (cubit) => cubit.open('X'),
      expect: () => [
        const SessionState(
          status: SessionStatus.working,
          currentSessionId: 'Current',
          currentSessionName: 'Current',
        ),
        isA<SessionState>()
            .having((s) => s.status, 'status', SessionStatus.failure)
            .having((s) => s.error, 'error', SessionError.unsupportedVersion)
            .having((s) => s.currentSessionName, 'current', 'Current'),
      ],
      verify: (_) => verifyNever(() => looper.applySession(any())),
    );

    blocTest<SessionCubit, SessionState>(
      'open refuses an unconvertible older session untouched',
      setUp: () => stubRead(
        const SessionUnconvertible(version: 0, reason: 'older than schema 1'),
      ),
      build: build,
      act: (cubit) => cubit.open('X'),
      expect: () => [
        const SessionState(status: SessionStatus.working),
        isA<SessionState>()
            .having((s) => s.status, 'status', SessionStatus.failure)
            .having((s) => s.error, 'error', SessionError.unconvertible),
      ],
      verify: (_) {
        verifyNever(() => looper.applySession(any()));
        verifyNever(() => repository.commitConversion(any(), any()));
      },
    );

    blocTest<SessionCubit, SessionState>(
      'open classifies a quarter Sync track as a mode refusal (SEG-200)',
      setUp: () =>
          stubRead(const SessionModeMismatch(channel: 1, reason: 'a quarter')),
      build: build,
      act: (cubit) => cubit.open('X'),
      expect: () => [
        const SessionState(status: SessionStatus.working),
        isA<SessionState>()
            .having((s) => s.status, 'status', SessionStatus.failure)
            .having((s) => s.error, 'error', SessionError.modeMismatch)
            .having((s) => s.failedSessionId, 'failed', 'X'),
      ],
      verify: (_) => verifyNever(() => looper.applySession(any())),
    );

    blocTest<SessionCubit, SessionState>(
      'open with recordings to find applies nothing and lists them (SEG-58)',
      setUp: () => stubRead(const SessionAudioDamaged(repairRecordings)),
      build: build,
      act: (cubit) => cubit.open('X'),
      expect: () => [
        const SessionState(status: SessionStatus.working),
        isA<SessionState>()
            .having((s) => s.error, 'error', SessionError.audioDamaged)
            .having((s) => s.failedSessionId, 'failed', 'X')
            .having((s) => s.audioToRepair, 'recordings', repairRecordings),
      ],
      verify: (_) => verifyNever(() => looper.applySession(any())),
    );

    // The original of the copy 'X' is never named: only 'X' is.
    for (final (what, error, code) in <(String, Object, SessionError)>[
      (
        'has recordings to find',
        const SessionAudioDamaged(repairRecordings),
        SessionError.unknown,
      ),
      (
        'is from a newer version',
        const SessionUnsupportedVersion(version: 13, supported: 12),
        SessionError.unsupportedVersion,
      ),
    ]) {
      test('a copy that $what is deleted, and asks for nothing '
          '(SEG-58)', () async {
        stubRead(error);
        when(() => repository.deleteSession(any())).thenAnswer((_) async {});
        when(repository.listSessions).thenAnswer((_) async => const []);
        final cubit = build();
        addTearDown(cubit.close);

        await cubit.openCopy((id: 'X', conversion: null));

        expect(cubit.state.error, code);
        expect(cubit.state.failedSessionId, isNull);
        expect(cubit.state.audioToRepair, isEmpty);
        expect(cubit.state.currentSessionId, isNull);
        verify(() => repository.deleteSession('X')).called(1);
        verifyNever(() => looper.applySession(any()));
      });
    }

    blocTest<SessionCubit, SessionState>(
      'open classifies a corrupt overdub-layer stack',
      setUp: () => stubRead(
        const SessionCorruptLayers(
          channel: 0,
          lane: 0,
          reason: 'layer count mismatch',
        ),
      ),
      build: build,
      act: (cubit) => cubit.open('X'),
      expect: () => [
        const SessionState(status: SessionStatus.working),
        isA<SessionState>()
            .having((s) => s.status, 'status', SessionStatus.failure)
            .having((s) => s.error, 'error', SessionError.corruptLayers),
      ],
    );
  });

  group('named sessions', () {
    const summaries = [
      SessionSummary(id: 'A', name: 'A'),
      SessionSummary(id: 'B', name: 'B'),
    ];

    void stubCatalog({List<SessionSummary> list = summaries}) {
      when(() => repository.bundlePathOf(any()))
          .thenAnswer((inv) async => '/root/${inv.positionalArguments.first}');
      when(repository.listSessions).thenAnswer((_) async => list);
      when(
        () => repository.save(
          any(),
          chains: any(named: 'chains'),
          settings: any(named: 'settings'),
          name: any(named: 'name'),
          captureStillValid: any(named: 'captureStillValid'),
        ),
      ).thenAnswer((_) async => _session);
      when(
        () => repository.saveKeepingAudio(
          any(),
          chains: any(named: 'chains'),
          settings: any(named: 'settings'),
          name: any(named: 'name'),
          captureStillValid: any(named: 'captureStillValid'),
        ),
      ).thenAnswer((_) async => _session);
    }

    blocTest<SessionCubit, SessionState>(
      'audio load without processing refuses before disarm or storage',
      setUp: () {
        stubCatalog();
        mixPersistence = _WriteThenThrowPersistence();
        when(
          () =>
              repository.open(any(), liveSettings: any(named: 'liveSettings')),
        ).thenAnswer(
          _opened(
            (_) async => (
              session: const Session(
                sampleRate: 48000,
                channels: 1,
                baseLengthFrames: 128,
                tracks: [
                  SessionTrack(
                    fadeAmount: 1,
                    reversed: false,
                    channel: 0,
                    multiple: 1,
                    lengthFrames: 128,
                    lanes: [
                      SessionLane(
                        lane: 0,
                        volume: 1,
                        muted: false,
                        outputMask: 1,
                        inputChannel: 0,
                        layers: [SessionLayer(file: 'track0_lane0_L0.wav')],
                        history: TrackHistory.none,
                      ),
                    ],
                  ),
                ],
              ),
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: <(int, int), List<RecordedAudio>>{
                (0, 0): [RecordedSamples(Float32List(128))],
              },
            ),
          ),
        );
      },
      build: build,
      act: (cubit) => cubit.open('A'),
      verify: (cubit) {
        expect(cubit.state.status, SessionStatus.failure);
        expect(
          cubit.state.errorMessage,
          contains('audio device must be running'),
        );
        expect(
          (mixPersistence as _WriteThenThrowPersistence).durable,
          'previous mix',
        );
        expect((mixPersistence as _WriteThenThrowPersistence).restores, 0);
        verifyNever(performance.disarmForSessionChange);
        verifyNever(() => looper.applySession(any()));
        verifyNever(looper.blockStartForSessionBoot);
        verifyNever(looper.stopEngine);
        expect(fxPersistence.sessionTransitionActive, isFalse);
      },
    );

    for (final failBoot in [false, true]) {
      late _BootStore boot;
      var blocked = false;
      blocTest<SessionCubit, SessionState>(
        'boot admission remains held through persistence and retry '
        'fail=$failBoot',
        setUp: () {
          stubCatalog();
          blocked = false;
          boot = _BootStore()..fail = failBoot;
          settings = SettingsRepository(store: boot);
          when(looper.blockStartForSessionBoot)
              .thenAnswer((_) => blocked = true);
          when(looper.clearSessionBootStartBlock)
              .thenAnswer((_) => blocked = false);
          when(
            () => repository.open(
              any(),
              liveSettings: any(named: 'liveSettings'),
            ),
          ).thenAnswer(
            _opened(
              (_) async => (
                session: _session,
                heardStems: const <(int, int), List<RecordedAudio>>{},
                laneStems: <(int, int), List<RecordedAudio>>{},
              ),
            ),
          );
          when(() => looper.applySession(any())).thenAnswer((_) async {
            expect(blocked, isTrue);
          });
        },
        build: build,
        act: (cubit) async {
          final load = cubit.open('A');
          await boot.entered.future;
          expect(blocked, isTrue);
          expect(cubit.state.status, SessionStatus.working);
          boot.release.complete();
          await load;
          expect(blocked, failBoot);
          if (failBoot) {
            expect(cubit.state.bootRecoveryRequired, isTrue);
            verify(looper.stopEngine).called(1);
            boot.fail = false;
            await cubit.retryLoadedSession();
          }
        },
        verify: (cubit) {
          expect(blocked, isFalse);
          expect(cubit.state.outcome, SessionOutcome.loaded);
          verify(() => looper.applySession(any())).called(1);
          expect(fxPersistence.sessionTransitionActive, isFalse);
        },
      );
    }

    blocTest<SessionCubit, SessionState>(
      'an engine mode refusal at commit is the mode notice (SEG-200)',
      setUp: () {
        stubCatalog();
        when(
          () =>
              repository.open(any(), liveSettings: any(named: 'liveSettings')),
        ).thenAnswer(
          _opened(
            (_) async => (
              session: _session,
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: <(int, int), List<RecordedAudio>>{},
            ),
          ),
        );
        when(() => looper.applySession(any()))
            .thenThrow(const LooperModeMismatch('modeMismatch'));
      },
      build: build,
      act: (cubit) => cubit.open('A'),
      verify: (cubit) {
        expect(cubit.state.status, SessionStatus.failure);
        expect(cubit.state.error, SessionError.modeMismatch);
        expect(cubit.state.failedSessionId, 'A');
      },
    );

    blocTest<SessionCubit, SessionState>(
      'failed apply cancels its boot admission block',
      setUp: () {
        stubCatalog();
        when(
          () =>
              repository.open(any(), liveSettings: any(named: 'liveSettings')),
        ).thenAnswer(
          _opened(
            (_) async => (
              session: _session,
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: <(int, int), List<RecordedAudio>>{},
            ),
          ),
        );
        when(() => looper.applySession(any())).thenThrow(StateError('refused'));
      },
      build: build,
      act: (cubit) => cubit.open('A'),
      verify: (cubit) {
        expect(cubit.state.status, SessionStatus.failure);
        verifyInOrder([
          looper.blockStartForSessionBoot,
          () => looper.applySession(any()),
          looper.stopEngine,
          looper.clearSessionBootStartBlock,
        ]);
        expect(fxPersistence.sessionTransitionActive, isFalse);
      },
    );

    blocTest<SessionCubit, SessionState>(
      'a failed apply brings audio back, warm, on the config that ran '
      '(SEG-108)',
      setUp: () {
        log = RecordingLog();
        stubCatalog();
        when(
          () =>
              repository.open(any(), liveSettings: any(named: 'liveSettings')),
        ).thenAnswer(
          _opened(
            (_) async => (
              session: _session,
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: <(int, int), List<RecordedAudio>>{},
            ),
          ),
        );
        when(() => looper.applySession(any())).thenThrow(StateError('refused'));
        when(() => looper.lastEngineConfig).thenReturn(_engineConfig);
        when(() => looper.startEngine(_engineConfig, warmUp: true))
            .thenReturn(EngineResult.ok);
      },
      build: () => build(log: log),
      act: (cubit) => cubit.open('A'),
      verify: (cubit) {
        expect(cubit.state.status, SessionStatus.failure);
        expect(cubit.state.errorMessage, contains('refused'));
        expect(_errorLines(log), ['E session: apply failed']);
        expect(log.errors, [
          isA<StateError>().having((e) => e.message, 'message', 'refused'),
        ]);
        verifyInOrder([
          () => looper.applySession(any()),
          looper.stopEngine,
          looper.clearSessionBootStartBlock,
          () => looper.startEngine(_engineConfig, warmUp: true),
        ]);
        expect(fxPersistence.sessionTransitionActive, isFalse);
      },
    );

    test('an open is refused at its commit while an audio change is in '
        'flight, before anything changes (#1198)', () async {
      stubCatalog();
      when(() => repository.bundlePathOf(any()))
          .thenAnswer((_) async => '/root/A');
      when(
        () => repository.open(any(), liveSettings: any(named: 'liveSettings')),
      ).thenAnswer(
        (_) async => (
          bundle: (
            session: _session,
            heardStems: const <(int, int), List<RecordedAudio>>{},
            laneStems: <(int, int), List<RecordedAudio>>{},
          ),
          conversion: null,
        ),
      );
      final guards = GuardRegistry()
        ..enter(
          GuardKind.deviceChange,
          const GuardScope.internal(),
          purpose: 'audio apply',
        );
      final cubit = SessionCubit(
        controls: SessionControls(),
        log: silentLog,
        captureSettings: captureSettings,
        fxPersistence: fxPersistence,
        settings: settings,
        repository: repository,
        looper: looper,
        performance: performance,
        mixSettings: mixSettings,
        mixPersistence: mixPersistence,
        guards: guards,
      );
      addTearDown(cubit.close);

      await cubit.open('A');
      expect(cubit.state.status, SessionStatus.failure);
      expect(cubit.state.error, SessionError.busy);
      expect(cubit.state.refusedBy, GuardKind.deviceChange);
      // Counted like every other failure, so the Library shows it once.
      expect(cubit.state.failureCount, 1);
      verifyNever(performance.disarmForSessionChange);
      verifyNever(() => looper.applySession(any()));
      expect(fxPersistence.sessionTransitionActive, isFalse);
      expect(guards.active.single.kind, GuardKind.deviceChange);
    });

    test('an open holds the apply guard from its commit to its end '
        '(#1198)', () async {
      stubCatalog();
      when(() => repository.bundlePathOf(any()))
          .thenAnswer((_) async => '/root/A');
      when(
        () => repository.open(any(), liveSettings: any(named: 'liveSettings')),
      ).thenAnswer(
        (_) async => (
          bundle: (
            session: _session,
            heardStems: const <(int, int), List<RecordedAudio>>{},
            laneStems: <(int, int), List<RecordedAudio>>{},
          ),
          conversion: null,
        ),
      );
      final guards = GuardRegistry();
      final seenAtFinalize = <GuardKind>[];
      final seenAtApply = <GuardKind>[];
      when(performance.disarmForSessionChange).thenAnswer((_) async {
        seenAtFinalize.addAll(guards.active.map((o) => o.kind));
        return EngineResult.ok;
      });
      when(() => looper.applySession(any())).thenAnswer((_) async {
        seenAtApply.addAll(guards.active.map((o) => o.kind));
        // A take cannot start under an apply.
        expect(
          guards.blockers(GuardKind.capture, const GuardScope.internal()),
          isNotEmpty,
        );
      });
      final cubit = SessionCubit(
        controls: SessionControls(),
        log: silentLog,
        captureSettings: captureSettings,
        fxPersistence: fxPersistence,
        settings: settings,
        repository: repository,
        looper: looper,
        performance: performance,
        mixSettings: mixSettings,
        mixPersistence: mixPersistence,
        guards: guards,
      );
      addTearDown(cubit.close);

      await cubit.open('A');
      expect(seenAtFinalize, [GuardKind.sessionApply]);
      expect(seenAtApply, [GuardKind.sessionApply]);
      expect(guards.active, isEmpty);
    });

    test('load closes control admission before the catalog read', () async {
      stubCatalog();
      final read = Completer<SessionBundle>();
      final entered = Completer<void>();
      when(
        () => repository.open(any(), liveSettings: any(named: 'liveSettings')),
      ).thenAnswer(
        _opened((_) {
          entered.complete();
          return read.future;
        }),
      );
      final cubit = build();
      addTearDown(cubit.close);

      final load = cubit.open('A');
      expect(fxPersistence.sessionTransitionActive, isTrue);
      await entered.future;
      read.completeError(StateError('bundle unavailable'));
      await load;
      expect(cubit.state.status, SessionStatus.failure);
      expect(fxPersistence.sessionTransitionActive, isFalse);
      verifyNever(() => looper.applySession(any()));
    });

    test('Save As and Save capture the current desired settings', () async {
      stubCatalog();
      when(() => looper.sessionTransport).thenReturn(
        const TransportState(
          tempoBpm: 109,
          tempoSource: TempoSource.manual,
          tsNum: 3,
          tsDen: 8,
        ),
      );
      when(() => looper.defaultOneShot).thenReturn(true);
      when(() => looper.trackOneShotOverrides).thenReturn(const {2: false});
      when(() => looper.trackRecordTimingOverrides)
          .thenReturn(const {2: RecordTiming.bar});
      when(() => looper.trackOverdubDecayOverrides).thenReturn(const {2: 35});
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.saveAs('New');
      final first =
          verify(
                () => repository.save(
                  '/root/new',
                  chains: any(named: 'chains'),
                  settings: captureAny(named: 'settings'),
                  name: any(named: 'name'),
                  captureStillValid: any(named: 'captureStillValid'),
                ),
              ).captured.single
              as SessionSettings;
      expect(first.tempoBpm, 109);
      expect(first.tempoSource, TempoSource.manual);
      expect(first.tsNum, 3);
      expect(first.tsDen, 8);
      expect(first.defaultOneShot, isTrue);
      expect(first.trackOneShotOverrides, {2: false});
      expect(first.trackRecordTimingOverrides, {2: RecordTiming.bar});
      expect(first.trackOverdubDecayOverrides, {2: 35});

      when(() => looper.trackOneShotOverrides).thenReturn(const {});
      when(() => looper.trackRecordTimingOverrides).thenReturn(const {});
      when(() => looper.trackOverdubDecayOverrides).thenReturn(const {});
      await cubit.save();
      final second =
          verify(
                () => repository.save(
                  '/root/new',
                  chains: any(named: 'chains'),
                  settings: captureAny(named: 'settings'),
                  name: any(named: 'name'),
                  captureStillValid: any(named: 'captureStillValid'),
                ),
              ).captured.single
              as SessionSettings;
      expect(second.defaultOneShot, isTrue);
      expect(second.trackOneShotOverrides, isEmpty);
      expect(second.trackRecordTimingOverrides, isEmpty);
      expect(second.trackOverdubDecayOverrides, isEmpty);
    });

    test(
      'session load waits until an in-flight save has captured its rig',
      () async {
        final saveEntered = Completer<void>();
        final finishSave = Completer<Session>();
        final order = <String>[];
        when(repository.listSessions).thenAnswer((_) async => []);
        when(() => repository.bundlePathOf('new'))
            .thenAnswer((_) async => '/root/new');
        when(() => repository.bundlePathOf('B'))
            .thenAnswer((_) async => '/root/B');
        when(
          () => repository.save(
            '/root/new',
            chains: any(named: 'chains'),
            settings: any(named: 'settings'),
            name: any(named: 'name'),
            captureStillValid: any(named: 'captureStillValid'),
          ),
        ).thenAnswer((_) {
          order.add('save A');
          saveEntered.complete();
          return finishSave.future;
        });
        when(
          () => repository.open(
            '/root/B',
            liveSettings: any(named: 'liveSettings'),
          ),
        ).thenAnswer(
          _opened(
            (_) async => (
              session: _session,
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: <(int, int), List<RecordedAudio>>{},
            ),
          ),
        );
        when(() => looper.applySession(any())).thenAnswer((_) async {
          order.add('apply B');
        });
        final cubit = build();
        addTearDown(cubit.close);

        final save = cubit.saveAs('A');
        await saveEntered.future;
        final load = cubit.open('B');
        await Future<void>.delayed(Duration.zero);
        expect(order, ['save A']);
        verifyNever(() => looper.applySession(any()));

        finishSave.complete(_session);
        await save;
        await load;
        expect(order, ['save A', 'apply B']);
        expect(cubit.state.currentSessionName, 'B');
      },
    );

    for (final refuseRestore in [false, true]) {
      test('session write-then-throw restores or requires recovery '
          'refuseRestore=$refuseRestore', () async {
        final failing = _WriteThenThrowPersistence()
          ..refuseRestore = refuseRestore;
        mixPersistence = failing;
        mixSettings = MixSettingsCoordinator(
          log: silentLog,
          repository: looper,
          persistence: failing,
          device: () => looper.state.status.deviceName,
        );
        captureSettings = buildCapture();
        when(() => repository.bundlePathOf('B'))
            .thenAnswer((_) async => '/root/B');
        when(
          () => repository.open(
            '/root/B',
            liveSettings: any(named: 'liveSettings'),
          ),
        ).thenAnswer(
          _opened(
            (_) async => (
              session: _session,
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: <(int, int), List<RecordedAudio>>{},
            ),
          ),
        );
        when(repository.listSessions).thenAnswer((_) async => const []);
        final cubit = build();
        addTearDown(cubit.close);
        addTearDown(mixSettings.close);

        await cubit.open('B');

        expect(cubit.state.status, SessionStatus.failure);
        expect(cubit.state.currentSessionName, isNull);
        verifyNever(() => looper.applySession(any()));
        expect(failing.restores, 1);
        if (refuseRestore) {
          expect(failing.durable, 'incoming mix');
          expect(
            cubit.state.errorMessage,
            contains('Mix settings recovery required'),
          );
          failing.refuseRestore = false;
          expect((await mixSettings.recover()).isOk, isTrue);
        }
        expect(failing.durable, 'previous mix');
      });
    }

    blocTest<SessionCubit, SessionState>(
      'saveAs writes a new named session, sets it current, and refreshes',
      setUp: stubCatalog,
      build: build,
      act: (cubit) => cubit.saveAs('New'),
      expect: () => [
        isA<SessionState>().having(
          (s) => s.status,
          'st',
          SessionStatus.working,
        ),
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.success)
            .having((s) => s.outcome, 'outcome', SessionOutcome.savedAs)
            .having((s) => s.currentSessionId, 'id', 'new')
            .having((s) => s.currentSessionName, 'current', 'New')
            .having((s) => s.sessions, 'sessions', summaries),
      ],
      verify: (_) => verify(
        () => repository.save(
          '/root/new',
          chains: any(named: 'chains'),
          settings: any(named: 'settings'),
          name: any(named: 'name'),
          captureStillValid: any(named: 'captureStillValid'),
        ),
      ).called(1),
    );

    blocTest<SessionCubit, SessionState>(
      'saveAs rejects a duplicate slug with nameCollision, writing nothing',
      setUp: () => stubCatalog(
        list: const [SessionSummary(id: 'Taken', name: 'Taken')],
      ),
      build: build,
      act: (cubit) => cubit.saveAs('Taken!'), // folds to the existing "Taken"
      expect: () => [
        isA<SessionState>().having(
          (s) => s.status,
          'st',
          SessionStatus.working,
        ),
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.failure)
            .having((s) => s.error, 'error', SessionError.nameCollision),
      ],
      verify: (_) => verifyNever(
        () => repository.save(
          any(),
          chains: any(named: 'chains'),
          settings: any(named: 'settings'),
          name: any(named: 'name'),
          captureStillValid: any(named: 'captureStillValid'),
        ),
      ),
    );

    blocTest<SessionCubit, SessionState>(
      'saveAs accepts a name that differs from a saved one only by case, '
      'as the case-sensitive appliance always has',
      setUp: () => stubCatalog(
        list: const [SessionSummary(id: 'Song', name: 'Song')],
      ),
      build: build,
      act: (cubit) => cubit.saveAs('song'),
      expect: () => [
        isA<SessionState>().having(
          (s) => s.status,
          'st',
          SessionStatus.working,
        ),
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.success)
            .having((s) => s.currentSessionName, 'current', 'song'),
      ],
    );

    blocTest<SessionCubit, SessionState>(
      'save writes back to the open session with no prompt',
      setUp: stubCatalog,
      seed: () => const SessionState(
        currentSessionId: 'Open',
        currentSessionName: 'Open',
      ),
      build: build,
      act: (cubit) => cubit.save(),
      expect: () => [
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.working)
            .having((s) => s.currentSessionName, 'current', 'Open'),
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.success)
            .having((s) => s.outcome, 'outcome', SessionOutcome.saved)
            .having((s) => s.currentSessionName, 'current', 'Open'),
      ],
      verify: (_) => verify(
        () => repository.save(
          '/root/Open',
          chains: any(named: 'chains'),
          settings: any(named: 'settings'),
          name: any(named: 'name'),
          captureStillValid: any(named: 'captureStillValid'),
        ),
      ).called(1),
    );

    test('the state names the automatic name over its catalog', () {
      expect(const SessionState().nextAutomaticName, 'New session 1');
      expect(
        const SessionState(
          sessions: [
            SessionSummary(id: 'a', name: 'New session 1'),
            SessionSummary(id: 'b', name: 'new session 2'),
            SessionSummary(id: 'c', name: 'friday-set'),
          ],
        ).nextAutomaticName,
        'New session 3',
      );
    });

    blocTest<SessionCubit, SessionState>(
      'save with no open session saves under the next automatic name and '
      'makes it current (D4)',
      setUp: () {
        stubCatalog();
        when(() => repository.nextAutomaticName(any()))
            .thenAnswer((_) async => 'New session 2');
      },
      build: build,
      act: (cubit) => cubit.save(),
      skip: 1,
      expect: () => [
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.success)
            .having((s) => s.outcome, 'outcome', SessionOutcome.savedAs)
            .having((s) => s.currentSessionId, 'id', 'new')
            .having((s) => s.currentSessionName, 'name', 'New session 2'),
      ],
      verify: (_) {
        verify(
          () => repository.nextAutomaticName(SessionCubit.automaticNamePrefix),
        ).called(1);
        verify(
          () => repository.save(
            '/root/new',
            chains: any(named: 'chains'),
            settings: any(named: 'settings'),
            name: 'New session 2',
            captureStillValid: any(named: 'captureStillValid'),
          ),
        ).called(1);
      },
    );

    blocTest<SessionCubit, SessionState>(
      'a failed write-back reports saveFailed and leaves the open session '
      'and catalog as they were (19/05)',
      setUp: () {
        log = RecordingLog();
        stubCatalog();
        when(
          () => repository.save(
            any(),
            chains: any(named: 'chains'),
            settings: any(named: 'settings'),
            name: any(named: 'name'),
            captureStillValid: any(named: 'captureStillValid'),
          ),
        ).thenThrow(const FileSystemException('disk full'));
      },
      seed: () => const SessionState(
        currentSessionId: 'A',
        currentSessionName: 'A',
        sessions: summaries,
      ),
      build: () => build(log: log),
      act: (cubit) => cubit.save(),
      skip: 1,
      expect: () => [
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.failure)
            .having((s) => s.error, 'error', SessionError.saveFailed)
            .having((s) => s.currentSessionId, 'id', 'A')
            .having((s) => s.sessions, 'sessions', summaries),
      ],
      verify: (_) {
        expect(_errorLines(log), ['E session: save failed']);
        expect(log.errors, [
          isA<FileSystemException>().having(
            (e) => e.message,
            'message',
            'disk full',
          ),
        ]);
      },
    );

    blocTest<SessionCubit, SessionState>(
      'a failed Save as reports saveFailed, gives the id back and keeps the '
      'open session',
      setUp: () {
        stubCatalog();
        when(
          () => repository.save(
            any(),
            chains: any(named: 'chains'),
            settings: any(named: 'settings'),
            name: any(named: 'name'),
            captureStillValid: any(named: 'captureStillValid'),
          ),
        ).thenThrow(const FileSystemException('disk full'));
      },
      seed: () => const SessionState(
        currentSessionId: 'A',
        currentSessionName: 'A',
        sessions: summaries,
      ),
      build: build,
      act: (cubit) => cubit.saveAs('Fresh'),
      skip: 1,
      expect: () => [
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.failure)
            .having((s) => s.error, 'error', SessionError.saveFailed)
            .having((s) => s.currentSessionId, 'id', 'A'),
      ],
      verify: (_) => verify(() => repository.releaseSessionId('new')).called(1),
    );

    blocTest<SessionCubit, SessionState>(
      'a Save as whose catalog re-list fails after the write gives the id '
      'back, bundle and all, so a Retry is not refused its name (SEG-106)',
      setUp: () {
        stubCatalog();
        var lists = 0;
        when(repository.listSessions).thenAnswer((_) async {
          // The collision check reads the catalog first; the re-list after
          // the write is the one that fails.
          if (++lists == 2) throw const FileSystemException('Out of Memory');
          return summaries;
        });
      },
      build: build,
      act: (cubit) => cubit.saveAs('Fresh'),
      skip: 1,
      expect: () => [
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.failure)
            .having((s) => s.currentSessionId, 'id', isNull),
      ],
      verify: (_) => verify(() => repository.releaseSessionId('new')).called(1),
    );

    blocTest<SessionCubit, SessionState>(
      'open reads, applies through the looper, sets current, refreshes',
      setUp: () {
        stubCatalog();
        when(
          () =>
              repository.open(any(), liveSettings: any(named: 'liveSettings')),
        ).thenAnswer(
          _opened(
            (_) async => (
              session: _session,
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: <(int, int), List<RecordedAudio>>{},
            ),
          ),
        );
        when(() => looper.applySession(any())).thenAnswer((_) async {});
      },
      build: build,
      act: (cubit) => cubit.open('A'),
      expect: () => [
        isA<SessionState>().having(
          (s) => s.status,
          'st',
          SessionStatus.working,
        ),
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.working)
            .having((s) => s.currentSessionName, 'current', 'A')
            .having((s) => s.bootRecoveryRequired, 'boot debt', isTrue),
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.success)
            .having((s) => s.outcome, 'outcome', SessionOutcome.loaded)
            .having((s) => s.currentSessionId, 'id', 'A')
            .having((s) => s.currentSessionName, 'current', 'A')
            .having((s) => s.sessions, 'sessions', summaries),
      ],
      verify: (_) {
        verify(
          () => repository.open(
            '/root/A',
            liveSettings: any(named: 'liveSettings'),
          ),
        ).called(1);
        verify(() => looper.applySession(any())).called(1);
        verify(performance.disarmForSessionChange).called(1);
        verifyNever(() => repository.commitConversion(any(), any()));
      },
    );

    test('a copy whose settings could not be saved is loaded, so it is kept '
        '(SEG-58)', () async {
      stubCatalog();
      when(
        () => repository.open(any(), liveSettings: any(named: 'liveSettings')),
      ).thenAnswer(
        _opened(
          (_) async => (
            session: _session,
            heardStems: const <(int, int), List<RecordedAudio>>{},
            laneStems: <(int, int), List<RecordedAudio>>{},
          ),
        ),
      );
      when(() => looper.applySession(any())).thenAnswer((_) async {});
      final controls = _MockSessionControls();
      when(() => controls.commands).thenAnswer((_) => const Stream.empty());
      when(controls.sessionLoaded).thenThrow(StateError('boot'));
      final cubit = build(controls: controls);
      addTearDown(cubit.close);

      await cubit.openCopy((id: 'A', conversion: _conversion));

      expect(cubit.state.bootRecoveryRequired, isTrue);
      verifyNever(() => repository.deleteSession(any()));

      // Its older schema was converted as it was made; the player still
      // hears of what changed.
      when(controls.sessionLoaded).thenReturn(null);
      await cubit.retryLoadedSession();
      expect(cubit.state.status, SessionStatus.success);
      expect(
        cubit.state.conversion,
        SessionConversionNotice(
          fromVersion: _conversion.fromVersion,
          written: true,
          changes: _conversion.changes,
        ),
      );
      verifyNever(() => repository.commitConversion(any(), any()));
    });

    group('an older session', () {
      void stubConvertedOpen() {
        stubCatalog();
        when(
          () =>
              repository.open(any(), liveSettings: any(named: 'liveSettings')),
        ).thenAnswer(
          (_) async => (
            bundle: (
              session: _session,
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: <(int, int), List<RecordedAudio>>{},
            ),
            conversion: _conversion,
          ),
        );
        when(() => looper.applySession(any())).thenAnswer((_) async {});
      }

      blocTest<SessionCubit, SessionState>(
        'is written back after it applies and the player is told what changed',
        setUp: () {
          stubConvertedOpen();
          when(() => repository.commitConversion(any(), any()))
              .thenAnswer((_) async => true);
        },
        build: build,
        act: (cubit) => cubit.open('A'),
        skip: 2,
        expect: () => [
          isA<SessionState>()
              .having((s) => s.outcome, 'outcome', SessionOutcome.loaded)
              .having(
                (s) => s.conversion,
                'conversion',
                const SessionConversionNotice(
                  fromVersion: 7,
                  written: true,
                  changes: {SessionConversionChange.monitorLevelLowered},
                ),
              ),
        ],
        verify: (_) async {
          verifyInOrder([
            () => looper.applySession(any()),
            // Before any wait, so nothing recorded since passes for it.
            () => repository.noteOpened('A'),
            () => repository.commitConversion('/root/A', _conversion),
          ]);
          // The settings the old session never carried come from the
          // player's live owners.
          final live =
              verify(
                    () => repository.open(
                      '/root/A',
                      liveSettings: captureAny(named: 'liveSettings'),
                    ),
                  ).captured.single
                  as Future<SessionSettings> Function();
          expect((await live()).recDub, looper.sessionTransport.recDub);
        },
      );

      blocTest<SessionCubit, SessionState>(
        'that cannot be written back still loads, and says the original is '
        'unchanged',
        setUp: () {
          log = RecordingLog();
          stubConvertedOpen();
          when(() => repository.commitConversion(any(), any()))
              .thenThrow(const FileSystemException('read-only'));
        },
        build: () => build(log: log),
        act: (cubit) => cubit.open('A'),
        skip: 2,
        expect: () => [
          isA<SessionState>()
              .having((s) => s.status, 'st', SessionStatus.success)
              .having((s) => s.outcome, 'outcome', SessionOutcome.loaded)
              .having((s) => s.conversion?.written, 'written', isFalse),
        ],
        verify: (_) {
          const line =
              'W session conversion not written back: /root/A: '
              "FileSystemException: read-only, path = ''";
          expect(log.lines.where((line) => line.startsWith('W ')), [line]);
        },
      );

      blocTest<SessionCubit, SessionState>(
        'whose manifest changed before the write-back says nothing was written',
        setUp: () {
          stubConvertedOpen();
          when(() => repository.commitConversion(any(), any()))
              .thenAnswer((_) async => false);
        },
        build: build,
        act: (cubit) => cubit.open('A'),
        skip: 2,
        expect: () => [
          isA<SessionState>().having(
            (s) => s.conversion?.written,
            'written',
            isFalse,
          ),
        ],
      );

      blocTest<SessionCubit, SessionState>(
        'is not written back when it does not apply',
        setUp: () {
          stubConvertedOpen();
          when(() => looper.applySession(any()))
              .thenThrow(StateError('refused'));
        },
        build: build,
        act: (cubit) => cubit.open('A'),
        verify: (_) =>
            verifyNever(() => repository.commitConversion(any(), any())),
      );
    });

    group('Open preserves the outgoing rig (D7)', () {
      void stubOpen() {
        stubCatalog();
        when(
          () =>
              repository.open(any(), liveSettings: any(named: 'liveSettings')),
        ).thenAnswer(
          _opened(
            (_) => (
              session: _session,
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: <(int, int), List<RecordedAudio>>{},
            ),
          ),
        );
        when(() => looper.applySession(any())).thenAnswer((_) async {});
        when(() => repository.nextAutomaticName(any()))
            .thenAnswer((_) async => 'New session 3');
      }

      VerificationResult verifySavedTo(String path, {String? name}) => verify(
        () => repository.save(
          path,
          chains: any(named: 'chains'),
          settings: any(named: 'settings'),
          name: name ?? any(named: 'name'),
          captureStillValid: any(named: 'captureStillValid'),
        ),
      );

      void verifyNoSave() {
        verifyNever(
          () => repository.save(
            any(),
            chains: any(named: 'chains'),
            settings: any(named: 'settings'),
            name: any(named: 'name'),
            captureStillValid: any(named: 'captureStillValid'),
          ),
        );
        verifyNever(
          () => repository.saveKeepingAudio(
            any(),
            chains: any(named: 'chains'),
            settings: any(named: 'settings'),
            name: any(named: 'name'),
            captureStillValid: any(named: 'captureStillValid'),
          ),
        );
      }

      test('the target is read first, then a changed named rig is saved to '
          'its identity, then the target applied', () async {
        stubOpen();
        final cubit = build();
        addTearDown(cubit.close);
        cubit.emit(
          const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
        );
        await cubit.save();
        clearInteractions(repository);
        liveFingerprint = 'edited';

        await cubit.open('B');

        verifyInOrder([
          () => repository.open(
            '/root/B',
            liveSettings: any(named: 'liveSettings'),
          ),
          () => repository.saveKeepingAudio(
            '/root/A',
            chains: any(named: 'chains'),
            settings: any(named: 'settings'),
            name: 'A',
            captureStillValid: any(named: 'captureStillValid'),
          ),
          () => looper.applySession(any()),
        ]);
        expect(cubit.state.currentSessionId, 'B');
      });

      test('checkUnsavedChanges follows the rig, saves nothing and keeps '
          "the last action's result", () async {
        stubOpen();
        final cubit = build();
        addTearDown(cubit.close);
        cubit.emit(
          const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
        );
        await cubit.save();
        clearInteractions(repository);

        cubit.checkUnsavedChanges();
        expect(cubit.state.unsavedChanges, isFalse);
        const apart = (session: 'A', changes: 'New session 1');
        cubit.emit(
          cubit.state.copyWith(
            outcome: SessionOutcome.saved,
            savedApart: apart,
            takenName: 'taken',
          ),
        );
        final before = cubit.state;
        liveFingerprint = 'edited';
        cubit.checkUnsavedChanges();
        expect(cubit.state.unsavedChanges, isTrue);
        expect(cubit.state.status, before.status);
        expect(cubit.state.outcome, SessionOutcome.saved);
        expect(cubit.state.savedApart, apart);
        expect(cubit.state.takenName, 'taken');
        verifyNoSave();
      });

      group('followEdits (SEG-193)', () {
        setUp(() {
          liveEdits = 'edits';
          when(() => looper.state).thenReturn(
            const LooperState(status: EngineStatus(isConnected: true)),
          );
        });

        Future<SessionCubit> saved() async {
          stubOpen();
          final cubit = build();
          addTearDown(cubit.close);
          cubit.emit(
            const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
          );
          await cubit.save();
          clearInteractions(repository);
          return cubit;
        }

        bool looked(SessionCubit cubit) {
          cubit.followEdits();
          return cubit.state.edited;
        }

        /// The next write runs [then] while it is on its way to the disk.
        void duringWrite(void Function() then) =>
            when(
              () => repository.save(
                any(),
                chains: any(named: 'chains'),
                settings: any(named: 'settings'),
                name: any(named: 'name'),
                captureStillValid: any(named: 'captureStillValid'),
              ),
            ).thenAnswer((_) async {
              then();
              return const Session(
                sampleRate: 48000,
                channels: 2,
                baseLengthFrames: 0,
                tracks: [],
              );
            });

        test('marks an edit, a save clears it, and it saves nothing', () async {
          final cubit = await saved();
          expect(looked(cubit), isFalse);
          final before = cubit.state;
          liveFingerprint = liveEdits = 'edited';
          expect(looked(cubit), isTrue);
          expect(cubit.state.outcome, before.outcome);
          expect(cubit.state.unsavedChanges, isFalse);
          verifyNoSave();
          await cubit.save();
          expect(cubit.state.edited, isFalse);
          expect(looked(cubit), isFalse);
        });

        test('an edit taken back is no longer marked', () async {
          final cubit = await saved();
          liveFingerprint = liveEdits = 'edited';
          expect(looked(cubit), isTrue);
          liveFingerprint = 'fp';
          liveEdits = 'edits';
          expect(looked(cubit), isFalse);
        });

        test('what a save writes and no edit changed is not marked', () async {
          final cubit = await saved();
          // Stop muted a track, or an input trim moved.
          liveFingerprint = 'other';
          expect(looked(cubit), isFalse);
        });

        test("a save after the player's own mute took the place of Stop's "
            'leaves no mark', () async {
          final cubit = await saved();
          // Stop's mute, saved.
          liveFingerprint = 'muted';
          await cubit.save();
          expect(looked(cubit), isFalse);
          // The same mute as the player's: the save writes the same.
          liveEdits = 'player muted';
          await cubit.save();
          expect(looked(cubit), isFalse);
          // What is compared from here on is the last save's.
          liveFingerprint = 'unmuted';
          liveEdits = 'edits';
          expect(looked(cubit), isTrue);
        });

        test('Stop or a trim while the save is written does not mark, and an '
            'edit there does', () async {
          final cubit = await saved();
          duringWrite(() => liveFingerprint = 'stopped');
          await cubit.save();
          expect(looked(cubit), isFalse);
          duringWrite(() => liveFingerprint = liveEdits = 'edited');
          await cubit.save();
          expect(looked(cubit), isTrue);
        });

        test('an Open that cannot take the fingerprint is marked until a '
            'save', () async {
          final cubit = await saved();
          when(() => looper.applySession(any())).thenAnswer((_) async {
            when(
              () => repository.fingerprint(
                settings: any(named: 'settings'),
                chains: any(named: 'chains'),
              ),
            ).thenThrow(StateError('not now'));
          });
          await cubit.open('B');
          expect(cubit.state.status, SessionStatus.success);
          expect(cubit.state.currentSessionId, 'B');
          expect(cubit.state.edited, isTrue);
          expect(looked(cubit), isTrue);

          when(
            () => repository.fingerprint(
              settings: any(named: 'settings'),
              chains: any(named: 'chains'),
            ),
          ).thenAnswer((_) => liveFingerprint);
          expect(looked(cubit), isTrue, reason: 'it may hold edits by now');
          await cubit.save();
          expect(cubit.state.edited, isFalse);
          expect(looked(cubit), isFalse);
        });

        test("the outgoing session's mark never shows on the opened one, even "
            'when its boot fails', () async {
          final boot = _BootStore();
          boot.release.complete();
          settings = SettingsRepository(store: boot);
          final cubit = await saved();
          liveFingerprint = liveEdits = 'edited';
          expect(looked(cubit), isTrue);
          boot.fail = true;
          final marks = <bool>[];
          final states = cubit.stream
              .where((state) => state.currentSessionId == 'B')
              .listen((state) => marks.add(state.edited));
          await cubit.open('B');
          await pumpEventQueue();
          await states.cancel();
          expect(cubit.state.error, SessionError.bootPersistence);
          expect(marks, isNotEmpty);
          expect(marks, everyElement(isFalse));
        });

        test(
          'keeps its answer while the mix settles or audio is stopped',
          () async {
            final cubit = await saved();
            liveFingerprint = liveEdits = 'edited';
            when(() => looper.mixSettingsSettled).thenReturn(false);
            expect(looked(cubit), isFalse);
            when(() => looper.mixSettingsSettled).thenReturn(true);
            when(() => looper.state).thenReturn(const LooperState());
            expect(looked(cubit), isFalse);
            when(() => looper.state).thenReturn(
              const LooperState(status: EngineStatus(isConnected: true)),
            );
            expect(looked(cubit), isTrue);
          },
        );
      });

      test('during a save the session counts as changed, and the save clears '
          'it', () async {
        stubOpen();
        final cubit = build();
        addTearDown(cubit.close);
        cubit.emit(
          const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
        );
        await cubit.save();
        // Another save, slow on disk.
        final held = Completer<void>();
        when(() => repository.listSessions()).thenAnswer((_) async {
          await held.future;
          return const [];
        });
        final saving = cubit.save();
        cubit.checkUnsavedChanges();
        expect(cubit.state.unsavedChanges, isTrue);
        held.complete();
        await saving;
        await pumpEventQueue();
        expect(cubit.state.unsavedChanges, isFalse);

        liveFingerprint = 'edited';
        cubit.checkUnsavedChanges();
        expect(cubit.state.unsavedChanges, isTrue);
        await cubit.save();
        expect(cubit.state.unsavedChanges, isFalse);
      });

      test('a mix that is not settled, or needs recovery, counts as changed '
          'until it is', () async {
        stubOpen();
        final cubit = build();
        addTearDown(cubit.close);
        await cubit.save();
        bool changed() {
          cubit.checkUnsavedChanges();
          return cubit.state.unsavedChanges;
        }

        expect(changed(), isFalse);
        when(() => looper.mixSettingsSettled).thenReturn(false);
        expect(changed(), isTrue, reason: 'its receipt is not in');
        when(() => looper.mixSettingsSettled).thenReturn(true);
        expect(changed(), isFalse);
        when(() => looper.mixRecoveryRequired).thenReturn(true);
        expect(changed(), isTrue, reason: 'it awaits recovery');
        when(() => looper.mixRecoveryRequired).thenReturn(false);
        expect(changed(), isFalse);
      });

      test('a rig that cannot be compared counts as changed', () async {
        stubOpen();
        final cubit = build();
        addTearDown(cubit.close);
        cubit.checkUnsavedChanges();
        expect(cubit.state.unsavedChanges, isTrue);

        await cubit.save();
        when(
          () => repository.fingerprint(
            settings: any(named: 'settings'),
            chains: any(named: 'chains'),
          ),
        ).thenThrow(StateError('awaiting recovery'));
        cubit.checkUnsavedChanges();
        expect(cubit.state.unsavedChanges, isTrue);
      });

      test('an unchanged named rig is not saved again', () async {
        stubOpen();
        final cubit = build();
        addTearDown(cubit.close);
        cubit.emit(
          const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
        );
        await cubit.save();
        clearInteractions(repository);

        await cubit.open('B');

        verifyNoSave();
        verify(
          () => repository.open(
            '/root/B',
            liveSettings: any(named: 'liveSettings'),
          ),
        ).called(1);
      });

      test(
        'an unnamed rig with any edit is saved as the next New session',
        () async {
          stubOpen();
          final cubit = build();
          addTearDown(cubit.close);
          await cubit.recordBaseline();
          liveFingerprint = 'an effect was added';

          await cubit.open('B');

          verify(
            () =>
                repository.nextAutomaticName(SessionCubit.automaticNamePrefix),
          ).called(1);
          verifySavedTo('/root/new', name: 'New session 3').called(1);
          expect(cubit.state.currentSessionId, 'B');
        },
      );

      test('a fresh untouched rig writes nothing', () async {
        stubOpen();
        final cubit = build();
        addTearDown(cubit.close);
        await cubit.recordBaseline();

        await cubit.open('B');

        verifyNoSave();
        verifyNever(() => repository.nextAutomaticName(any()));
      });

      test('the opened session becomes the reference: opening another while '
          'it is unchanged saves nothing', () async {
        stubOpen();
        // Applying A makes the live rig A's, which differs from the baseline.
        when(() => looper.applySession(any())).thenAnswer((_) async {
          liveFingerprint = 'A as opened';
        });
        final cubit = build();
        addTearDown(cubit.close);
        await cubit.recordBaseline();
        await cubit.open('A');
        clearInteractions(repository);

        await cubit.open('B');

        verifyNoSave();
      });

      test(
        'a failed preservation applies nothing and says the save failed',
        () async {
          stubOpen();
          final cubit = build();
          addTearDown(cubit.close);
          cubit.emit(
            const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
          );
          await cubit.save();
          liveFingerprint = 'edited';
          when(
            () => repository.saveKeepingAudio(
              any(),
              chains: any(named: 'chains'),
              settings: any(named: 'settings'),
              name: any(named: 'name'),
              captureStillValid: any(named: 'captureStillValid'),
            ),
          ).thenThrow(const FileSystemException('disk full'));

          await cubit.open('B');

          expect(cubit.state.status, SessionStatus.failure);
          expect(cubit.state.error, SessionError.saveFailed);
          expect(cubit.state.currentSessionId, 'A');
          verifyNever(() => looper.applySession(any()));
        },
      );

      group(
        'when the rig holds less audio than the open session (SEG-138)',
        () {
          const apart = (session: 'A', changes: 'New session 3');

          Future<SessionCubit> withLessAudio() async {
            stubOpen();
            when(
              () => repository.saveKeepingAudio(
                '/root/A',
                chains: any(named: 'chains'),
                settings: any(named: 'settings'),
                name: any(named: 'name'),
                captureStillValid: any(named: 'captureStillValid'),
              ),
            ).thenAnswer((_) async => null);
            final cubit = build();
            addTearDown(cubit.close);
            cubit.emit(
              const SessionState(
                currentSessionId: 'A',
                currentSessionName: 'A',
              ),
            );
            await cubit.save();
            clearInteractions(repository);
            liveFingerprint = 'cleared';
            return cubit;
          }

          test('it is saved as the next New session, and the outcome names '
              'both', () async {
            final cubit = await withLessAudio();

            await cubit.open('B');

            verifySavedTo('/root/new', name: 'New session 3').called(1);
            expect(cubit.state.outcome, SessionOutcome.loaded);
            expect(cubit.state.currentSessionId, 'B');
            expect(cubit.state.savedApart, apart);
          });

          test('an Open that fails after it names both, and the new session is '
              'current', () async {
            final cubit = await withLessAudio();
            when(() => looper.applySession(any()))
                .thenThrow(StateError('refused'));

            await cubit.open('B');

            expect(cubit.state.status, SessionStatus.failure);
            expect(cubit.state.currentSessionName, 'New session 3');
            expect(cubit.state.savedApart, apart);
          });

          test('an Open whose boot settings failed names both once a retry '
              'lands', () async {
            final boot = _BootStore()..fail = true;
            boot.release.complete();
            settings = SettingsRepository(store: boot);
            final cubit = await withLessAudio();
            await cubit.open('B');
            expect(cubit.state.error, SessionError.bootPersistence);
            boot.fail = false;

            await cubit.retryLoadedSession();

            expect(cubit.state.outcome, SessionOutcome.loaded);
            expect(cubit.state.savedApart, apart);
          });
        },
      );

      test('a refused target saves nothing, keeps the current session, and '
          "keeps the player's arms (#1178 Part 4 lows review, 1)", () async {
        stubOpen();
        when(
          () => repository.open(
            '/root/B',
            liveSettings: any(named: 'liveSettings'),
          ),
        ).thenThrow(
          const SessionUnsupportedVersion(version: 13, supported: 12),
        );
        final cubit = build();
        addTearDown(cubit.close);
        await cubit.recordBaseline();
        liveFingerprint = 'edited';

        when(() => looper.state).thenReturn(
          LooperState(
            tracks: [
              const Track(state: TrackState.stopped, lengthFrames: 48000),
              const Track(channel: 1, pending: true),
              for (var c = 2; c < 8; c++) Track(channel: c),
            ],
          ),
        );

        await cubit.open('B');

        expect(cubit.state.status, SessionStatus.failure);
        expect(cubit.state.error, SessionError.unsupportedVersion);
        expect(cubit.state.currentSessionId, isNull);
        verifyNoSave();
        verifyNever(() => looper.cancelArm(channel: any(named: 'channel')));
        verifyNever(looper.cancelCountIn);
        verifyNever(() => looper.applySession(any()));
      });

      test('with no baseline a rig without audio is not saved', () async {
        stubOpen();
        final cubit = build();
        addTearDown(cubit.close);

        await cubit.open('B');

        verifyNoSave();
      });

      test('with no baseline a rig holding audio is saved', () async {
        stubOpen();
        when(() => looper.state).thenReturn(
          LooperState(
            tracks: [
              const Track(state: TrackState.stopped, lengthFrames: 48000),
              for (var c = 1; c < 8; c++) Track(channel: c),
            ],
          ),
        );
        when(() => looper.laneCount(any())).thenReturn(1);
        final cubit = build();
        addTearDown(cubit.close);

        await cubit.open('B');

        verifySavedTo('/root/new', name: 'New session 3').called(1);
      });

      test('opening the current session does nothing', () async {
        stubOpen();
        final cubit = build();
        addTearDown(cubit.close);
        cubit.emit(
          const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
        );
        final before = cubit.state;

        await cubit.open('A');

        expect(cubit.state, before);
        verifyNever(
          () =>
              repository.open(any(), liveSettings: any(named: 'liveSettings')),
        );
        verifyNoSave();
      });

      test('the baseline is taken once', () async {
        stubOpen();
        final cubit = build();
        addTearDown(cubit.close);
        await cubit.recordBaseline();
        liveFingerprint = 'edited';
        await cubit.recordBaseline();

        await cubit.open('B');

        verifySavedTo('/root/new').called(1);
      });

      group('a take in progress (D8)', () {
        LooperState rig(TrackState track1) => LooperState(
          tracks: [
            const Track(state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 1, state: track1, lengthFrames: 24000),
            for (var c = 2; c < 8; c++) Track(channel: c),
          ],
        );

        for (final capture in [TrackState.recording, TrackState.overdubbing]) {
          test('once the target is read, a ${capture.name} take is ended, '
              'then saved with the rig', () async {
            stubOpen();
            var live = rig(capture);
            when(() => looper.state).thenAnswer((_) => live);
            when(() => looper.laneCount(any())).thenReturn(1);
            when(() => looper.stopRecordControl(channel: any(named: 'channel')))
                .thenAnswer((_) {
                  live = rig(TrackState.playing);
                  return EngineResult.ok;
                });
            final cubit = build();
            addTearDown(cubit.close);
            cubit.emit(
              const SessionState(
                currentSessionId: 'A',
                currentSessionName: 'A',
              ),
            );
            await cubit.save();
            clearInteractions(repository);
            liveFingerprint = 'the take';

            await cubit.open('B');

            verifyInOrder([
              () => repository.open(
                '/root/B',
                liveSettings: any(named: 'liveSettings'),
              ),
              () => looper.stopRecordControl(channel: 1),
              () => repository.saveKeepingAudio(
                '/root/A',
                chains: any(named: 'chains'),
                settings: any(named: 'settings'),
                name: 'A',
                captureStillValid: any(named: 'captureStillValid'),
              ),
            ]);
            verifyNever(() => looper.stopRecordControl(channel: 0));
            expect(cubit.state.currentSessionId, 'B');
          });
        }

        test('a Record that waits for a Clear is called off before the '
            'outgoing rig is saved', () async {
          stubOpen();
          var waiting = true;
          when(() => looper.state).thenReturn(
            LooperState(
              tracks: [for (var c = 0; c < 8; c++) Track(channel: c)],
            ),
          );
          when(() => looper.laneCount(any())).thenReturn(1);
          when(() => looper.recordRetryPending(3)).thenAnswer((_) => waiting);
          when(() => looper.cancelArm(channel: 3)).thenAnswer((_) {
            waiting = false;
            return EngineResult.ok;
          });
          final cubit = build();
          addTearDown(cubit.close);

          await cubit.open('B');

          verify(() => looper.cancelArm(channel: 3)).called(1);
          expect(cubit.state.currentSessionId, 'B');
        });

        test('an arm waiting for its boundary, and a Count-in, are withdrawn '
            'before the outgoing rig is saved (review D-1)', () async {
          stubOpen();
          var live = LooperState(
            tracks: [
              const Track(state: TrackState.playing, lengthFrames: 48000),
              const Track(channel: 1, pending: true),
              const Track(
                channel: 2,
                pendingLaunch: PendingLaunchAction.record,
              ),
              for (var c = 3; c < 8; c++) Track(channel: c),
            ],
          );
          when(() => looper.state).thenAnswer((_) => live);
          when(() => looper.laneCount(any())).thenReturn(1);
          when(() => looper.cancelArm(channel: any(named: 'channel')))
              .thenReturn(EngineResult.ok);
          when(looper.cancelCountIn).thenAnswer((_) {
            // The engine has taken both withdrawals by its next block.
            live = LooperState(
              tracks: [
                const Track(state: TrackState.playing, lengthFrames: 48000),
                for (var c = 1; c < 8; c++) Track(channel: c),
              ],
            );
            return EngineResult.ok;
          });
          final cubit = build();
          addTearDown(cubit.close);
          cubit.emit(
            const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
          );
          await cubit.save();
          clearInteractions(repository);
          liveFingerprint = 'changed';

          await cubit.open('B');

          verifyInOrder([
            () => looper.cancelArm(channel: 1),
            looper.cancelCountIn,
            () => repository.saveKeepingAudio(
              '/root/A',
              chains: any(named: 'chains'),
              settings: any(named: 'settings'),
              name: 'A',
              captureStillValid: any(named: 'captureStillValid'),
            ),
          ]);
          verifyNever(() => looper.cancelArm(channel: 0));
          verifyNever(
            () => looper.stopRecordControl(channel: any(named: 'channel')),
          );
          expect(cubit.state.currentSessionId, 'B');
        });

        test('an arm that is not withdrawn in time refuses the Open', () async {
          stubOpen();
          when(() => looper.state).thenReturn(
            LooperState(
              tracks: [
                const Track(pending: true),
                for (var c = 1; c < 8; c++) Track(channel: c),
              ],
            ),
          );
          when(() => looper.cancelArm(channel: any(named: 'channel')))
              .thenReturn(EngineResult.ok);
          final cubit = SessionCubit(
            controls: SessionControls(),
            log: silentLog,
            captureSettings: captureSettings,
            fxPersistence: fxPersistence,
            settings: settings,
            repository: repository,
            looper: looper,
            performance: performance,
            mixSettings: mixSettings,
            mixPersistence: mixPersistence,
            guards: GuardRegistry(),
            captureEndTimeout: const Duration(milliseconds: 20),
          );
          addTearDown(cubit.close);
          cubit.emit(
            const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
          );

          await cubit.open('B');

          expect(cubit.state.error, SessionError.captureInProgress);
          verifyNoSave();
        });

        test('a take that does not end in time refuses the Open and changes '
            'nothing', () async {
          stubOpen();
          when(() => looper.state).thenReturn(rig(TrackState.recording));
          when(() => looper.stopRecordControl(channel: any(named: 'channel')))
              .thenReturn(EngineResult.ok);
          final cubit = SessionCubit(
            controls: SessionControls(),
            log: silentLog,
            captureSettings: captureSettings,
            fxPersistence: fxPersistence,
            settings: settings,
            repository: repository,
            looper: looper,
            performance: performance,
            mixSettings: mixSettings,
            mixPersistence: mixPersistence,
            guards: GuardRegistry(),
            captureEndTimeout: const Duration(milliseconds: 20),
          );
          addTearDown(cubit.close);
          cubit.emit(
            const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
          );

          await cubit.open('B');

          expect(cubit.state.status, SessionStatus.failure);
          expect(cubit.state.error, SessionError.captureInProgress);
          expect(cubit.state.currentSessionId, 'A');
          verifyNoSave();
          verifyNever(() => looper.applySession(any()));
        });
      });
    });

    group('New session (plan D9)', () {
      /// The order the seams below are reached in.
      late List<String> events;

      /// The rigs the looper was asked to apply.
      late List<SessionRig> applied;

      void stubNewLoop() {
        events = [];
        applied = [];
        stubCatalog();
        when(
          () => repository.liveSession(
            settings: any(named: 'settings'),
            chains: any(named: 'chains'),
          ),
        ).thenAnswer((_) {
          events.add('capture');
          return const Session(
            name: 'A',
            sampleRate: 48000,
            channels: 1,
            baseLengthFrames: 96000,
            tracks: [],
            tempoBpm: 96,
            tempoSource: TempoSource.manual,
            tsNum: 7,
            tsDen: 8,
            loopBars: 4,
            looperMode: LooperMode.sync,
            primaryTrack: 2,
            countInBars: 2,
            trackLevels: {0: 0.5},
          );
        });
        when(() => looper.applySession(any())).thenAnswer((inv) async {
          events.add('apply');
          applied.add(inv.positionalArguments.first as SessionRig);
        });
        when(() => repository.nextAutomaticName(any()))
            .thenAnswer((_) async => 'New session 3');
      }

      VerificationResult verifySavedTo(String path, {String? name}) => verify(
        () => repository.save(
          path,
          chains: any(named: 'chains'),
          settings: any(named: 'settings'),
          name: name ?? any(named: 'name'),
          captureStillValid: any(named: 'captureStillValid'),
        ),
      );

      VerificationResult verifyPreservedTo(String path, {String? name}) =>
          verify(
            () => repository.saveKeepingAudio(
              path,
              chains: any(named: 'chains'),
              settings: any(named: 'settings'),
              name: name ?? any(named: 'name'),
              captureStillValid: any(named: 'captureStillValid'),
            ),
          );

      void stubAudioInRig() {
        when(() => looper.state).thenReturn(
          LooperState(
            tracks: [
              const Track(state: TrackState.stopped, lengthFrames: 48000),
              for (var c = 1; c < 8; c++) Track(channel: c),
            ],
          ),
        );
        when(() => looper.laneCount(any())).thenReturn(1);
      }

      SessionCubit buildWithPedals({required void Function() onLoaded}) =>
          SessionCubit(
            log: silentLog,
            guards: GuardRegistry(),
            captureSettings: captureSettings,
            fxPersistence: fxPersistence,
            settings: settings,
            repository: repository,
            looper: looper,
            performance: performance,
            mixSettings: mixSettings,
            mixPersistence: mixPersistence,
            controls: _controls(
              loaded: onLoaded,
              release: () => events.add('release'),
              newSession: () => events.add('new session'),
            ),
          );

      test('applies the empty rig with the live settings, then saves it as '
          'the next New session, which becomes current', () async {
        stubNewLoop();
        final cubit = build();
        addTearDown(cubit.close);
        await cubit.recordBaseline();

        await cubit.newLoop();

        final rig = applied.single;
        expect(rig.tracks, isEmpty);
        expect(rig.baseLengthFrames, 0);
        expect(rig.loopBars, 0);
        expect(rig.primaryTrack, -1);
        expect(rig.tempoBpm, 96);
        expect((rig.tsNum, rig.tsDen), (7, 8));
        expect(rig.looperMode, LooperMode.sync);
        expect(rig.countInBars, 2);
        expect(rig.trackLevels, {0: 0.5});
        verifyInOrder([
          () => looper.applySession(any()),
          () => repository.save(
            '/root/new',
            chains: any(named: 'chains'),
            settings: any(named: 'settings'),
            name: 'New session 3',
            captureStillValid: any(named: 'captureStillValid'),
          ),
        ]);
        expect(cubit.state.status, SessionStatus.success);
        expect(cubit.state.outcome, SessionOutcome.newLoop);
        expect(cubit.state.currentSessionId, 'new');
        expect(cubit.state.currentSessionName, 'New session 3');
        expect(cubit.state.sessions, summaries);
      });

      test('asked to announce it, the outcome carries the name the changed '
          'outgoing session was saved under, and none when nothing was saved '
          '(#1910)', () async {
        stubNewLoop();
        final cubit = build();
        addTearDown(cubit.close);
        cubit.emit(
          const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
        );
        await cubit.save();
        liveFingerprint = 'an overdub';

        await cubit.newLoop(announceKept: true);

        expect(cubit.state.outcome, SessionOutcome.newLoop);
        expect(cubit.state.keptSessionName, 'A');

        // The new session is untouched: nothing is saved, nothing is said.
        await cubit.newLoop(announceKept: true);

        expect(cubit.state.outcome, SessionOutcome.newLoop);
        expect(cubit.state.keptSessionName, isNull);
      });

      test('ends a Library Listen preview before anything else, whoever '
          'asked (#1910)', () async {
        stubNewLoop();
        final cubit = build();
        addTearDown(cubit.close);
        await cubit.recordBaseline();

        await cubit.newLoop(announceKept: true);

        verifyInOrder([
          repository.stopAudition,
          () => looper.applySession(any()),
        ]);
      });

      test('asked to announce it, a new session that started but could not be '
          'saved still carries the name it kept (#1910)', () async {
        stubNewLoop();
        final cubit = build();
        addTearDown(cubit.close);
        cubit.emit(
          const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
        );
        await cubit.save();
        liveFingerprint = 'an overdub';
        when(
          () => repository.save(
            '/root/new',
            chains: any(named: 'chains'),
            settings: any(named: 'settings'),
            name: any(named: 'name'),
            captureStillValid: any(named: 'captureStillValid'),
          ),
        ).thenThrow(const FileSystemException('disk full'));

        await cubit.newLoop(announceKept: true);

        expect(cubit.state.error, SessionError.newLoopNotSaved);
        expect(cubit.state.currentSessionName, 'New session 3');
        expect(cubit.state.keptSessionName, 'A');
      });

      test('not asked, as from the Library sheet, the outcome carries no '
          'name', () async {
        stubNewLoop();
        final cubit = build();
        addTearDown(cubit.close);
        cubit.emit(
          const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
        );
        await cubit.save();
        liveFingerprint = 'an overdub';

        await cubit.newLoop();

        verifySavedTo('/root/A', name: 'A');
        expect(cubit.state.outcome, SessionOutcome.newLoop);
        expect(cubit.state.keptSessionName, isNull);
      });

      test('a take in progress is ended and saved before the clear', () async {
        stubNewLoop();
        LooperState rig(TrackState track1) => LooperState(
          tracks: [
            const Track(state: TrackState.playing, lengthFrames: 48000),
            Track(channel: 1, state: track1, lengthFrames: 24000),
            for (var c = 2; c < 8; c++) Track(channel: c),
          ],
        );
        var live = rig(TrackState.recording);
        when(() => looper.state).thenAnswer((_) => live);
        when(() => looper.laneCount(any())).thenReturn(1);
        when(() => looper.stopRecordControl(channel: any(named: 'channel')))
            .thenAnswer((_) {
              live = rig(TrackState.playing);
              return EngineResult.ok;
            });
        final cubit = build();
        addTearDown(cubit.close);
        cubit.emit(
          const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
        );
        await cubit.save();
        clearInteractions(repository);
        liveFingerprint = 'the take';

        await cubit.newLoop();

        verifyInOrder([
          () => looper.stopRecordControl(channel: 1),
          () => repository.saveKeepingAudio(
            '/root/A',
            chains: any(named: 'chains'),
            settings: any(named: 'settings'),
            name: 'A',
            captureStillValid: any(named: 'captureStillValid'),
          ),
          () => looper.applySession(any()),
        ]);
      });

      test(
        'a changed outgoing session is saved to its identity first',
        () async {
          stubNewLoop();
          final cubit = build();
          addTearDown(cubit.close);
          cubit.emit(
            const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
          );
          await cubit.save();
          clearInteractions(repository);
          liveFingerprint = 'edited';

          await cubit.newLoop();

          verifyInOrder([
            () => repository.saveKeepingAudio(
              '/root/A',
              chains: any(named: 'chains'),
              settings: any(named: 'settings'),
              name: 'A',
              captureStillValid: any(named: 'captureStillValid'),
            ),
            () => looper.applySession(any()),
            () => repository.save(
              '/root/new',
              chains: any(named: 'chains'),
              settings: any(named: 'settings'),
              name: 'New session 3',
              captureStillValid: any(named: 'captureStillValid'),
            ),
          ]);
        },
      );

      test('an unchanged outgoing session is not saved again', () async {
        stubNewLoop();
        final cubit = build();
        addTearDown(cubit.close);
        cubit.emit(
          const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
        );
        await cubit.save();
        clearInteractions(repository);

        await cubit.newLoop();

        verifyNever(
          () => repository.saveKeepingAudio(
            '/root/A',
            chains: any(named: 'chains'),
            settings: any(named: 'settings'),
            name: any(named: 'name'),
            captureStillValid: any(named: 'captureStillValid'),
          ),
        );
        verifySavedTo('/root/new', name: 'New session 3').called(1);
      });

      test('a failed preservation applies nothing and mints no id', () async {
        stubNewLoop();
        final cubit = build();
        addTearDown(cubit.close);
        cubit.emit(
          const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
        );
        await cubit.save();
        clearInteractions(repository);
        liveFingerprint = 'edited';
        when(
          () => repository.saveKeepingAudio(
            any(),
            chains: any(named: 'chains'),
            settings: any(named: 'settings'),
            name: any(named: 'name'),
            captureStillValid: any(named: 'captureStillValid'),
          ),
        ).thenThrow(const FileSystemException('disk full'));

        await cubit.newLoop();

        expect(cubit.state.status, SessionStatus.failure);
        expect(cubit.state.error, SessionError.saveFailed);
        expect(cubit.state.currentSessionId, 'A');
        verifyNever(() => looper.applySession(any()));
        verifyNever(repository.newSessionId);
      });

      test('a refusal before the apply gives the new id back and leaves the '
          'current session', () async {
        stubNewLoop();
        when(performance.disarmForSessionChange)
            .thenAnswer((_) async => EngineResult.device);
        final cubit = build();
        addTearDown(cubit.close);
        cubit.emit(
          const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
        );
        await cubit.save();

        await cubit.newLoop();

        expect(cubit.state.status, SessionStatus.failure);
        expect(cubit.state.currentSessionId, 'A');
        verify(() => repository.releaseSessionId('new')).called(1);
        verifyNever(() => looper.applySession(any()));
      });

      test('an empty rig that cannot be written leaves the new session started '
          'and current, and says something failed', () async {
        stubNewLoop();
        final cubit = build();
        addTearDown(cubit.close);
        await cubit.recordBaseline();
        when(
          () => repository.save(
            '/root/new',
            chains: any(named: 'chains'),
            settings: any(named: 'settings'),
            name: any(named: 'name'),
            captureStillValid: any(named: 'captureStillValid'),
          ),
        ).thenThrow(const FileSystemException('disk full'));

        await cubit.newLoop();

        verify(() => looper.applySession(any())).called(1);
        expect(cubit.state.status, SessionStatus.failure);
        expect(cubit.state.error, SessionError.newLoopNotSaved);
        expect(cubit.state.currentSessionId, 'new');
        expect(cubit.state.currentSessionName, 'New session 3');
        verifyNever(() => repository.releaseSessionId(any()));

        // The outgoing rig's reference no longer applies: with no reference,
        // a rig holding audio is saved on the next Open, to the new session.
        when(
          () =>
              repository.open(any(), liveSettings: any(named: 'liveSettings')),
        ).thenAnswer(
          _opened(
            (_) => (
              session: _session,
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: <(int, int), List<RecordedAudio>>{},
            ),
          ),
        );
        stubAudioInRig();
        clearInteractions(repository);
        await cubit.open('B');
        verifyPreservedTo('/root/new', name: 'New session 3').called(1);
      });

      test('tells the controls a session loaded, and releases a held '
          'momentary before the chains it keeps are captured', () async {
        stubNewLoop();
        var loads = 0;
        final cubit = buildWithPedals(onLoaded: () => loads++);
        addTearDown(cubit.close);
        await cubit.recordBaseline();

        await cubit.newLoop();

        expect(loads, 1);
        expect(events.where((event) => event == 'new session'), hasLength(1));
        expect(
          events.indexOf('apply'),
          lessThan(events.indexOf('new session')),
        );
        expect(events.indexOf('release'), lessThan(events.indexOf('capture')));
        expect(events.indexOf('capture'), lessThan(events.indexOf('apply')));
      });

      test('the new session is the reference: opening another session while '
          'it is unchanged saves nothing more', () async {
        stubNewLoop();
        when(
          () =>
              repository.open(any(), liveSettings: any(named: 'liveSettings')),
        ).thenAnswer(
          _opened(
            (_) => (
              session: _session,
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: <(int, int), List<RecordedAudio>>{},
            ),
          ),
        );
        when(() => looper.applySession(any())).thenAnswer((_) async {
          liveFingerprint = 'the empty rig';
        });
        final cubit = build();
        addTearDown(cubit.close);
        await cubit.recordBaseline();
        await cubit.newLoop();
        clearInteractions(repository);
        // Audio in the rig: only the recorded reference keeps it from being
        // saved again.
        stubAudioInRig();

        await cubit.open('B');

        verifyNever(
          () => repository.save(
            any(),
            chains: any(named: 'chains'),
            settings: any(named: 'settings'),
            name: any(named: 'name'),
            captureStillValid: any(named: 'captureStillValid'),
          ),
        );
      });
      group('with a template (#1513)', () {
        final rack = [BuiltInEffect(type: TrackEffectType.drive)];
        final template = NewLoopTemplate(
          trackChains: {
            0: FxChainEnvelope(entries: rack),
            1: FxChainEnvelope(entries: rack),
          },
          names: const {0: 'Guitar', 1: 'Boom'},
        );
        final outgoing = FxChainEnvelope(
          entries: [BuiltInEffect(type: TrackEffectType.reverb)],
        );

        /// What is left of the budget, read when New session checks.
        late int room;

        /// The names the port was handed.
        late List<Map<int, String>> renamed;

        setUpAll(() => registerFallbackValue(<FxAddress, List<TrackEffect>>{}));

        setUp(() {
          room = 1000;
          renamed = [];
          // Each entry costs 100: a chain grows by its entries less the
          // ones it replaces.
          when(() => looper.fxGrowthNs(any())).thenAnswer((inv) {
            final chains =
                inv.positionalArguments.first
                    as Map<FxAddress, List<TrackEffect>>;
            var growth = 0;
            for (final MapEntry(key: at, value: chain) in chains.entries) {
              final current = switch (at.stage) {
                FxStage.track => looper.allTrackChains()[at.index]?.entries,
                FxStage.loop =>
                  looper.allLaneChains()[(at.index, at.lane!)]?.entries,
                _ => null,
              };
              growth += (chain.length - (current?.length ?? 0)) * 100;
            }
            return growth;
          });
          when(() => looper.fxRoomNs).thenAnswer((_) => room);
        });

        void stubLiveChains() {
          when(
            () => repository.liveSession(
              settings: any(named: 'settings'),
              chains: any(named: 'chains'),
            ),
          ).thenAnswer((_) {
            events.add('capture');
            return Session(
              name: 'A',
              sampleRate: 48000,
              channels: 1,
              baseLengthFrames: 96000,
              tracks: const [],
              trackChains: [
                SessionTrackChain(channel: 0, encoded: encodeFxChain(outgoing)),
                SessionTrackChain(channel: 5, encoded: encodeFxChain(outgoing)),
              ],
              laneChains: [
                SessionLaneChain(
                  channel: 1,
                  lane: 0,
                  encoded: encodeFxChain(outgoing),
                ),
                SessionLaneChain(
                  channel: 5,
                  lane: 0,
                  encoded: encodeFxChain(outgoing),
                ),
              ],
            );
          });
        }

        SessionCubit buildWithNames({
          Future<void> Function(Map<int, String>)? renameTracks,
          void Function()? onLoaded,
        }) => SessionCubit(
          log: silentLog,
          guards: GuardRegistry(),
          captureSettings: buildCapture(
            trackNames: SessionTrackNamesPort(
              settle: () async {},
              holdRenames: (_) {},
              save: () async {},
              current: () => const {},
              loadConsole: () async => const {},
              install:
                  renameTracks ??
                  (names) async {
                    events.add('rename');
                    renamed.add(names);
                  },
            ),
          ),
          fxPersistence: fxPersistence,
          settings: settings,
          repository: repository,
          looper: looper,
          performance: performance,
          mixSettings: mixSettings,
          mixPersistence: mixPersistence,
          controls: _controls(
            loaded: onLoaded,
            release: () => events.add('release'),
          ),
        );

        test('puts its chains on its tracks, drops their lane chains, keeps '
            'every other chain, and names the tracks after the apply and '
            'before the save', () async {
          stubNewLoop();
          stubLiveChains();
          when(
            () => repository.save(
              any(),
              chains: any(named: 'chains'),
              settings: any(named: 'settings'),
              name: any(named: 'name'),
              captureStillValid: any(named: 'captureStillValid'),
            ),
          ).thenAnswer((_) async {
            events.add('save');
            return _session;
          });
          final cubit = buildWithNames();
          addTearDown(cubit.close);
          await cubit.recordBaseline();
          events.clear();

          await cubit.newLoop(template: template);

          final rig = applied.single;
          expect(rig.trackChains.keys, unorderedEquals([0, 1, 5]));
          expect(rig.trackChains[0]!.entries, rack);
          expect(rig.trackChains[0]!.chainEnabled, isTrue);
          expect(rig.trackChains[1]!.entries, rack);
          expect(rig.trackChains[5]!.entries, outgoing.entries);
          expect(rig.laneChains.keys, [(5, 0)]);
          expect(rig.tracks, isEmpty);
          expect(renamed, [template.names]);
          expect(events, containsAllInOrder(['apply', 'rename', 'save']));
          expect(cubit.state.status, SessionStatus.success);
          expect(cubit.state.outcome, SessionOutcome.newLoop);
          expect(cubit.state.trackNamesNotSaved, isFalse);
        });

        test('an empty chain clears the effects its track had', () async {
          stubNewLoop();
          stubLiveChains();
          final cubit = buildWithNames();
          addTearDown(cubit.close);
          await cubit.recordBaseline();

          await cubit.newLoop(
            template: const NewLoopTemplate(
              trackChains: {0: FxChainEnvelope()},
              names: {0: 'RC20'},
            ),
          );

          final rig = applied.single;
          expect(rig.trackChains[0]!.entries, isEmpty);
          expect(rig.trackChains[5]!.entries, outgoing.entries);
        });

        test('without a template the chains are left as they were', () async {
          stubNewLoop();
          stubLiveChains();
          final cubit = buildWithNames();
          addTearDown(cubit.close);
          await cubit.recordBaseline();

          await cubit.newLoop();

          final rig = applied.single;
          expect(rig.trackChains.keys, unorderedEquals([0, 5]));
          expect(rig.laneChains.keys, unorderedEquals([(1, 0), (5, 0)]));
          expect(renamed, isEmpty);
        });

        test('a template that does not fit applies nothing, names nothing, '
            'releases no held pedal, and says why, after saving the outgoing '
            'session', () async {
          stubNewLoop();
          stubLiveChains();
          // Two racks of one entry: 200, less nothing on tracks 0 and 1 live.
          room = 150;
          final cubit = buildWithNames();
          addTearDown(cubit.close);
          cubit.emit(
            const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
          );
          await cubit.save();
          clearInteractions(repository);
          liveFingerprint = 'edited';

          await cubit.newLoop(template: template);

          verifyPreservedTo('/root/A', name: 'A').called(1);
          verifyNever(() => looper.applySession(any()));
          verifyNever(repository.newSessionId);
          expect(renamed, isEmpty);
          expect(events, isNot(contains('release')));
          expect(cubit.state.status, SessionStatus.failure);
          expect(cubit.state.error, SessionError.templateDoesNotFit);
          expect(cubit.state.currentSessionId, 'A');
        });

        group('that sets inputs (SEG-280)', () {
          final recording = template.recording(const {
            0: [0],
            1: [0, 1],
          });

          test('has its tracks record them', () async {
            stubNewLoop();
            stubLiveChains();
            when(() => looper.isSource(any())).thenReturn(true);
            when(() => looper.inputSetup).thenReturn(InputSetup());
            final cubit = buildWithNames();
            addTearDown(cubit.close);

            await cubit.newLoop(template: recording);

            expect(applied.single.laneInputs, {
              (0, 0): 0,
              (1, 0): 0,
              (1, 1): 1,
            });
            expect(applied.single.laneCounts, {0: 1, 1: 2});
          });

          for (final (what, has, pairs) in [
            ('an input has gone', (int input) => input != 1, <int, double>{}),
            (
              'an input is now one side of a pair',
              (int input) => true,
              const {0: 0.0},
            ),
          ]) {
            test('applies nothing when $what, and says so', () async {
              stubNewLoop();
              stubLiveChains();
              when(
                () => looper.isSource(any()),
              ).thenAnswer((inv) => has(inv.positionalArguments.first as int));
              when(() => looper.inputSetup)
                  .thenReturn(InputSetup(pairs: pairs));
              final cubit = buildWithNames();
              addTearDown(cubit.close);

              await cubit.newLoop(template: recording);

              verifyNever(() => looper.applySession(any()));
              verifyNever(repository.newSessionId);
              expect(renamed, isEmpty);
              expect(cubit.state.error, SessionError.templateInputsChanged);
            });
          }
        });

        test('the check is on the chains once the take has ended', () async {
          stubNewLoop();
          stubLiveChains();
          LooperState rigWith(TrackState track4) => LooperState(
            tracks: [
              for (var c = 0; c < 4; c++) Track(channel: c),
              Track(channel: 4, state: track4, lengthFrames: 24000),
              for (var c = 5; c < 8; c++) Track(channel: c),
            ],
          );
          var live = rigWith(TrackState.recording);
          when(() => looper.state).thenAnswer((_) => live);
          when(() => looper.laneCount(any())).thenReturn(1);
          // Ending the take on track 5 copies its input chain onto a lane,
          // which uses up the room the sheet saw.
          when(() => looper.stopRecordControl(channel: any(named: 'channel')))
              .thenAnswer((_) {
                live = rigWith(TrackState.playing);
                room = 100;
                return EngineResult.ok;
              });
          final cubit = buildWithNames();
          addTearDown(cubit.close);

          await cubit.newLoop(template: template);

          verify(() => looper.stopRecordControl(channel: 4)).called(1);
          verifyNever(() => looper.applySession(any()));
          expect(cubit.state.error, SessionError.templateDoesNotFit);
        });

        test('a template lighter than the chains it replaces is not refused '
            'on a rig already over budget', () async {
          stubNewLoop();
          stubLiveChains();
          room = -500;
          // Tracks 0 and 1 carry three entries each now: 600 against 200.
          final heavy = FxChainEnvelope(
            entries: [
              BuiltInEffect(type: TrackEffectType.reverb),
              BuiltInEffect(type: TrackEffectType.delay),
              BuiltInEffect(type: TrackEffectType.chorus),
            ],
          );
          when(looper.allTrackChains).thenReturn({0: heavy, 1: heavy});
          final cubit = buildWithNames();
          addTearDown(cubit.close);
          await cubit.recordBaseline();

          await cubit.newLoop(template: template);

          verify(() => looper.applySession(any())).called(1);
          expect(cubit.state.outcome, SessionOutcome.newLoop);
        });

        test('names that cannot be written keep the loop started and ride '
            'its outcome', () async {
          stubNewLoop();
          final cubit = buildWithNames(
            renameTracks: (_) async => throw StateError('store refused'),
          );
          addTearDown(cubit.close);
          await cubit.recordBaseline();

          await cubit.newLoop(template: template);

          verifySavedTo('/root/new', name: 'New session 3').called(1);
          expect(cubit.state.status, SessionStatus.success);
          expect(cubit.state.outcome, SessionOutcome.newLoop);
          expect(cubit.state.trackNamesNotSaved, isTrue);
          expect(cubit.state.currentSessionName, 'New session 3');
          expect(cubit.state.sessions, summaries);
        });

        test(
          'a failed save is still the error when the names failed too',
          () async {
            stubNewLoop();
            when(
              () => repository.save(
                '/root/new',
                chains: any(named: 'chains'),
                settings: any(named: 'settings'),
                name: any(named: 'name'),
                captureStillValid: any(named: 'captureStillValid'),
              ),
            ).thenThrow(const FileSystemException('disk full'));
            final cubit = buildWithNames(
              renameTracks: (_) async => throw StateError('store refused'),
            );
            addTearDown(cubit.close);
            await cubit.recordBaseline();

            await cubit.newLoop(template: template);

            expect(cubit.state.status, SessionStatus.failure);
            expect(cubit.state.error, SessionError.newLoopNotSaved);
            expect(cubit.state.currentSessionId, 'new');
          },
        );

        test(
          'tells the controls a session loaded, as Empty tracks does',
          () async {
            stubNewLoop();
            var loads = 0;
            final cubit = buildWithNames(onLoaded: () => loads++);
            addTearDown(cubit.close);
            await cubit.recordBaseline();

            await cubit.newLoop();
            await cubit.newLoop(template: template);

            expect(loads, 2);
          },
        );
      });
    });

    blocTest<SessionCubit, SessionState>(
      'invalid effect placement refuses session before the live rig changes',
      setUp: () {
        stubCatalog();
        when(
          () =>
              repository.open(any(), liveSettings: any(named: 'liveSettings')),
        ).thenAnswer(
          _opened(
            (_) async => (
              session: const Session(
                sampleRate: 48000,
                channels: 1,
                baseLengthFrames: 0,
                tracks: [],
                allTracksChain:
                    '{"chainEnabled":true,"entries":['
                    '{"type":1,"placement":"sideways"}]}',
              ),
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: <(int, int), List<RecordedAudio>>{},
            ),
          ),
        );
      },
      seed: () =>
          const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
      build: build,
      act: (cubit) => cubit.open('B'),
      expect: () => [
        isA<SessionState>().having(
          (state) => state.status,
          'status',
          SessionStatus.working,
        ),
        isA<SessionState>()
            .having((state) => state.status, 'status', SessionStatus.failure)
            .having((state) => state.currentSessionName, 'current', 'A'),
      ],
      verify: (_) => verifyNever(() => looper.applySession(any())),
    );

    blocTest<SessionCubit, SessionState>(
      'invalid monitor gain preserves the current rig and ongoing capture',
      setUp: () {
        when(
          () =>
              repository.open(any(), liveSettings: any(named: 'liveSettings')),
        ).thenAnswer(
          _opened(
            (_) async => (
              session: const Session(
                sampleRate: 48000,
                channels: 1,
                baseLengthFrames: 0,
                tracks: [],
                monitors: [
                  SessionMonitor(
                    input: 0,
                    mode: 'on',
                    outputMask: 3,
                    volume: 1.5,
                    muted: false,
                    encoded: '[]',
                  ),
                ],
              ),
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: <(int, int), List<RecordedAudio>>{},
            ),
          ),
        );
      },
      seed: () =>
          const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
      build: build,
      act: (cubit) => cubit.open('B'),
      expect: () => [
        isA<SessionState>().having(
          (s) => s.status,
          'status',
          SessionStatus.working,
        ),
        isA<SessionState>()
            .having((s) => s.status, 'status', SessionStatus.failure)
            .having((s) => s.currentSessionName, 'current', 'A'),
      ],
      verify: (_) {
        verifyNever(performance.disarmForSessionChange);
        verifyNever(() => looper.applySession(any()));
        verifyNever(looper.stopEngine);
      },
    );

    blocTest<SessionCubit, SessionState>(
      'open validates the bundle before disarming and applying '
      '(D-ORCHESTRATE)',
      setUp: () {
        stubCatalog();
        when(
          () =>
              repository.open(any(), liveSettings: any(named: 'liveSettings')),
        ).thenAnswer(
          _opened(
            (_) async => (
              session: _session,
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: <(int, int), List<RecordedAudio>>{},
            ),
          ),
        );
        when(() => looper.applySession(any())).thenAnswer((_) async {});
      },
      build: build,
      act: (cubit) => cubit.open('A'),
      verify: (_) {
        verifyInOrder([
          () =>
              repository.open(any(), liveSettings: any(named: 'liveSettings')),
          performance.disarmForSessionChange,
          () => looper.applySession(any()),
        ]);
      },
    );

    blocTest<SessionCubit, SessionState>(
      'open leaves the live rig alone when performance disarm refuses',
      setUp: () {
        stubCatalog();
        when(
          () =>
              repository.open(any(), liveSettings: any(named: 'liveSettings')),
        ).thenAnswer(
          _opened(
            (_) async => (
              session: _session,
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: <(int, int), List<RecordedAudio>>{},
            ),
          ),
        );
        when(performance.disarmForSessionChange)
            .thenAnswer((_) async => EngineResult.device);
      },
      seed: () =>
          const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
      build: build,
      act: (cubit) => cubit.open('B'),
      expect: () => [
        isA<SessionState>().having(
          (s) => s.status,
          'status',
          SessionStatus.working,
        ),
        isA<SessionState>()
            .having((s) => s.status, 'status', SessionStatus.failure)
            .having((s) => s.currentSessionName, 'current', 'A'),
      ],
      verify: (_) {
        verify(performance.disarmForSessionChange).called(1);
        verify(
          () =>
              repository.open(any(), liveSettings: any(named: 'liveSettings')),
        ).called(1);
        verifyNever(() => looper.applySession(any()));
      },
    );

    blocTest<SessionCubit, SessionState>(
      'renameSession makes the current pointer follow a rename of the open one',
      setUp: () {
        stubCatalog();
        when(() => repository.renameSession(any(), any()))
            .thenAnswer((_) async {});
      },
      seed: () =>
          const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
      build: build,
      act: (cubit) => cubit.renameSession('A', 'A2'),
      expect: () => [
        isA<SessionState>().having(
          (s) => s.status,
          'st',
          SessionStatus.working,
        ),
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.success)
            .having((s) => s.outcome, 'outcome', SessionOutcome.renamed)
            .having((s) => s.currentSessionName, 'current', 'A2'),
      ],
      verify: (_) =>
          verify(() => repository.renameSession('A', 'A2')).called(1),
    );

    blocTest<SessionCubit, SessionState>(
      'renameSession leaves the current pointer alone for a non-open session',
      setUp: () {
        stubCatalog();
        when(() => repository.renameSession(any(), any()))
            .thenAnswer((_) async {});
      },
      seed: () =>
          const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
      build: build,
      act: (cubit) => cubit.renameSession('B', 'B2'),
      expect: () => [
        isA<SessionState>().having(
          (s) => s.status,
          'st',
          SessionStatus.working,
        ),
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.success)
            .having((s) => s.currentSessionName, 'current', 'A'),
      ],
    );

    blocTest<SessionCubit, SessionState>(
      'deleteSession deletes a saved session, keeps the open one and never '
      'touches the rig',
      setUp: () {
        stubCatalog(
          list: const [SessionSummary(id: 'A', name: 'A')],
        );
        when(() => repository.deleteSession(any())).thenAnswer((_) async {});
      },
      seed: () => const SessionState(
        currentSessionId: 'A',
        currentSessionName: 'A',
        sessions: summaries,
      ),
      build: build,
      act: (cubit) => cubit.deleteSession('B'),
      expect: () => [
        isA<SessionState>().having(
          (s) => s.status,
          'st',
          SessionStatus.working,
        ),
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.success)
            .having((s) => s.outcome, 'outcome', SessionOutcome.deleted)
            .having((s) => s.currentSessionId, 'current', 'A')
            .having((s) => s.sessions, 'sessions', const [
              SessionSummary(id: 'A', name: 'A'),
            ]),
      ],
      verify: (_) {
        verify(() => repository.deleteSession('B')).called(1);
        verifyNever(() => looper.applySession(any()));
      },
    );

    blocTest<SessionCubit, SessionState>(
      'deleteSession refuses the open session and deletes nothing (D6)',
      setUp: () {
        stubCatalog();
        when(() => repository.deleteSession(any())).thenAnswer((_) async {});
      },
      seed: () => const SessionState(
        currentSessionId: 'A',
        currentSessionName: 'A',
        sessions: summaries,
      ),
      build: build,
      act: (cubit) => cubit.deleteSession('A'),
      expect: () => [
        isA<SessionState>().having(
          (s) => s.status,
          'st',
          SessionStatus.working,
        ),
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.failure)
            .having(
              (s) => s.error,
              'error',
              SessionError.currentSessionProtected,
            )
            .having((s) => s.currentSessionId, 'current', 'A')
            .having((s) => s.sessions, 'sessions', summaries),
      ],
      verify: (_) => verifyNever(() => repository.deleteSession(any())),
    );

    blocTest<SessionCubit, SessionState>(
      'moveSession moves the bundle and re-lists sessions and folders',
      setUp: () {
        stubCatalog();
        when(() => repository.moveSession(any(), folder: any(named: 'folder')))
            .thenAnswer((_) async {});
        when(repository.listFolders).thenAnswer((_) async => ['Gigs']);
      },
      seed: () => const SessionState(
        currentSessionId: 'A',
        currentSessionName: 'A',
        sessions: summaries,
      ),
      build: build,
      act: (cubit) => cubit.moveSession('A', folder: 'Gigs'),
      skip: 1,
      expect: () => [
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.success)
            .having((s) => s.outcome, 'outcome', SessionOutcome.moved)
            .having((s) => s.currentSessionId, 'current', 'A')
            .having((s) => s.folders, 'folders', ['Gigs']),
      ],
      verify: (_) =>
          verify(() => repository.moveSession('A', folder: 'Gigs')).called(1),
    );

    blocTest<SessionCubit, SessionState>(
      'moveSession with no folder moves to Unfiled',
      setUp: () {
        stubCatalog();
        when(() => repository.moveSession(any(), folder: any(named: 'folder')))
            .thenAnswer((_) async {});
      },
      build: build,
      act: (cubit) => cubit.moveSession('B'),
      verify: (_) => verify(() => repository.moveSession('B')).called(1),
    );

    blocTest<SessionCubit, SessionState>(
      'createFolder creates it and the folders re-list',
      setUp: () {
        stubCatalog();
        when(() => repository.createFolder(any())).thenAnswer((_) async {});
        when(repository.listFolders).thenAnswer((_) async => ['Gigs']);
      },
      build: build,
      act: (cubit) => cubit.createFolder('Gigs'),
      skip: 1,
      expect: () => [
        isA<SessionState>()
            .having((s) => s.outcome, 'outcome', SessionOutcome.folderCreated)
            .having((s) => s.folders, 'folders', ['Gigs']),
      ],
      verify: (_) => verify(() => repository.createFolder('Gigs')).called(1),
    );

    blocTest<SessionCubit, SessionState>(
      'deleteFolder deletes an empty folder and re-lists',
      setUp: () {
        stubCatalog();
        when(() => repository.deleteFolder(any())).thenAnswer((_) async {});
      },
      build: build,
      act: (cubit) => cubit.deleteFolder('Spare'),
      skip: 1,
      expect: () => [
        isA<SessionState>().having(
          (s) => s.outcome,
          'outcome',
          SessionOutcome.folderDeleted,
        ),
      ],
      verify: (_) => verify(() => repository.deleteFolder('Spare')).called(1),
    );

    blocTest<SessionCubit, SessionState>(
      'deleteFolder on a folder holding sessions fails with folderNotEmpty',
      setUp: () {
        stubCatalog();
        when(() => repository.deleteFolder(any()))
            .thenThrow(const SessionFolderNotEmpty(folder: 'Gigs'));
      },
      build: build,
      act: (cubit) => cubit.deleteFolder('Gigs'),
      skip: 1,
      expect: () => [
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.failure)
            .having((s) => s.error, 'error', SessionError.folderNotEmpty),
      ],
    );

    blocTest<SessionCubit, SessionState>(
      'renameFolder renames it and re-lists',
      setUp: () {
        stubCatalog();
        when(() => repository.renameFolder(any(), any()))
            .thenAnswer((_) async {});
        when(repository.listFolders).thenAnswer((_) async => ['Shows']);
      },
      build: build,
      act: (cubit) => cubit.renameFolder('Gigs', 'Shows'),
      skip: 1,
      expect: () => [
        isA<SessionState>()
            .having((s) => s.outcome, 'outcome', SessionOutcome.folderRenamed)
            .having((s) => s.folders, 'folders', ['Shows']),
      ],
      verify: (_) =>
          verify(() => repository.renameFolder('Gigs', 'Shows')).called(1),
    );

    blocTest<SessionCubit, SessionState>(
      'createFolder on a taken name fails with folderNameCollision',
      setUp: () {
        stubCatalog();
        when(() => repository.createFolder(any()))
            .thenThrow(const SessionNameCollision(slug: 'Gigs', folder: true));
      },
      build: build,
      act: (cubit) => cubit.createFolder('Gigs'),
      skip: 1,
      expect: () => [
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.failure)
            .having((s) => s.error, 'error', SessionError.folderNameCollision)
            .having((s) => s.takenName, 'takenName', 'Gigs'),
      ],
    );

    blocTest<SessionCubit, SessionState>(
      'a rename onto a taken name keeps the name through a quiet re-list',
      setUp: () {
        stubCatalog();
        when(() => repository.renameSession(any(), any()))
            .thenThrow(const SessionNameCollision(slug: 'Night set'));
      },
      build: build,
      act: (cubit) async {
        await cubit.renameSession('A', 'Night set');
        await cubit.refreshSessions();
      },
      skip: 1,
      expect: () => [
        for (var i = 0; i < 2; i++)
          isA<SessionState>()
              .having((s) => s.error, 'error', SessionError.nameCollision)
              .having((s) => s.takenName, 'takenName', 'Night set'),
      ],
    );

    blocTest<SessionCubit, SessionState>(
      'an unreadable folder list keeps the folders already in state',
      setUp: () {
        stubCatalog();
        when(repository.listFolders)
            .thenThrow(const FileSystemException('denied'));
      },
      seed: () => const SessionState(folders: ['Gigs']),
      build: build,
      act: (cubit) => cubit.refreshSessions(),
      expect: () => [
        isA<SessionState>()
            .having((s) => s.sessions, 'sessions', summaries)
            .having((s) => s.folders, 'folders', ['Gigs']),
      ],
    );

    group('the sessions kept off the Sessions face (#1921)', () {
      /// Stubs the repository's file with [stored], which a write replaces.
      void stubHidden(Set<SessionId> stored) {
        var hidden = stored;
        when(repository.readHiddenFromFace).thenAnswer((_) async => hidden);
        when(() => repository.writeHiddenFromFace(any()))
            .thenAnswer((inv) async {
              hidden = inv.positionalArguments.first as Set<SessionId>;
            });
      }

      blocTest<SessionCubit, SessionState>(
        'refreshSessions reads them with the catalog',
        setUp: () {
          stubCatalog();
          stubHidden({'A'});
        },
        build: build,
        act: (cubit) => cubit.refreshSessions(),
        expect: () => [
          isA<SessionState>()
              .having((s) => s.sessions, 'sessions', summaries)
              .having((s) => s.hiddenFromFace, 'hidden', {'A'}),
        ],
      );

      blocTest<SessionCubit, SessionState>(
        'a file that cannot be read keeps what is already in state',
        setUp: () {
          stubCatalog();
          when(repository.readHiddenFromFace)
              .thenThrow(const FileSystemException('denied'));
        },
        seed: () => const SessionState(hiddenFromFace: {'A'}),
        build: build,
        act: (cubit) => cubit.refreshSessions(),
        expect: () => [
          isA<SessionState>()
              .having((s) => s.sessions, 'sessions', summaries)
              .having((s) => s.hiddenFromFace, 'hidden', {'A'}),
        ],
      );

      blocTest<SessionCubit, SessionState>(
        'hiding a session writes it with the ones already hidden',
        setUp: () {
          stubCatalog();
          stubHidden({'A'});
        },
        seed: () =>
            const SessionState(sessions: summaries, hiddenFromFace: {'A'}),
        build: build,
        act: (cubit) => cubit.setShownOnFace('B', shown: false),
        skip: 1,
        expect: () => [
          isA<SessionState>()
              .having((s) => s.status, 'st', SessionStatus.success)
              .having(
                (s) => s.outcome,
                'outcome',
                SessionOutcome.faceListChanged,
              )
              .having((s) => s.hiddenFromFace, 'hidden', {'A', 'B'}),
        ],
      );

      blocTest<SessionCubit, SessionState>(
        'showing a session takes it out, and leaves the others hidden',
        setUp: () {
          stubCatalog();
          stubHidden({'A', 'B'});
        },
        seed: () =>
            const SessionState(sessions: summaries, hiddenFromFace: {'A', 'B'}),
        build: build,
        act: (cubit) => cubit.setShownOnFace('A', shown: true),
        skip: 1,
        expect: () => [
          isA<SessionState>()
              .having((s) => s.status, 'st', SessionStatus.success)
              .having((s) => s.hiddenFromFace, 'hidden', {'B'}),
        ],
      );

      blocTest<SessionCubit, SessionState>(
        'a write that fails is a failure, and state keeps what it had',
        setUp: () {
          stubCatalog();
          when(repository.readHiddenFromFace).thenAnswer((_) async => {'A'});
          when(() => repository.writeHiddenFromFace(any()))
              .thenThrow(const FileSystemException('read-only'));
        },
        seed: () =>
            const SessionState(sessions: summaries, hiddenFromFace: {'A'}),
        build: build,
        act: (cubit) => cubit.setShownOnFace('B', shown: false),
        skip: 1,
        expect: () => [
          isA<SessionState>()
              .having((s) => s.status, 'st', SessionStatus.failure)
              .having((s) => s.error, 'error', SessionError.unknown)
              .having((s) => s.hiddenFromFace, 'hidden', {'A'}),
        ],
      );

      blocTest<SessionCubit, SessionState>(
        'deleting a session re-reads them, without the deleted one',
        setUp: () {
          stubCatalog(
            list: const [SessionSummary(id: 'B', name: 'B')],
          );
          when(() => repository.deleteSession(any())).thenAnswer((_) async {});
          stubHidden(const {});
        },
        seed: () => const SessionState(
          currentSessionId: 'B',
          sessions: summaries,
          hiddenFromFace: {'A'},
        ),
        build: build,
        act: (cubit) => cubit.deleteSession('A'),
        skip: 1,
        expect: () => [
          isA<SessionState>()
              .having((s) => s.outcome, 'outcome', SessionOutcome.deleted)
              .having((s) => s.hiddenFromFace, 'hidden', isEmpty),
        ],
      );
    });

    blocTest<SessionCubit, SessionState>(
      'duplicateSession copies the bundle and refreshes the catalog',
      setUp: () {
        stubCatalog();
        when(() => repository.duplicateSession(any(), any()))
            .thenAnswer((_) async => 'copy-id');
      },
      seed: () => const SessionState(
        currentSessionId: 'A',
        currentSessionName: 'A',
        sessions: summaries,
      ),
      build: build,
      act: (cubit) => cubit.duplicateSession('A', 'A copy'),
      expect: () => [
        isA<SessionState>().having(
          (s) => s.status,
          'st',
          SessionStatus.working,
        ),
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.success)
            .having((s) => s.outcome, 'outcome', SessionOutcome.duplicated)
            // The open session is unchanged — a duplicate is a disk copy.
            .having((s) => s.currentSessionName, 'current', 'A')
            .having((s) => s.sessions, 'sessions', summaries),
      ],
      verify: (_) =>
          verify(() => repository.duplicateSession('A', 'A copy')).called(1),
    );

    blocTest<SessionCubit, SessionState>(
      'saveAs with an unsanitizable name fails (invalid), writing nothing',
      setUp: stubCatalog,
      build: build,
      act: (cubit) => cubit.saveAs('   '),
      expect: () => [
        isA<SessionState>().having(
          (s) => s.status,
          'st',
          SessionStatus.working,
        ),
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.failure)
            .having((s) => s.error, 'error', SessionError.unknown),
      ],
      verify: (_) => verifyNever(
        () => repository.save(
          any(),
          chains: any(named: 'chains'),
          settings: any(named: 'settings'),
          name: any(named: 'name'),
          captureStillValid: any(named: 'captureStillValid'),
        ),
      ),
    );

    blocTest<SessionCubit, SessionState>(
      'refreshSessions loads the catalog into state',
      setUp: stubCatalog,
      build: build,
      act: (cubit) => cubit.refreshSessions(),
      expect: () => [
        isA<SessionState>().having((s) => s.sessions, 'sessions', summaries),
      ],
    );

    test('every failure counts once, and a refresh keeps the last result '
        'as it was', () async {
      stubCatalog();
      final cubit = build();
      addTearDown(cubit.close);
      cubit.emit(
        const SessionState(currentSessionId: 'A', currentSessionName: 'A'),
      );

      await cubit.deleteSession('A');
      expect(cubit.state.failureCount, 1);
      await cubit.deleteSession('A');
      expect(cubit.state.failureCount, 2);

      await cubit.refreshSessions();
      expect(cubit.state.status, SessionStatus.failure);
      expect(cubit.state.error, SessionError.currentSessionProtected);
      expect(cubit.state.failureCount, 2);
      expect(cubit.state.sessions, summaries);
    });

    test('a refresh keeps who refused the last action and the last '
        'conversion notice', () async {
      stubCatalog();
      final cubit = build();
      addTearDown(cubit.close);
      const notice = SessionConversionNotice(fromVersion: 7, written: true);
      cubit.emit(
        const SessionState(
          status: SessionStatus.failure,
          error: SessionError.busy,
          refusedBy: GuardKind.transfer,
          conversion: notice,
          failureCount: 1,
        ),
      );

      await cubit.refreshSessions();

      expect(cubit.state.refusedBy, GuardKind.transfer);
      expect(cubit.state.conversion, notice);
      expect(cubit.state.sessions, summaries);
    });

    blocTest<SessionCubit, SessionState>(
      'a write-back preserves the open session + catalog across the '
      'transition (C1)',
      setUp: () {
        when(() => repository.bundlePathOf(any()))
            .thenAnswer((_) async => '/root/Open');
        when(
          () => repository.save(
            any(),
            chains: any(named: 'chains'),
            settings: any(named: 'settings'),
            name: any(named: 'name'),
            captureStillValid: any(named: 'captureStillValid'),
          ),
        ).thenAnswer((_) async => _session);
        // A write-back re-lists so an open Sessions dialog's date column
        // shows the save it just made.
        when(repository.listSessions).thenAnswer((_) async => summaries);
      },
      seed: () => const SessionState(
        currentSessionId: 'Open',
        currentSessionName: 'Open',
        sessions: summaries,
      ),
      build: build,
      act: (cubit) => cubit.save(), // write-back to the open session
      verify: (_) => verify(repository.listSessions).called(1),
      expect: () => [
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.working)
            .having((s) => s.currentSessionName, 'current', 'Open')
            .having((s) => s.sessions, 'sessions', summaries),
        isA<SessionState>()
            .having((s) => s.status, 'st', SessionStatus.success)
            .having((s) => s.outcome, 'outcome', SessionOutcome.saved)
            .having((s) => s.currentSessionName, 'current', 'Open')
            .having((s) => s.sessions, 'sessions', summaries),
      ],
    );
  });

  group('close drains admitted session work', () {
    // Shutdown closes Session before its engine and settings owners. A pending
    // repository operation must finish before its state stream closes, while
    // new actions are rejected as soon as close starts.
    test(
      'renameSession finishes before close completes (success path)',
      () async {
        final completer = Completer<void>();
        when(() => repository.renameSession(any(), any()))
            .thenAnswer((_) => completer.future);
        when(repository.listSessions).thenAnswer((_) async => const []);

        final cubit = build();
        final future = cubit.renameSession('x', 'Renamed');

        final closing = cubit.close();
        expect(cubit.isClosed, isFalse);
        completer.complete();

        await expectLater(future, completes);
        await closing;
        expect(cubit.isClosed, isTrue);
      },
    );

    test(
      'renameSession error settles before close (SessionException)',
      () async {
        final completer = Completer<void>();
        when(() => repository.renameSession(any(), any()))
            .thenAnswer((_) => completer.future);
        when(repository.listSessions).thenAnswer((_) async => const []);

        final cubit = build();
        final future = cubit.renameSession('x', 'Renamed');

        final closing = cubit.close();
        expect(cubit.isClosed, isFalse);
        completer.completeError(const SessionNameCollision(slug: 'x'));

        await expectLater(future, completes);
        await closing;
      },
    );

    test('renameSession error settles before close (unknown error)', () async {
      final completer = Completer<void>();
      when(() => repository.renameSession(any(), any()))
          .thenAnswer((_) => completer.future);
      when(repository.listSessions).thenAnswer((_) async => const []);

      final cubit = build();
      final future = cubit.renameSession('x', 'Renamed');

      final closing = cubit.close();
      expect(cubit.isClosed, isFalse);
      completer.completeError(Exception('disk full'));

      await expectLater(future, completes);
      await closing;
    });

    test('refreshSessions completes before close', () async {
      final completer = Completer<List<SessionSummary>>();
      when(repository.listSessions).thenAnswer((_) => completer.future);

      final cubit = build();
      final future = cubit.refreshSessions();

      final closing = cubit.close();
      expect(cubit.isClosed, isFalse);
      completer.complete(const []);

      await expectLater(future, completes);
      await closing;
    });
  });

  group('SessionCubit backing (#1200)', () {
    late BackingFixture backing;
    setUp(() async {
      backing = BackingFixture();
      await backing.start();
      addTearDown(backing.dispose);
    });

    SessionSettingsCoordinator withBacking() => SessionSettingsCoordinator(
      fade: fade,
      looper: looper,
      mix: mixSettings,
      fx: fxPersistence,
      owners: SettingsOwners([
        _LengthOwner(looper),
        ...fade.owners,
        ...backing.settings.owners,
      ]),
      tempo: _TempoOwner(),
      playback: _PlaybackOwner(looper),
      record: _RecordOwner(looper),
      timing: _TimingOwner(looper),
      backing: SessionBackingPort(
        player: backing.player,
        settings: backing.settings,
      ),
    );

    test('Open stops the backing and installs the session setup, loaded '
        'again stopped at 0; capture reads it back', () async {
      final a = await backing.asset('a.wav');
      final b = await backing.asset('b.wav');
      await backing.player.addToPrepared(a);
      await backing.player.play();
      await backing.advance(50);
      final saved = SessionBacking(
        prepared: [SessionBackingItem(digest: b.digest, name: 'b.wav')],
        loaded: SessionBackingItem(digest: b.digest, name: 'b.wav'),
        endMode: BackingEnd.repeat,
        level: 0.4,
        pan: 0.25,
        outputMask: 0x3,
      );
      when(() => repository.bundlePathOf(any()))
          .thenAnswer((_) async => '/b/X');
      when(
        () => repository.open(any(), liveSettings: any(named: 'liveSettings')),
      ).thenAnswer(
        _opened(
          (_) async => (
            session: Session(
              sampleRate: 48000,
              channels: 1,
              baseLengthFrames: 0,
              tracks: const [],
              backing: saved,
              clickPan: -0.5,
            ),
            heardStems: const <(int, int), List<RecordedAudio>>{},
            laneStems: <(int, int), List<RecordedAudio>>{},
          ),
        ),
      );
      when(() => looper.applySession(any())).thenAnswer((_) async {});
      when(repository.listSessions).thenAnswer((_) async => const []);
      final coordinator = withBacking();
      final cubit = SessionCubit(
        controls: SessionControls(),
        log: silentLog,
        captureSettings: coordinator,
        fxPersistence: fxPersistence,
        settings: settings,
        repository: repository,
        looper: looper,
        performance: performance,
        mixSettings: mixSettings,
        mixPersistence: mixPersistence,
        guards: GuardRegistry(),
      );
      addTearDown(cubit.close);

      await cubit.open('X');

      expect(cubit.state.status, isNot(SessionStatus.failure));
      final state = backing.player.state;
      expect(state.prepared.map((i) => i.name), ['b.wav']);
      expect(state.loaded?.digest, b.digest);
      expect(backing.repository.state.loaded, b.digest);
      expect(backing.repository.state.transport, BackingTransport.stopped);
      expect(backing.repository.state.position, 0);
      expect(backing.settings.mix.level, 0.4);
      expect(backing.settings.clickPan, -0.5);
      expect(backing.engine.backingState().endMode, le.BackingEnd.repeat);
      final current = await coordinator.forConversion();
      expect(current.backing, saved);
      expect(current.clickPan, -0.5);
    });

    group('and the memory for the loops (SEG-288)', () {
      late BackingAsset file;
      late SessionCubit cubit;
      late SessionBacking own;
      late List<SessionTrack> tracks;

      setUp(() async {
        own = const SessionBacking();
        tracks = const [];
        file = await backing.asset('a.wav');
        await backing.player.useAsBacking(file);
        expect(backing.repository.heldBytes, isPositive);
        when(() => repository.bundlePathOf(any()))
            .thenAnswer((_) async => '/b/X');
        when(
          () =>
              repository.open(any(), liveSettings: any(named: 'liveSettings')),
        ).thenAnswer(
          _opened(
            (_) async => (
              session: Session(
                sampleRate: 48000,
                channels: 1,
                baseLengthFrames: tracks.isEmpty ? 0 : 128,
                tracks: tracks,
                backing: own,
              ),
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: <(int, int), List<RecordedAudio>>{
                for (final track in tracks)
                  (track.channel, 0): [RecordedSamples(Float32List(128))],
              },
            ),
          ),
        );
        when(() => looper.applySession(any())).thenAnswer((_) async {});
        when(repository.listSessions).thenAnswer((_) async => const []);
        cubit = SessionCubit(
          controls: SessionControls(),
          log: silentLog,
          captureSettings: withBacking(),
          fxPersistence: fxPersistence,
          settings: settings,
          repository: repository,
          looper: looper,
          performance: performance,
          mixSettings: mixSettings,
          mixPersistence: mixPersistence,
          guards: GuardRegistry(),
        );
        addTearDown(cubit.close);
      });

      void fits(bool Function(int freed) answer) => when(
        () => looper.loopsFit(any(), freed: any(named: 'freed')),
      ).thenAnswer((call) => answer(call.namedArguments[#freed] as int? ?? 0));

      test('Open gives them that of the loaded backing', () async {
        fits((freed) => freed >= backing.repository.heldBytes);

        await cubit.open('X');

        expect(cubit.state.error, isNull);
        expect(cubit.state.status, SessionStatus.success);
        expect(backing.repository.heldBytes, 0);
        verify(() => looper.applySession(any())).called(1);
      });

      test('and its own backing is loaded once they are in', () async {
        final b = await backing.asset('b.wav');
        final item = SessionBackingItem(digest: b.digest, name: 'b.wav');
        own = SessionBacking(prepared: [item], loaded: item);
        fits((freed) => freed >= backing.repository.heldBytes);

        await cubit.open('X');

        expect(cubit.state.status, SessionStatus.success);
        expect(backing.repository.state.loaded, b.digest);
        expect(backing.player.state.loaded?.digest, b.digest);
      });

      test('the backing is loaded again when the loops do not fit after '
          'all', () async {
        fits((freed) => freed > 0);

        await cubit.open('X');

        expect(cubit.state.error, SessionError.notEnoughMemory);
        expect(backing.repository.state.loaded, file.digest);
        expect(backing.player.state.loaded?.digest, file.digest);
        verifyNever(() => looper.applySession(any()));
      });

      test('the backing stays when the loops would not fit without it '
          'either', () async {
        fits((_) => false);

        await cubit.open('X');

        expect(cubit.state.error, SessionError.notEnoughMemory);
        expect(backing.repository.state.loaded, file.digest);
      });

      test('nothing is rendered of finished takes from before they are '
          'looked at until the session is open', () async {
        tracks = const [
          SessionTrack(
            fadeAmount: 1,
            reversed: false,
            channel: 0,
            multiple: 1,
            lengthFrames: 128,
            lanes: [
              SessionLane(
                lane: 0,
                volume: 1,
                muted: false,
                outputMask: 1,
                inputChannel: 0,
                layers: [SessionLayer(file: 'track0_lane0_L0.wav')],
                history: TrackHistory.none,
              ),
            ],
          ),
        ];
        when(() => looper.state).thenReturn(
          const LooperState(
            transport: TransportState(deviceRunning: true),
            status: EngineStatus(devicePresent: true),
          ),
        );
        fits((_) => true);

        await cubit.open('X');

        expect(cubit.state.status, SessionStatus.success);
        verifyInOrder([
          () => performance.holdRender(),
          () => looper.loopsFit(any(), freed: any(named: 'freed')),
          () => looper.applySession(any()),
          () => performance.resumeRender(),
        ]);
      });
    });
  });

  group('SessionCubit and the controls (part 6b)', () {
    test(
      'splits the seam across the apply: releases held momentaries BEFORE it '
      '(so the restore lands on the outgoing rig) and tells the controls a '
      'session loaded only AFTER it',
      () async {
        final order = <String>[];
        when(() => repository.bundlePathOf(any()))
            .thenAnswer((_) async => '/b/X');
        when(
          () =>
              repository.open(any(), liveSettings: any(named: 'liveSettings')),
        ).thenAnswer(
          _opened(
            (_) async => (
              session: const Session(
                sampleRate: 48000,
                channels: 1,
                baseLengthFrames: 0,
                tracks: [],
              ),
              heardStems: const <(int, int), List<RecordedAudio>>{},
              laneStems: <(int, int), List<RecordedAudio>>{},
            ),
          ),
        );
        when(() => looper.applySession(any())).thenAnswer((_) async {
          order.add('applySession');
        });
        when(repository.listSessions).thenAnswer((_) async => const []);

        final cubit = SessionCubit(
          log: silentLog,
          guards: GuardRegistry(),
          captureSettings: captureSettings,
          fxPersistence: fxPersistence,
          settings: settings,
          repository: repository,
          looper: looper,
          performance: performance,
          mixSettings: mixSettings,
          mixPersistence: mixPersistence,
          controls: _controls(
            loaded: () => order.add('sessionLoaded'),
            release: () => order.add('releaseHeldBindings'),
            newSession: () => order.add('newSessionStarted'),
          ),
        );
        addTearDown(cubit.close);

        await cubit.open('X');

        expect(order, ['releaseHeldBindings', 'applySession', 'sessionLoaded']);
      },
    );

    test('a FAILED apply never tells the controls a session loaded: the rig '
        'still live keeps its gestures', () async {
      var committed = false;
      when(() => repository.bundlePathOf(any()))
          .thenAnswer((_) async => '/b/X');
      when(
        () => repository.open(any(), liveSettings: any(named: 'liveSettings')),
      ).thenAnswer(
        _opened(
          (_) async => (
            session: const Session(
              sampleRate: 48000,
              channels: 1,
              baseLengthFrames: 0,
              tracks: [],
            ),
            heardStems: const <(int, int), List<RecordedAudio>>{},
            laneStems: <(int, int), List<RecordedAudio>>{},
          ),
        ),
      );
      when(() => looper.applySession(any()))
          .thenThrow(StateError('engine refused the rig'));
      when(repository.listSessions).thenAnswer((_) async => const []);

      final cubit = SessionCubit(
        log: silentLog,
        guards: GuardRegistry(),
        captureSettings: captureSettings,
        fxPersistence: fxPersistence,
        settings: settings,
        repository: repository,
        looper: looper,
        performance: performance,
        mixSettings: mixSettings,
        mixPersistence: mixPersistence,
        controls: _controls(loaded: () => committed = true),
      );
      addTearDown(cubit.close);

      await cubit.open('X');

      expect(cubit.state.status, SessionStatus.failure);
      expect(committed, isFalse);
      verify(looper.stopEngine).called(1);
    });

    void stubOpenX() {
      when(() => repository.bundlePathOf(any()))
          .thenAnswer((_) async => '/b/X');
      when(
        () => repository.open(any(), liveSettings: any(named: 'liveSettings')),
      ).thenAnswer(
        _opened(
          (_) async => (
            session: const Session(
              sampleRate: 48000,
              channels: 1,
              baseLengthFrames: 0,
              tracks: [],
            ),
            heardStems: const <(int, int), List<RecordedAudio>>{},
            laneStems: <(int, int), List<RecordedAudio>>{},
          ),
        ),
      );
      when(() => looper.applySession(any())).thenAnswer((_) async {});
      when(repository.listSessions).thenAnswer((_) async => const []);
    }

    test(
      'a release that throws rolls the mix back and applies nothing',
      () async {
        stubOpenX();
        final persistence = _WriteThenThrowPersistence()..failWrite = false;
        mixPersistence = persistence;
        mixSettings = MixSettingsCoordinator(
          log: silentLog,
          repository: looper,
          persistence: persistence,
          device: () => looper.state.status.deviceName,
        );
        addTearDown(mixSettings.close);
        captureSettings = buildCapture();
        final cubit = build(
          controls: _controls(release: () => throw StateError('release')),
        );
        addTearDown(cubit.close);

        await cubit.open('X');

        expect(cubit.state.status, SessionStatus.failure);
        expect(cubit.state.errorMessage, contains('release'));
        expect(persistence.restores, 1);
        expect(persistence.durable, 'previous mix');
        verifyNever(() => looper.applySession(any()));
      },
    );

    test(
      'a load signal that throws at boot takes the boot-failed path',
      () async {
        stubOpenX();
        final cubit = build(
          controls: _controls(loaded: () => throw StateError('loaded')),
        );
        addTearDown(cubit.close);

        await cubit.open('X');

        expect(cubit.state.status, SessionStatus.failure);
        expect(cubit.state.error, SessionError.bootPersistence);
        expect(cubit.state.bootRecoveryRequired, isTrue);
        expect(cubit.state.errorMessage, contains('loaded'));
        expect(cubit.state.outcome, isNot(SessionOutcome.loaded));
        verify(() => looper.applySession(any())).called(1);
        verify(looper.stopEngine).called(1);
      },
    );
  });
}

/// Answers a stubbed `open` with a bundle that needed no conversion.
Future<OpenedSession> Function(Invocation) _opened(
  FutureOr<SessionBundle> Function(Invocation) answer,
) =>
    (invocation) async => (bundle: await answer(invocation), conversion: null);

/// Session controls following a load with [loaded] and a release with
/// [release], as the control cubit does.
SessionControls _controls({
  void Function()? loaded,
  void Function()? release,
  void Function()? newSession,
}) {
  return SessionControls()..follow(
    loaded: loaded ?? () {},
    release: release ?? () {},
    newSession: newSession,
  );
}

/// The error lines [log] holds.
List<String> _errorLines(RecordingLog log) => [
  for (final line in log.lines)
    if (line.startsWith('E ')) line,
];
