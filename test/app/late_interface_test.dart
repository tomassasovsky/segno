import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/audio_bootstrap.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/app/settings_mix_persistence.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/application/playback_settings.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/settings_owners.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/session/application/session_settings_coordinator.dart';
import 'package:segno/session/session.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/test_log.dart';

/// Refuses to read the mix while [refuse].
class _Store extends FakeKeyValueStore {
  bool refuse = false;

  /// Holds the next read of a mix, as a slow disk would.
  Completer<void>? readGate;

  @override
  Future<String?> getString(String key) async {
    if (key.contains('mix')) {
      final gate = readGate;
      readGate = null;
      await gate?.future;
    }
    if (refuse && key.contains('mix')) throw StateError('unreadable');
    return await super.getString(key);
  }
}

final List<le.TrackSnapshot> _tracks = [
  for (var channel = 0; channel < 8; channel++) const le.TrackSnapshot.empty(),
];

Future<Set<int>> _disabledOutputs(
  SettingsRepository settings,
  String device,
) async => {
  for (var output = 0; output < 4; output++)
    if (await settings.loadOutputEnabled(device: device, output: output) ==
        false)
      output,
};

class _Performance extends Mock implements PerformanceRepository;

/// The saved sessions, in memory: a fake clock does no file work. What a save
/// writes and compares is the repository's own.
class _Sessions extends SessionRepository {
  new(le.AudioEngine engine)
    : super(engine: engine, guards: GuardRegistry(), syncDirectory: _none);

  static void _none(String _) {}

  final saved = <SessionId, Session>{};
  int _ids = 0;

  /// Sees each save, with what it writes.
  void Function(SessionSettings settings, Session written)? onSave;

  /// Runs once, while a New session has captured the rig and not applied it.
  void Function()? beforeNewId;

  /// Sees a session as soon as it is live.
  void Function(Session session)? onOpened;

  @override
  Future<String> bundlePathOf(SessionId id) async => id;

  @override
  Future<SessionId> newSessionId() async {
    final before = beforeNewId;
    beforeNewId = null;
    before?.call();
    return 'session ${++_ids}';
  }

  @override
  Future<void> releaseSessionId(SessionId id) async => saved.remove(id);

  @override
  void noteOpened(SessionId id) {
    // A New session has no file yet.
    if (saved[id] case final session?) onOpened?.call(session);
  }

  @override
  Future<List<SessionSummary>> listSessions() async => const [];

  @override
  Future<List<String>> listFolders() async => const [];

  @override
  Future<({SessionBundle bundle, SessionConversion? conversion})> open(
    String directory, {
    FutureOr<SessionSettings> Function()? liveSettings,
  }) async => (
    bundle: (
      session: saved[directory]!,
      laneStems: const <(int, int), List<Float32List>>{},
      heardStems: const <(int, int), List<Float32List>>{},
    ),
    conversion: null,
  );

  @override
  Future<Session> save(
    String directory, {
    required SessionSettings settings,
    SessionChains chains = const SessionChains(),
    String? name,
    bool Function()? captureStillValid,
    String? setupOf,
  }) async {
    final live = liveSession(settings: settings, chains: chains);
    final stored = settings.interfaceKnown
        ? null
        : saved[directory] ?? saved[setupOf];
    final written = stored == null
        ? live
        : Session.fromJson({
            ...live.toJson(),
            for (final key in ['inputSetup', 'outputSetup'])
              key: ?stored.toJson()[key],
          });
    onSave?.call(settings, written);
    return saved[directory] = written;
  }

  @override
  Future<Session?> saveKeepingAudio(
    String directory, {
    required SessionSettings settings,
    SessionChains chains = const SessionChains(),
    String? name,
    bool Function()? captureStillValid,
  }) => save(directory, settings: settings, chains: chains);
}

/// One launch of the console over a shared store.
class _Console {
  new(this.store) {
    engine.nextSnapshot = const le.EngineSnapshot.initial().copyWith(
      isRunning: true,
      sampleRate: 48000,
      bufferFrames: 128,
      inputChannels: 4,
      outputChannels: 4,
      tracks: _tracks,
    );
    looper = LooperRepository(engine: engine, ticker: ticker.stream);
    settings = SettingsRepository(store: store);
    mix = testMixSettings(looper, settings: settings);
    sub = mix.failures.listen(failures.add);
  }

  final _Store store;
  final engine = FakeAudioEngine();
  final ticker = StreamController<void>.broadcast();
  final failures = <MixSettingsOutcome>[];
  late final LooperRepository looper;
  late final SettingsRepository settings;
  late final MixSettingsCoordinator mix;
  late final StreamSubscription<MixSettingsOutcome> sub;

  late final sessions = _Sessions(engine);
  late final SessionCubit session;
  late final MonitorCubit monitors;
  final _owners = <Future<void> Function()>[];

  /// Starts the sessions, as the app does once audio has booted.
  Future<void> startSessions() async {
    final tempo = TempoSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
    );
    final playback = PlaybackSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
    );
    final record = RecordSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
    );
    final timing = RecordTimingSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
    );
    final fade = FadeSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
      blocked: () => false,
      sessionBlocked: () => false,
    );
    await tempo.load();
    await playback.load();
    await record.load();
    await timing.load();
    await fade.load();
    final fx = FxChainPersistence(looper: looper);
    final performance = _Performance();
    when(performance.disarmForSessionChange)
        .thenAnswer((_) async => EngineResult.ok);
    session = SessionCubit(
      controls: SessionControls(),
      log: silentLog,
      guards: GuardRegistry(),
      settings: settings,
      repository: sessions,
      looper: looper,
      performance: performance,
      mixSettings: mix,
      mixPersistence: SettingsMixPersistence(settings),
      fxPersistence: fx,
      captureSettings: SessionSettingsCoordinator(
        fade: fade,
        looper: looper,
        mix: mix,
        fx: fx,
        owners: SettingsOwners([
          ...tempo.owners,
          ...playback.owners,
          ...record.owners,
          ...timing.owners,
          ...fade.owners,
        ]),
        tempo: tempo,
        playback: playback,
        record: record,
        timing: timing,
      ),
    );
    monitors = MonitorCubit(
      repository: looper,
      settings: settings,
      mixSettings: mix,
      fxPersistence: fx,
    );
    _owners.addAll([
      session.close,
      monitors.close,
      timing.close,
      record.close,
      playback.close,
      tempo.close,
      fade.close,
      fx.close,
    ]);
    final loaded = mix.onInterfaceLoaded;
    mix.onInterfaceLoaded = (left) {
      byHand.clear();
      if (refuseAfterLoad) engine.mixResult = le.EngineResult.notReady;
      refuseAfterLoad = false;
      loaded?.call(left);
    };
    await monitors.load();
    await session.recordBaseline();
  }

  /// Refuses every mix from when the next interface is loaded.
  bool refuseAfterLoad = false;

  /// The left inputs of the pairs linked by hand since the interface was
  /// loaded: that changes nothing in how either input is heard.
  final byHand = <int>{};

  /// The right inputs that are not heard live as the left one of their pair.
  Map<int, Object> get halfHeard {
    Object of(int input) => (
      looper.monitorMode(input),
      looper.monitorOutput(input),
      looper.monitorMuted(input),
      looper.monitorVolume(input),
    );
    return {
      // Until the interface is loaded, its pairs may be on their way.
      if (mix.interfaceKnown)
        for (final left in looper.inputSetup.pairs.keys.where(
          (left) => !byHand.contains(left),
        ))
          if (of(left) != of(left + 1)) left: (of(left), of(left + 1)),
    };
  }

  bool get unsaved {
    session.checkUnsavedChanges();
    return session.state.unsavedChanges;
  }

  /// Puts the first track in [state], without audio when it records or is
  /// empty.
  void track(le.TrackState state) {
    engine.nextSnapshot = engine.nextSnapshot.copyWith(
      tracks: [
        le.TrackSnapshot(
          state: state,
          volume: 1,
          muted: false,
          lengthFrames: state == le.TrackState.playing ? 480 : 0,
          undoDepth: 0,
          rms: 0,
          peak: 0,
        ),
        ..._tracks.skip(1),
      ],
    );
    ticker.add(null);
  }

  bool get recording =>
      engine.nextSnapshot.tracks.first.state == le.TrackState.recording;

  Future<AutoStartResult> boot({bool present = true, String name = 'A'}) {
    engine
      ..runningDeviceName = name
      ..startResult = present ? le.EngineResult.ok : le.EngineResult.device;
    return tryAutoStartEngine(
      repository: looper,
      settings: settings,
      mixSettings: mix,
    );
  }

  /// Opens interface [name], as the recovery and the audio setup do.
  void plugIn(String name) {
    engine
      ..runningDeviceName = name
      ..startResult = le.EngineResult.ok;
    expect(
      looper.startEngine(EngineConfig(playbackDeviceId: 'id $name')),
      EngineResult.ok,
    );
  }

  /// Leaves every mix sent from now on without a receipt.
  void holdReceipts() => engine
    ..publishMixCommands = false
    ..commandsAreSettled = false;

  void giveReceipts() => engine
    ..publishMixCommands = true
    ..commandsAreSettled = true
    ..publishMix();

  /// Longer than the wait for a receipt.
  Future<void> outlast() =>
      Future<void>.delayed(const Duration(milliseconds: 700));

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 60));

  /// Closes everything without waiting: in a fake clock the futures a stream
  /// returns on cancel never complete.
  void abandon(void Function(Duration) elapse) {
    for (final close in [..._owners, mix.close, looper.dispose]) {
      unawaited(close());
      elapse(const Duration(seconds: 1));
    }
  }

  Future<void> close() async {
    for (final close in _owners) {
      await close();
    }
    await mix.close();
    await sub.cancel();
    await looper.dispose();
    await ticker.close();
  }
}

void main() {
  late _Store store;
  late SettingsRepository settings;

  setUp(() async {
    store = _Store();
    settings = SettingsRepository(store: store);
    await settings.saveAudioConfig(
      const StoredAudioConfig(
        sampleRate: 48000,
        bufferFrames: 128,
        playbackDeviceId: 'id A',
        captureDeviceId: 'id A',
      ),
    );
  });

  _Console console() {
    final console = _Console(store);
    addTearDown(console.close);
    return console;
  }

  Future<void> seedA() => settings.seedInputSetup('A', (
    trimDb: {0: -6},
    pan: {3: 0.5},
    pairs: {0: 0.2},
  ));
  final setupA = InputSetup(
    trimDb: const {0: -6},
    pan: const {3: 0.5},
    pairs: const {0: 0.2},
  );

  test('started with no interface: what is saved loads when one is plugged '
      'in, and an edit saves over none of it', () async {
    await seedA();
    await settings.seedTrackPan(1, -0.5);
    await settings.seedLaneVolume(2, 0, 0.5);
    await settings.saveOutputEnabled(device: 'A', output: 2, enabled: false);
    await settings.saveLaneMute(3, 0, muted: true);

    final first = console();
    final result = await first.boot(present: false);
    expect(result.started, isFalse);
    expect(result.recoveryConfig, isNotNull);

    // An edit before there is any interface.
    expect((await first.mix.setTrackVolume(0.75)).isOk, isTrue);
    first.plugIn('A');
    // The very first edit, before the load had a chance to run on its own.
    final edited = await first.mix.setInputTrimDb(input: 1, db: 3);
    expect(edited.isOk, isTrue, reason: '${edited.status} ${edited.error}');
    await first.settle();

    final expected = setupA.withTrim(1, 3);
    expect(first.looper.inputSetup, expected);
    expect(first.engine.inputTrim[0], closeTo(0.501, 1e-3));
    expect(first.looper.outputEnabled(2), isFalse);
    expect(first.looper.trackPans[1], -0.5);
    expect(first.engine.laneMute[(3, 0)], isTrue);
    expect(first.failures, isEmpty);

    final second = console();
    expect((await second.boot()).started, isTrue);
    expect(second.looper.inputSetup, expected);
    final mix = second.looper.mixSettingsSnapshot;
    expect(mix.trackLevels[0], 0.75);
    expect(mix.trackPans[1], -0.5);
    expect(mix.laneLevels[(2, 0)], 0.5);
    expect(second.looper.outputEnabled(2), isFalse);
  });

  test('two interfaces keep their own setup, there and back', () async {
    await seedA();
    await settings.seedInputSetup('B', (
      trimDb: {2: 12},
      pan: {},
      pairs: {2: 0},
    ));
    await settings.saveOutputEnabled(device: 'A', output: 1, enabled: false);
    final setupB = InputSetup(trimDb: const {2: 12}, pairs: const {2: 0});

    final rig = console();
    await rig.boot();
    expect(rig.looper.inputSetup, setupA);
    expect(rig.looper.outputEnabled(1), isFalse);

    // No edit: it loads on its own.
    rig.plugIn('B');
    await rig.settle();
    expect(rig.looper.inputSetup, setupB);
    expect(rig.looper.outputEnabled(1), isTrue);
    expect((await rig.mix.setTrackVolume(0.5)).isOk, isTrue);
    expect((await rig.mix.setOutputLevel(bus: 1, level: 0.5)).isOk, isTrue);

    rig.plugIn('A');
    expect((await rig.mix.setTrackVolume(0.6)).isOk, isTrue);
    expect(rig.looper.inputSetup, setupA);
    expect(rig.looper.outputSetup, const OutputSetup());
    expect(rig.looper.outputEnabled(1), isFalse);

    expect((await settings.loadMixSettings('A')).inputSetup.trimDb, {0: -6});
    final savedB = await settings.loadMixSettings('B');
    expect(savedB.inputSetup.trimDb, {2: 12});
    expect(savedB.inputSetup.pairs, {2: 0});
    expect(savedB.outputSetup.level, {1: 0.5});
    expect(rig.failures, isEmpty);
  });

  test('an interface with nothing saved opens at the defaults', () async {
    await seedA();
    final rig = console();
    await rig.boot();

    rig.plugIn('B');
    expect((await rig.mix.setTrackVolume(0.5)).isOk, isTrue);

    expect(rig.looper.inputSetup, const InputSetup.empty());
    expect(rig.engine.inputTrim[0], 1);
    final savedB = await settings.loadMixSettings('B');
    expect(savedB.inputSetup.trimDb, isEmpty);
    expect(savedB.inputSetup.pairs, isEmpty);
    expect((await settings.loadMixSettings('A')).inputSetup.trimDb, {0: -6});
  });

  test('the same interface coming back keeps what plays', () async {
    await seedA();
    final rig = console();
    await rig.boot();
    expect((await rig.mix.setInputTrimDb(input: 0, db: -9)).isOk, isTrue);
    rig.plugIn('A');
    await rig.settle();
    expect(rig.looper.inputSetup.trimDbOf(0), -9);
  });

  test('a setup that cannot be read is never saved over; the next edit '
      'reads it again', () async {
    await seedA();
    await settings.seedInputSetup('B', (trimDb: {2: 12}, pan: {}, pairs: {}));
    final rig = console();
    await rig.boot();

    store.refuse = true;
    rig.plugIn('B');
    await rig.settle();
    expect(rig.failures.map((f) => f.status), [
      MixSettingsStatus.storageFailed,
    ]);
    rig.failures.clear();
    expect((await rig.mix.setInputTrimDb(input: 0, db: 1)).isOk, isFalse);
    await rig.settle();
    expect(rig.failures.map((f) => f.status), [
      MixSettingsStatus.storageFailed,
    ]);

    store.refuse = false;
    expect((await settings.loadMixSettings('B')).inputSetup.trimDb, {2: 12});
    expect((await rig.mix.setTrackVolume(0.5)).isOk, isTrue);
    expect(rig.looper.inputSetup.trimDb, {2: 12});
  });

  test('a pair comes back over tracks that record one of its inputs, and '
      'the empty ones record both', () async {
    await settings.seedInputSetup('B', (trimDb: {}, pan: {}, pairs: {0: 0}));
    final rig = console();
    await rig.boot();
    rig.plugIn('B');
    await rig.settle();
    expect(rig.looper.inputSetup.pairs, {0: 0});
    expect(rig.looper.laneCount(0), 2);
    expect((await settings.loadMixSettings('B')).laneCounts[0], 2);
    expect(rig.failures, isEmpty);
  });

  Future<void> seedTrims(Map<String, double> trims) async {
    for (final MapEntry(:key, :value) in trims.entries) {
      await settings.seedInputSetup(key, (
        trimDb: {0: value},
        pan: {},
        pairs: {},
      ));
    }
  }

  Future<double?> savedTrim(String device) async =>
      (await settings.loadMixSettings(device)).inputSetup.trimDb[0];

  test('a load cut short leaves no setup under the interface that comes '
      'back', () async {
    await seedTrims({'A': -6, 'B': 12});
    final rig = console();
    await rig.boot();

    // The setup of B is live or on its way, and has no receipt yet.
    rig
      ..holdReceipts()
      ..plugIn('B');
    await rig.settle();
    rig
      ..plugIn('A')
      ..giveReceipts();
    await rig.settle();
    expect(rig.looper.inputSetup.trimDb, {0: -6});

    expect((await rig.mix.setTrackVolume(0.5)).isOk, isTrue);
    expect(await savedTrim('A'), -6);
    expect(await savedTrim('B'), 12);
  });

  test('a setup that never got its receipt is not taken for the one of the '
      'interface that comes back', () async {
    await seedTrims({'A': -6, 'B': 12});
    final rig = console();
    await rig.boot();

    final gate = store.readGate = Completer<void>();
    rig.plugIn('B');
    await rig.settle();
    // The start of B has its receipt; the setup of B never gets one.
    rig.holdReceipts();
    gate.complete();
    await rig.outlast();
    expect(rig.mix.recoveryRequired, isTrue);
    // Opening A lands what is owed: the setup of B.
    rig
      ..plugIn('A')
      ..giveReceipts();
    await rig.settle();

    expect(rig.looper.inputSetup.trimDb, {0: -6});
    expect((await rig.mix.setTrackVolume(0.5)).isOk, isTrue);
    expect(await savedTrim('A'), -6);
    expect(await savedTrim('B'), 12);
  });

  test('an interface that opens while another one is loading is loaded '
      'after it, and an edit made then is kept', () async {
    await seedTrims({'A': -6, 'B': 12, 'C': 3});
    final rig = console();
    await rig.boot();

    final gate = store.readGate = Completer<void>();
    rig.plugIn('B');
    await rig.settle();
    rig.plugIn('C');
    final edit = rig.mix.setInputTrimDb(input: 1, db: 5);
    gate.complete();
    expect((await edit).isOk, isTrue);
    await rig.settle();

    expect(rig.looper.inputSetup.trimDb, {0: 3, 1: 5});
    expect(await savedTrim('B'), 12);
    expect((await settings.loadMixSettings('C')).inputSetup.trimDb, {
      0: 3,
      1: 5,
    });
    expect(rig.failures, isEmpty);
  });

  test('an interface opened again while it was loading is loaded without an '
      'edit', () async {
    await seedTrims({'A': -6, 'B': 12});
    final rig = console();
    await rig.boot();

    final gate = store.readGate = Completer<void>();
    rig.plugIn('B');
    await rig.settle();
    rig.plugIn('B');
    gate.complete();
    await rig.settle();

    expect(rig.looper.inputSetup.trimDb, {0: 12});
    expect(rig.failures, isEmpty);
  });

  test(
    'Retry of an owed mix loads the interface that opened meanwhile',
    () async {
      await seedTrims({'A': -6, 'B': 12});
      final rig = console();
      await rig.boot();

      rig
        ..holdReceipts()
        ..plugIn('B');
      await rig.outlast();
      expect(rig.mix.recoveryRequired, isTrue);

      rig.giveReceipts();
      expect((await rig.mix.recover()).isOk, isTrue);
      await rig.settle();
      expect(rig.looper.inputSetup.trimDb, {0: 12});
      expect((await rig.mix.setTrackVolume(0.5)).isOk, isTrue);
      expect(await savedTrim('A'), -6);
      expect(await savedTrim('B'), 12);
    },
  );

  test('an output switched off while a setup loads stays off, live and '
      'saved', () async {
    await seedTrims({'A': -6, 'B': 12});
    final rig = console();
    await rig.boot();

    final gate = store.readGate = Completer<void>();
    rig.plugIn('B');
    await rig.settle();
    final toggled = rig.mix.setOutputEnabled(output: 1, enabled: false);
    gate.complete();
    expect((await toggled).isOk, isTrue);

    expect(rig.looper.outputEnabled(1), isFalse);
    expect(await _disabledOutputs(settings, 'B'), {1});
    expect(await _disabledOutputs(settings, 'A'), isEmpty);
  });

  test('started with no interface and a chain that cannot be read: the '
      'interface can still come back', () async {
    await settings.saveLaneEffects(0, 0, '{broken');
    final rig = console();
    final result = await rig.boot(present: false);
    expect(result.recoveryConfig?.playbackDeviceId, 'id A');
  });

  test('a New session keeps the setup of the interface that is open, also '
      'when that one failed to load before', () async {
    await seedTrims({'A': -6, 'B': 12});
    await settings.seedInputSetup('B', (
      trimDb: {0: 12},
      pan: {1: 1},
      pairs: {},
    ));
    final rig = console();
    await rig.boot();
    await rig.startSessions();
    store.refuse = true;
    rig.plugIn('B');
    await rig.settle();
    expect(rig.mix.interfaceKnown, isFalse);
    store.refuse = false;

    await rig.session.newLoop();
    expect(rig.session.state.status, SessionStatus.success);
    expect(await savedTrim('B'), 12);
    expect(await savedTrim('A'), -6);
    expect(rig.looper.inputSetup.trimDb, {0: 12});
    expect(rig.sessions.saved.values.last.inputPans, {1: 1});
  });

  test('a New session started as another interface opens takes nothing from '
      'the one before', () async {
    await seedTrims({'A': -6, 'B': 12});
    final rig = console();
    await rig.boot();
    await rig.startSessions();
    rig.sessions.beforeNewId = () => rig.plugIn('B');

    await rig.session.newLoop();
    await rig.settle();
    expect(rig.session.state.status, SessionStatus.failure);
    expect(await savedTrim('B'), 12);
    expect(await savedTrim('A'), -6);
    expect(rig.looper.inputSetup.trimDb, {0: 12});
  });

  test('a session saved while the setup of the interface is not loaded '
      'leaves it out', () async {
    await settings.seedInputSetup('A', (trimDb: {}, pan: {1: 1}, pairs: {}));
    final rig = console();
    await rig.boot();
    await rig.startSessions();
    store.refuse = true;
    rig.plugIn('B');
    await rig.settle();

    SessionSettings? written;
    rig.sessions.onSave = (settings, _) => written = settings;
    await rig.session.saveAs('Set');
    expect(rig.session.state.status, SessionStatus.success);
    expect(written!.interfaceKnown, isFalse);
    expect(written!.inputPans, isEmpty);
  });

  test('Save as while the setup of the interface is not loaded keeps the one '
      'the open session was saved with', () async {
    await seedA();
    final rig = console();
    await rig.boot();
    await rig.startSessions();
    await rig.session.saveAs('One');
    store.refuse = true;
    rig.plugIn('B');
    await rig.settle();

    await rig.session.saveAs('Two');
    expect(rig.session.state.status, SessionStatus.success);
    expect(rig.sessions.saved.values.last.inputPans, {3: 0.5});
  });

  for (final (name, act) in <(String, Future<void> Function(SessionCubit))>[
    ('New', (session) => session.newLoop()),
    (
      'Open',
      (session) async {
        final id = session.state.currentSessionId!;
        await session.saveAs('Other');
        await session.open(id);
        expect(session.state.currentSessionId, id);
      },
    ),
  ]) {
    test('an output or pan edit after $name with no interface is one of the '
        'session', () async {
      await seedTrims({'A': -6});
      for (final output in [true, false]) {
        final rig = console();
        await rig.boot(present: false);
        await rig.startSessions();
        await rig.session.saveAs('Set $output');
        await act(rig.session);
        expect(rig.session.state.status, SessionStatus.success);
        rig.plugIn('A');
        await rig.settle();
        expect(rig.unsaved, isFalse);
        final edited = output
            ? await rig.mix.setOutputLevel(bus: 0, level: 0.5)
            : await rig.mix.setInputPan(input: 3, pan: 0.5);
        expect(edited.isOk, isTrue);
        expect(rig.unsaved, isTrue, reason: 'output $output');
      }
    });
  }

  test('an empty track whose edit for a new pair was refused gets it with the '
      'next edit, and that is no edit of the session', () async {
    await settings.seedInputSetup('B', (trimDb: {}, pan: {}, pairs: {0: 0}));
    final rig = console();
    await rig.boot();
    await rig.startSessions();
    expect((await rig.mix.setTrackVolume(0.5)).isOk, isTrue);
    await rig.session.saveAs('Set');
    rig
      ..refuseAfterLoad = true
      ..plugIn('B');
    await rig.settle();
    expect(rig.looper.inputSetup.pairs, {0: 0});
    expect(rig.looper.mixSettingsSnapshot.loneSideOf(0, 0), isNotNull);
    final refused = rig.failures.length;
    await rig.settle();
    expect(rig.failures, hasLength(refused), reason: 'not again on its own');

    rig.engine.mixResult = le.EngineResult.ok;
    expect((await rig.mix.setTrackVolume(0.5)).isOk, isTrue);
    await rig.settle();
    expect(rig.looper.mixSettingsSnapshot.loneSideOf(0, 0), isNull);
    expect(rig.unsaved, isFalse);
  });

  test('Retry that lands an owed mix worked, also when the setup of the '
      'interface still cannot be read', () async {
    await seedTrims({'A': -6, 'B': 12});
    final rig = console();
    await rig.boot();
    rig
      ..holdReceipts()
      ..plugIn('B');
    await rig.outlast();
    expect(rig.mix.recoveryRequired, isTrue);
    rig.failures.clear();

    store.refuse = true;
    rig.giveReceipts();
    expect((await rig.mix.recover()).isOk, isTrue);
    await rig.settle();
    expect(rig.mix.recoveryRequired, isFalse);
    expect(rig.failures.map((f) => f.status), [
      MixSettingsStatus.storageFailed,
    ]);
  });

  test('a pair an interface brings is heard as its left input, and still is '
      'after a restart', () async {
    await settings.seedInputSetup('B', (trimDb: {}, pan: {}, pairs: {0: 0}));
    final rig = console();
    await rig.boot();
    await rig.startSessions();
    await rig.monitors.setMode(0, MonitorMode.on);
    await rig.monitors.setOutputMask(0, 4);
    await rig.monitors.setVolume(0, 0.5);
    await rig.monitors.setMute(1, muted: true);
    await rig.session.saveAs('Set');

    rig.plugIn('B');
    await rig.settle();
    expect(rig.looper.inputSetup.pairs, {0: 0});
    expect(rig.halfHeard, isEmpty);
    expect(rig.looper.monitorMode(1), MonitorMode.on);
    expect(rig.looper.monitorOutput(1), 4);
    expect(rig.looper.monitorVolume(1), 0.5);
    expect(rig.looper.monitorMuted(1), isFalse);
    expect(rig.unsaved, isFalse);

    // Heard apart again, and the pair is there before the monitors are read.
    rig.plugIn('A');
    await rig.settle();
    await rig.monitors.setMode(1, MonitorMode.off);
    await rig.settle();
    await settings.saveAudioConfig(
      const StoredAudioConfig(
        sampleRate: 48000,
        bufferFrames: 128,
        playbackDeviceId: 'id B',
        captureDeviceId: 'id B',
      ),
    );
    final next = console();
    await next.boot(name: 'B');
    await next.startSessions();
    expect(next.looper.inputSetup.pairs, {0: 0});
    expect(next.halfHeard, isEmpty);
    expect(next.looper.monitorMode(1), MonitorMode.on);
  });

  test('another interface is no edit of the session; an edit made on it '
      'is', () async {
    await seedTrims({'A': -6});
    // The empty tracks record both sides of its pair.
    await settings.seedInputSetup('B', (
      trimDb: {0: 12},
      pan: {5: 0.5},
      pairs: {0: 0},
    ));
    final rig = console();
    await rig.boot(present: false);
    await rig.startSessions();
    bool unsaved() {
      rig.session.checkUnsavedChanges();
      return rig.session.state.unsavedChanges;
    }

    for (final name in ['A', 'B', 'A']) {
      rig.plugIn(name);
      await rig.settle();
      expect(unsaved(), isFalse, reason: name);
    }
    await rig.session.newLoop();
    expect(rig.sessions.saved, hasLength(1), reason: 'only the new one');

    expect((await rig.mix.setInputTrimDb(input: 0, db: 2)).isOk, isTrue);
    expect(unsaved(), isFalse, reason: 'the console keeps the trims');
    expect((await rig.mix.setInputPan(input: 1, pan: 0.5)).isOk, isTrue);
    expect(unsaved(), isTrue);
    rig.plugIn('B');
    await rig.settle();
    expect(unsaved(), isTrue, reason: 'the edit was not saved in between');
  });

  test('a session opened with no interface leaves the setup of the one that '
      'comes back alone', () async {
    await seedTrims({'A': -6});
    final rig = console();
    await rig.boot(present: false);
    await rig.startSessions();
    await rig.session.saveAs('Set');
    final id = rig.sessions.saved.keys.single;
    await rig.session.newLoop();
    rig.plugIn('A');
    await rig.settle();
    rig.looper.stopEngine();
    await rig.settle();

    await rig.session.open(id);
    expect(rig.session.state.status, SessionStatus.success);
    rig.plugIn('A');
    await rig.settle();
    expect(rig.looper.inputSetup.trimDb, {0: -6});
    expect((await rig.mix.setTrackVolume(0.5)).isOk, isTrue);
    expect(await savedTrim('A'), -6);
  });

  test('a setup that links a pair a take is recording loads when the take '
      'ends; the other edits work meanwhile', () async {
    await settings.seedInputSetup('B', (
      trimDb: {0: 12},
      pan: {},
      pairs: {0: 0},
    ));
    final rig = console();
    await rig.boot();
    final gate = store.readGate = Completer<void>();
    rig.plugIn('B');
    await rig.settle();
    rig.track(le.TrackState.recording);
    gate.complete();
    await rig.settle();

    expect(rig.failures, isEmpty);
    expect((await rig.mix.setTrackVolume(0.5)).isOk, isTrue);
    expect(rig.failures, isEmpty);
    expect((await rig.mix.setInputTrimDb(input: 0, db: 1)).isOk, isFalse);
    await rig.settle();
    expect(rig.failures, hasLength(1));
    expect(await savedTrim('B'), 12);

    rig.track(le.TrackState.playing);
    await rig.settle();
    expect(rig.looper.inputSetup.pairs, {0: 0});
    expect(rig.looper.inputSetup.trimDb, {0: 12});
    expect(rig.failures, hasLength(1));
  });

  test('a loaded pair whose effects do not fit twice is held', () async {
    await settings.seedInputSetup('B', (trimDb: {}, pan: {}, pairs: {2: 0}));
    final rig = console();
    rig.engine.nextSnapshot = rig.engine.nextSnapshot.copyWith(
      sampleRate: 96000,
      bufferFrames: 64,
    );
    await rig.boot();
    List<TrackEffect> big() => [
      for (final type in [
        TrackEffectType.dualOctaver,
        TrackEffectType.wah,
        TrackEffectType.compressor,
        TrackEffectType.overdrive,
        TrackEffectType.ampCab,
        TrackEffectType.chorus,
        TrackEffectType.roomVerb,
        TrackEffectType.modeDelay,
        TrackEffectType.eq,
      ])
        BuiltInEffect(type: type, placement: FxPlacement.pre),
    ];
    for (final input in [0, 2]) {
      expect(
        rig.looper.setMonitorEffects(input: input, effects: big()),
        EngineResult.ok,
      );
    }
    rig.plugIn('B');
    await rig.settle();
    expect(rig.looper.inputSetup.pairs, {2: 0});
    expect(rig.looper.state.fxHeld, isNotEmpty);
    expect(rig.looper.fxRoomNs, greaterThanOrEqualTo(0));
  });

  test('an output switched while the engine owes a mix says it was '
      'refused', () async {
    await seedTrims({'A': -6, 'B': 12});
    final rig = console();
    await rig.boot();
    rig
      ..holdReceipts()
      ..plugIn('B');
    await rig.outlast();
    expect(rig.mix.recoveryRequired, isTrue);
    rig.failures.clear();

    expect(
      (await rig.mix.setOutputEnabled(output: 1, enabled: false)).isOk,
      isFalse,
    );
    await rig.settle();
    expect(rig.failures.map((f) => f.status), [
      MixSettingsStatus.recoveryRequired,
    ]);
  });

  // Whatever happens, an interface keeps the last edits made while it was
  // the open one, and neither it nor a session saved on it gets a value of
  // another one.
  for (var seed = 0; seed < 60; seed++) {
    test('random use of three interfaces keeps their setups apart, seed '
        '$seed', () {
      fakeAsync((async) {
        final random = Random(seed);
        final log = <String>[];
        T run<T>(Future<T> Function() action) {
          late T value;
          var done = false;
          unawaited(
            action().then((result) {
              value = result;
              done = true;
            }),
          );
          for (var i = 0; i < 400 && !done; i++) {
            async.elapse(const Duration(milliseconds: 10));
          }
          expect(done, isTrue, reason: 'it never ended: $log');
          return value;
        }

        final store = _Store();
        final settings = SettingsRepository(store: store);
        const names = ['A', 'B', 'C'];
        final model = {
          for (final (index, name) in names.indexed)
            name: (
              trims: {0: -3.0 - index},
              pans: {5: -(index + 1) / 10},
              pairs: {if (index < 2) index * 2: (index + 1) / 10},
              off: {index},
            ),
        };
        // Every trim, pan and balance is set once, so it tells whose it is.
        final owners = <double, Set<String>>{
          for (final MapEntry(key: name, value: setup) in model.entries)
            for (final value in [
              ...setup.trims.values,
              ...setup.pans.values,
              ...setup.pairs.values,
            ])
              value: {name},
        };
        void expectOwned(Iterable<double> values, String name, String what) {
          for (final value in values) {
            // A pair just linked is in the middle.
            if (value == 0) continue;
            expect(
              owners[value],
              contains(name),
              reason: '$value in $what, $name\n$log',
            );
          }
        }

        run(() async {
          for (final MapEntry(key: name, value: setup) in model.entries) {
            await settings.seedInputSetup(name, (
              trimDb: setup.trims,
              pan: setup.pans,
              pairs: setup.pairs,
            ));
            await settings.saveOutputEnabled(
              device: name,
              output: setup.off.single,
              enabled: false,
            );
          }
          await settings.saveAudioConfig(
            const StoredAudioConfig(
              sampleRate: 48000,
              bufferFrames: 128,
              playbackDeviceId: 'id A',
              captureDeviceId: 'id A',
            ),
          );
        });

        ({
          Map<int, double> trims,
          Map<int, double> pans,
          Map<int, double> pairs,
          Set<int> off,
        })
        saved(String name) => run(() async {
          final mix = await settings.loadMixSettings(name);
          final off = await _disabledOutputs(settings, name);
          return (
            trims: mix.inputSetup.trimDb,
            pans: mix.inputSetup.pan,
            pairs: mix.inputSetup.pairs,
            off: off,
          );
        });

        final saves = <void Function()>[];

        /// Sees the saves and opens of [rig] from now on.
        void watch(_Console rig) {
          String open() => rig.looper.state.status.deviceName;
          rig.sessions
            ..onSave = (settings, written) {
              final current =
                  rig.sessions.saved[rig.session.state.currentSessionId];
              if (!settings.interfaceKnown && current != null) {
                saves.add(() {
                  final reason = 'the settings of the session saved\n$log';
                  expect(written.inputPans, current.inputPans, reason: reason);
                  expect(
                    written.outputSetup,
                    current.outputSetup,
                    reason: reason,
                  );
                });
              }
              if (!settings.interfaceKnown || open().isEmpty) return;
              final pans = settings.inputPans.values;
              final name = open();
              // Checked after the round: a throw here is a failed save.
              saves.add(() => expectOwned(pans, name, 'a saved session'));
            }
            ..onOpened = (session) {
              rig.byHand.clear();
              for (final value in session.inputPans.values) {
                owners[value]?.add(open());
              }
            };
        }

        var rig = _Console(store);
        run(() => rig.boot(present: seed.isEven));
        run(() => rig.startSessions());
        watch(rig);
        var edits = 0;
        var named = 0;
        double unique() => ++edits / 4096;

        for (var round = 0; round < 25; round++) {
          final submitted = <String, Map<int, List<double>>>{};
          final panned = <String, List<double>>{};
          final paired = <String, Map<int, List<double?>>>{};
          final toggled = <String, Map<int, bool>>{};
          var sessionsBusy = 0;
          var sessionOpened = false;
          // A take that never ends would keep a New session waiting.
          void onSession(String what, Future<void> Function() action) {
            if (rig.recording || sessionsBusy > 0) return;
            log.add(what);
            sessionsBusy++;
            unawaited(action().whenComplete(() => sessionsBusy--));
          }

          // Opening an interface ends the take.
          void open(String name) {
            if (rig.recording) rig.track(le.TrackState.empty);
            rig.engine.runningDeviceName = name;
            rig.looper.startEngine(EngineConfig(playbackDeviceId: 'id $name'));
          }

          final outcomes = <Future<MixSettingsOutcome>>[];
          log.add('round $round');
          Completer<void>? gate;
          for (var step = random.nextInt(8) + 1; step > 0; step--) {
            final device = rig.looper.state.status.deviceName;
            switch (random.nextInt(30)) {
              case 0 || 1 || 2:
                final name = names[random.nextInt(3)];
                log.add('open $name');
                open(name);
              case 3:
                log.add('close');
                rig.looper.stopEngine();
              case 4:
                log.add('hold receipts');
                rig.holdReceipts();
              case 5:
                log.add('give receipts');
                rig.giveReceipts();
              case 6:
                log.add('refuse');
                rig.engine.mixResult = le.EngineResult.notReady;
              case 7:
                log.add('unreadable');
                store.refuse = true;
              case 8:
                log.add('slow disk');
                gate?.complete();
                gate = store.readGate = Completer<void>();
              case 9:
                log.add('disk goes on');
                gate?.complete();
                gate = null;
              case 10:
                final name = names[random.nextInt(3)];
                log.add('open $name, whose setup gets no receipt');
                gate?.complete();
                gate = store.readGate = Completer<void>();
                rig.giveReceipts();
                open(name);
                async.elapse(const Duration(milliseconds: 30));
                rig.holdReceipts();
                gate.complete();
                gate = null;
                async.elapse(const Duration(milliseconds: 700));
              case 11:
                final output = random.nextInt(4);
                if (device.isEmpty) break;
                final enabled = random.nextBool();
                log.add('output $output $enabled on $device');
                (toggled[device] ??= {})[output] = enabled;
                outcomes.add(
                  rig.mix.setOutputEnabled(output: output, enabled: enabled),
                );
              case 12 || 13:
                if (device.isEmpty) break;
                final left = random.nextInt(2) * 2;
                final balance = random.nextInt(3) == 0 ? null : unique();
                log.add('pair $left $balance on $device');
                ((paired[device] ??= {})[left] ??= []).add(balance);
                final linking = rig;
                final linked = rig.mix.setInputPair(
                  input: left,
                  paired: balance != null,
                );
                outcomes.add(linked);
                unawaited(
                  // Whatever it says: its outcome is that of every edit
                  // made with it, and an owed one lands with the retry.
                  linked.then((_) {
                    if (balance != null) linking.byHand.add(left);
                  }),
                );
                if (balance == null) break;
                owners[balance] = {device};
                outcomes.add(
                  rig.mix.setPairBalance(input: left, balance: balance),
                );
              case 14 || 15:
                if (sessionsBusy > 0 || device.isEmpty) break;
                log.add(rig.recording ? 'the take ends' : 'a take starts');
                rig.track(
                  rig.recording ? le.TrackState.empty : le.TrackState.recording,
                );
              case 16:
                onSession('save', rig.session.save);
              case 17:
                onSession('new session', rig.session.newLoop);
              case 18:
                final name = names[random.nextInt(3)];
                onSession('new session, $name opens meanwhile', () {
                  rig.sessions.beforeNewId = () => open(name);
                  return rig.session.newLoop();
                });
              case 19:
                final ids = rig.sessions.saved.keys.toList();
                if (ids.isEmpty) break;
                final id = ids[random.nextInt(ids.length)];
                onSession('open $id', () {
                  sessionOpened = true;
                  return rig.session.open(id);
                });
              case 20:
                final name = names[random.nextInt(3)];
                log.add('open $name, whose setup cannot be read');
                store.refuse = true;
                open(name);
                async.elapse(const Duration(milliseconds: 30));
                onSession('save', rig.session.save);
              case 21:
                onSession(
                  'save as',
                  () => rig.session.saveAs('Set ${++named}'),
                );
              case 22 || 23 || 24:
                final input = random.nextInt(4);
                final members = rig.looper.inputSetup.membersOf(input).toList();
                log.add('heard $members');
                switch (random.nextInt(4)) {
                  case 0:
                    final mode = MonitorMode
                        .values[random.nextInt(MonitorMode.values.length)];
                    unawaited(rig.monitors.setMode(input, mode));
                  case 1:
                    unawaited(
                      rig.monitors.setOutputMask(input, 1 + random.nextInt(15)),
                    );
                  case 2:
                    unawaited(rig.monitors.setVolume(input, unique()));
                  case _:
                    final muted = random.nextBool();
                    for (final member in members) {
                      unawaited(
                        rig.monitors
                            .setMute(member, muted: muted)
                            .catchError((Object _) {}),
                      );
                    }
                }
              case 25:
                if (device.isEmpty) break;
                final pan = unique();
                log.add('pan 5 $pan on $device');
                (panned[device] ??= []).add(pan);
                owners[pan] = {device};
                outcomes.add(rig.mix.setInputPan(input: 5, pan: pan));
              case _:
                if (device.isEmpty) break;
                final input = random.nextInt(4);
                final db = unique();
                log.add('trim $input $db on $device');
                ((submitted[device] ??= {})[input] ??= []).add(db);
                owners[db] = {device};
                outcomes.add(rig.mix.setInputTrimDb(input: input, db: db));
            }
            async.elapse(
              // The last one outlasts the wait for a receipt.
              Duration(milliseconds: const [0, 15, 30, 700][random.nextInt(4)]),
            );
            expect(rig.halfHeard, isEmpty, reason: '$log');
          }
          gate?.complete();
          store.readGate = null;
          final results = run(() => Future.wait(outcomes));
          final clean = results.every((result) => result.isOk);
          // An unfinished receipt times out.
          async.elapse(const Duration(seconds: 1));

          // Back to an engine and a disk that work, then Retry.
          store.refuse = false;
          rig.engine.mixResult = le.EngineResult.ok;
          rig.giveReceipts();
          if (rig.recording) rig.track(le.TrackState.empty);
          async.elapse(const Duration(seconds: 1));
          if (rig.mix.recoveryRequired) {
            store.refuse = random.nextBool();
            log.add('retry, unreadable ${store.refuse}');
            expect(run(() => rig.mix.recover()).isOk, isTrue, reason: '$log');
            async.elapse(const Duration(milliseconds: 100));
            expect(rig.mix.recoveryRequired, isFalse, reason: '$log');
            store.refuse = false;
          }
          for (var i = 0; i < 100 && sessionsBusy > 0; i++) {
            async.elapse(const Duration(milliseconds: 100));
          }
          expect(sessionsBusy, 0, reason: '$log');
          if (rig.session.state.bootRecoveryRequired) {
            log.add('retry the session');
            run(rig.session.retryLoadedSession);
          }
          rig.sessions.beforeNewId = null;

          for (final check in saves) {
            check();
          }
          saves.clear();
          for (final name in names) {
            final now = saved(name);
            final before = model[name]!;
            expectOwned(
              [...now.trims.values, ...now.pans.values, ...now.pairs.values],
              name,
              'the setup kept',
            );
            // An opened session replaced the pans, by some [expectOwned] knows.
            // The trims and pairs are the console's.
            if (!sessionOpened) {
              final values = panned[name];
              expect(
                now.pans[5],
                values == null
                    ? before.pans[5]
                    : clean
                    ? values.last
                    : isIn([before.pans[5], ...values]),
                reason: 'pan of $name\n$log',
              );
            }
            for (var left = 0; left < 4; left += 2) {
              final values = paired[name]?[left];
              expect(
                now.pairs[left],
                values == null
                    ? before.pairs[left]
                    : clean
                    ? values.last
                    : isIn([before.pairs[left], null, 0.0, ...values]),
                reason: 'pair $left of $name\n$log',
              );
            }
            for (var input = 0; input < 4; input++) {
              final values = submitted[name]?[input];
              expect(
                now.trims[input],
                values == null
                    ? before.trims[input]
                    : clean
                    ? values.last
                    : isIn([before.trims[input], ...values]),
                reason: 'input $input of $name\n$log',
              );
            }
            for (var output = 0; output < 4; output++) {
              final enabled = toggled[name]?[output];
              if (enabled != null && !clean) continue;
              expect(
                now.off.contains(output),
                enabled == null ? before.off.contains(output) : !enabled,
                reason: 'output $output of $name\n$log',
              );
            }
            model[name] = now;
          }

          if (random.nextInt(5) == 0) {
            rig.abandon(async.elapse);
            rig = _Console(store);
            if (random.nextBool()) {
              log.add('restart');
              run(() => rig.boot());
            } else {
              log.add('restart with no interface and a damaged chain');
              run(() => settings.saveLaneEffects(0, 0, '{broken'));
              final booted = run(() => rig.boot(present: false));
              expect(booted.recoveryConfig, isNotNull, reason: '$log');
              run(() => settings.saveLaneEffects(0, 0, ''));
              rig.plugIn(names[random.nextInt(3)]);
            }
            run(() => rig.startSessions());
            watch(rig);
          }
          if (random.nextInt(3) == 0) {
            // A take starts while the setup of another interface loads.
            final name = names[random.nextInt(3)];
            log.add('a take starts while $name loads');
            final gate = store.readGate = Completer<void>();
            rig.plugIn(name);
            async.elapse(const Duration(milliseconds: 30));
            rig.track(le.TrackState.recording);
            gate.complete();
            store.readGate = null;
            async.elapse(const Duration(milliseconds: 60));
            expect(
              run(() => rig.mix.setTrackVolume(unique())).isOk,
              isTrue,
              reason: '$log',
            );
            rig.track(le.TrackState.empty);
            async.elapse(const Duration(milliseconds: 60));
            expect(
              rig.looper.inputSetup.pairs,
              model[name]!.pairs,
              reason: 'after the take on $name\n$log',
            );
          }
          expect(rig.halfHeard, isEmpty, reason: '$log');
          if (random.nextInt(3) == 0) {
            // A session starts with no interface, and one opens after it.
            if (random.nextBool()) {
              rig.looper.stopEngine();
              async.elapse(const Duration(milliseconds: 60));
            } else {
              log.add('restart with no interface');
              rig.abandon(async.elapse);
              rig = _Console(store);
              run(() => rig.boot(present: false));
              run(() => rig.startSessions());
              watch(rig);
            }
            final ids = [
              for (final id in rig.sessions.saved.keys)
                if (id != rig.session.state.currentSessionId) id,
            ];
            switch (random.nextInt(3)) {
              case 0 when ids.isNotEmpty:
                final id = ids[random.nextInt(ids.length)];
                log.add('open $id with no interface');
                run(() => rig.session.open(id));
              case 1:
                log.add('save as with no interface');
                run(() => rig.session.saveAs('Set ${++named}'));
              case _:
                log.add('new session with no interface');
                run(rig.session.newLoop);
            }
            // Refused when it brings input or output settings: they belong to
            // an interface.
            final started = rig.session.state.status == SessionStatus.success;
            if (!started) {
              expect(
                rig.session.state.errorMessage,
                contains('audio device'),
                reason: '$log',
              );
            }
            final name = names[random.nextInt(3)];
            log.add('open $name');
            rig.refuseAfterLoad = random.nextBool();
            if (rig.refuseAfterLoad) log.add('the edits after it are refused');
            rig.plugIn(name);
            async.elapse(const Duration(milliseconds: 100));
            rig.refuseAfterLoad = false;
            if (rig.engine.mixResult != le.EngineResult.ok) {
              // What was refused is no edit of the session either.
              if (started) expect(rig.unsaved, isFalse, reason: '$log');
              rig.engine.mixResult = le.EngineResult.ok;
              // The console's own, so no edit of the session.
              final db = unique();
              owners[db] = {name};
              run(() => rig.mix.setInputTrimDb(input: 1, db: db));
              async.elapse(const Duration(milliseconds: 100));
            }
            if (started) expect(rig.unsaved, isFalse, reason: '$log');
            final value = unique();
            owners[value] = {name};
            final edit = random.nextBool()
                ? run(() => rig.mix.setOutputLevel(bus: 0, level: value))
                : run(() => rig.mix.setInputPan(input: 5, pan: value));
            expect(edit.isOk, isTrue, reason: '$log');
            expect(rig.unsaved, isTrue, reason: '$log');
            expect(rig.halfHeard, isEmpty, reason: '$log');
            final now = saved(name);
            expect(now.pairs, model[name]!.pairs, reason: '$log');
            model[name] = now;
          }
          final device = rig.looper.state.status.deviceName;
          if (device.isEmpty) continue;
          // An edit loads what a failure left unloaded.
          expect(
            run(() => rig.mix.setTrackVolume(unique())).isOk,
            isTrue,
            reason: '$log',
          );
          // It tries again an edit for the pairs that was refused.
          async.elapse(const Duration(milliseconds: 60));
          final mix = rig.looper.mixSettingsSnapshot;
          expect(
            mix,
            mix.withWholePairs([for (var c = 0; c < 8; c++) c]),
            reason: 'a track records one side of a pair\n$log',
          );
          expect(
            rig.looper.inputSetup.trimDb,
            model[device]!.trims,
            reason: 'live on $device\n$log',
          );
          expect(
            rig.looper.inputSetup.pairs,
            model[device]!.pairs,
            reason: 'live on $device\n$log',
          );
          for (var output = 0; output < 4; output++) {
            expect(
              rig.looper.outputEnabled(output),
              !model[device]!.off.contains(output),
              reason: 'live output $output on $device\n$log',
            );
          }
        }
        rig.abandon(async.elapse);
        for (final name in names) {
          expect(saved(name).trims, model[name]!.trims, reason: '$log');
        }
      });
    });
  }
}
