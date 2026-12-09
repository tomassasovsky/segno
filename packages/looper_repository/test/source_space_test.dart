import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart'
    show EngineSnapshot, LaneSnapshot, TrackSnapshot;
import 'package:segno_engine/segno_engine.dart'
    as le
    show EngineResult, LatencyState, TrackState;

import 'helpers/fake_audio_engine.dart';

const _keys = LiveSource.instrument(
  slot: 0,
  instrument: 'keys-1',
  name: 'Electric keys',
);

/// Source 32: instrument slot 0.
const int _slot0 = kInstrumentSourceBase;

/// A two-in rig whose tracks' first lanes record [inputs] (track index to
/// source) and hold material where [material] says so.
EngineSnapshot _rig({
  Map<int, int> inputs = const {},
  Set<int> material = const {},
  Set<int> capturing = const {},
}) => EngineSnapshot(
  isRunning: true,
  devicePresent: true,
  sampleRate: 48000,
  bufferFrames: 128,
  inputChannels: 2,
  outputChannels: 2,
  framesProcessed: 0,
  xrunCount: 0,
  inputRms: 0,
  inputPeak: 0,
  outputRms: 0,
  latencyState: le.LatencyState.idle,
  measuredLatencyMs: -1,
  tracks: [
    for (var i = 0; i < 8; i++)
      TrackSnapshot(
        state: capturing.contains(i)
            ? le.TrackState.recording
            : material.contains(i)
            ? le.TrackState.playing
            : le.TrackState.empty,
        volume: 1,
        muted: false,
        lengthFrames: material.contains(i) ? 4800 : 0,
        undoDepth: 0,
        rms: 0,
        peak: 0,
        lanes: [
          LaneSnapshot(
            inputChannel: inputs[i] ?? 0,
            outputMask: 3,
            volume: 1,
            muted: false,
            lengthFrames: material.contains(i) ? 4800 : 0,
            rms: 0,
            peak: 0,
          ),
        ],
      ),
  ],
);

void main() {
  late FakeAudioEngine engine;
  late StreamController<void> ticker;

  setUp(() {
    engine = FakeAudioEngine()..nextSnapshot = _rig();
    ticker = StreamController<void>.broadcast();
  });

  tearDown(() => ticker.close());

  LooperRepository start() {
    final repo = LooperRepository(engine: engine, ticker: ticker.stream)
      ..startEngine(const EngineConfig());
    addTearDown(repo.dispose);
    return repo;
  }

  group('isSource (#1197)', () {
    test('admits an instrument slot only while it holds an instrument', () {
      final repo = start();
      expect(repo.isSource(_slot0), isFalse);
      repo.setInstrumentSources(const [_keys]);
      expect(repo.isSource(_slot0), isTrue);
      expect(repo.isSource(_slot0 + 1), isFalse);
      repo.setInstrumentSources(const [
        LiveSource.removedInstrument(slot: 0, name: 'Electric keys'),
      ]);
      expect(repo.isSource(_slot0), isFalse);
    });

    test('bounds a device channel by the open device', () {
      final repo = start();
      expect(repo.isSource(1), isTrue);
      expect(repo.isSource(2), isFalse);
      expect(repo.isSource(kMaxChannels - 1), isFalse);
      expect(repo.isSource(-1), isFalse);
      expect(repo.isSource(kMaxSources), isFalse);
    });

    test('refuses a report that names a device channel or repeats a slot', () {
      final repo = start();
      expect(
        repo.setInstrumentSources(const [LiveSource.device(0)]),
        EngineResult.invalid,
      );
      expect(
        repo.setInstrumentSources(const [
          _keys,
          LiveSource.removedInstrument(slot: 0, name: 'Old'),
        ]),
        EngineResult.invalid,
      );
      expect(repo.state.liveSources.where((s) => s.slot != null), isEmpty);
    });
  });

  test('liveSources lists the device, then instruments, then removed ones', () {
    final repo = start()
      ..setInstrumentSources(const [
        LiveSource.removedInstrument(slot: 1, name: 'Bass'),
        LiveSource.instrument(slot: 3, instrument: 'pad', name: 'Pad'),
        _keys,
      ]);
    expect(repo.state.liveSources, const [
      LiveSource.device(0),
      LiveSource.device(1),
      _keys,
      LiveSource.instrument(slot: 3, instrument: 'pad', name: 'Pad'),
      LiveSource.removedInstrument(slot: 1, name: 'Bass'),
    ]);
    expect(repo.state.liveSources.last.isAvailable, isFalse);
    expect(repo.state.liveSources.last.source, kInstrumentSourceBase + 1);
  });

  test('a projection whose sources are unchanged reuses the same list, so a '
      'growing take does not change what a view selects', () async {
    final repo = start()..setInstrumentSources(const [_keys]);
    final first = repo.state.liveSources;
    engine.nextSnapshot = _rig(capturing: {0});
    ticker.add(null);
    await Future<void>.delayed(Duration.zero);
    expect(repo.state.tracks.first.isCapturing, isTrue);
    expect(identical(repo.state.liveSources, first), isTrue);

    repo.setInstrumentSources(const [
      _keys,
      LiveSource.instrument(slot: 1, instrument: 'kit', name: 'Kit'),
    ]);
    expect(identical(repo.state.liveSources, first), isFalse);
    expect(repo.state.liveSources.length, first.length + 1);
  });

  group('the recording-input guard', () {
    test('routes an instrument source, and refuses an empty slot', () {
      final repo = start();
      final before = repo.mixSettingsSnapshot;
      expect(
        repo.prepareRecordingInputs(
          before,
          channel: 0,
          input: _slot0,
          selected: true,
        ),
        isNull,
      );
      repo.setInstrumentSources(const [_keys]);
      final routed = repo.prepareRecordingInputs(
        before,
        channel: 0,
        input: _slot0,
        selected: true,
      );
      expect(routed, isNotNull);
      expect(routed!.laneInputs.values, contains(_slot0));
      expect(repo.applyMixSettings(routed), EngineResult.ok);
      expect(engine.laneInput.values, contains(_slot0));
    });

    test('still bounds a jack by the device', () {
      final repo = start();
      expect(
        repo.prepareRecordingInputs(
          repo.mixSettingsSnapshot,
          channel: 0,
          input: kMaxChannels - 1,
          selected: true,
        ),
        isNull,
      );
    });

    test('keeps a stray physical route and lets it be cleared', () {
      final repo = start();
      final stray = repo.mixSettingsSnapshot.copyWith(
        laneInputs: const {(0, 0): 5},
      );
      expect(stray.isValid, isTrue);
      expect(repo.applyMixSettings(stray), EngineResult.ok);
      expect(engine.laneInput[(0, 0)], 5);
      final cleared = repo.prepareRecordingInputs(
        repo.mixSettingsSnapshot,
        channel: 0,
        input: 5,
        selected: false,
      );
      expect(cleared!.laneInputs[(0, 0)], -1);
    });
  });

  group('physical-only setters', () {
    test('an instrument source has no trim and no pair', () {
      final repo = start()..setInstrumentSources(const [_keys]);
      expect(repo.setInputTrimDb(input: _slot0, db: 3), EngineResult.invalid);
      expect(repo.setInputPair(input: _slot0, paired: true), isNot(isOk));
      expect(
        repo.prepareInputPair(
          repo.mixSettingsSnapshot,
          input: _slot0,
          paired: true,
        ),
        isNull,
      );
      expect(InputSetup(trimDb: const {_slot0: 3}).isValid, isFalse);
      expect(InputSetup(pairs: const {_slot0: 0}).isValid, isFalse);
    });
  });

  group('instrument pan', () {
    test('round-trips on source 32 through the mix payload', () {
      final repo = start()..setInstrumentSources(const [_keys]);
      expect(repo.setInputPan(input: _slot0, pan: -0.4), EngineResult.ok);
      expect(repo.inputSetup.panOf(_slot0), -0.4);
      expect(repo.mixSettingsSnapshot.inputSetup.panOf(_slot0), -0.4);
      expect(engine.monitorPan[_slot0], -0.4);
      expect(InputSetup(pan: const {_slot0: -0.4}).isValid, isTrue);
    });

    test('is refused on an empty slot', () {
      final repo = start();
      expect(
        repo.setInputPan(input: _slot0 + 1, pan: 0.5),
        EngineResult.invalid,
      );
      expect(InputSetup(pan: const {kMaxSources: 0.5}).isValid, isFalse);
    });
  });

  test("an instrument's 75 % level reaches the mix payload", () {
    final repo = start()..setInstrumentSources(const [_keys]);
    expect(repo.setMonitorVolume(input: _slot0, volume: 0.75), EngineResult.ok);
    expect(engine.monitorVolume[_slot0], 0.75);
    expect(repo.mixSettingsSnapshot.monitorLevels[_slot0], 0.75);
    expect(repo.setMonitorVolume(input: kMaxSources, volume: 1), isNot(isOk));
  });

  test("the monitor-chain guard takes an instrument source's chain", () {
    final repo = start()..setInstrumentSources(const [_keys]);
    expect(
      repo.setMonitorEffects(
        input: _slot0,
        effects: [BuiltInEffect(type: TrackEffectType.drive)],
      ),
      EngineResult.ok,
    );
    expect(repo.monitorEffects(_slot0), hasLength(1));
    expect(repo.allMonitors().keys, contains(_slot0));
  });

  test('a session restores a monitor on an instrument source', () async {
    final repo = start();
    await repo.applySession(
      const SessionRig(
        monitors: [
          SessionRigMonitor(
            input: _slot0,
            mode: MonitorMode.on,
            outputMask: 3,
            volume: 0.75,
            muted: false,
            effects: [],
          ),
        ],
      ),
    );
    expect(repo.monitorMode(_slot0), MonitorMode.on);
    expect(engine.monitorVolume[_slot0], 0.75);
  });

  group('retiring an instrument source', () {
    test('keeps the route on a track holding a take recorded from it and '
        'clears the others, with its level and pan', () {
      const inputs = {1: _slot0, 2: _slot0, 3: _slot0};
      engine.nextSnapshot = _rig(inputs: inputs);
      final repo = start()..setInstrumentSources(const [_keys]);
      final routed = repo.mixSettingsSnapshot.copyWith(
        laneInputs: const {(1, 0): _slot0, (2, 0): _slot0, (3, 0): 1},
        monitorLevels: const {_slot0: 0.75},
        inputSetup: InputSetup(pan: const {_slot0: 0.2}),
      );
      expect(repo.applyMixSettings(routed), EngineResult.ok);
      expect(repo.record(channel: 1), EngineResult.ok);
      expect(repo.record(channel: 3), EngineResult.ok);
      // Track 4 holds a take from jack 1 and is routed to the slot now.
      expect(
        repo.setLaneInput(channel: 3, lane: 0, inputChannel: _slot0),
        EngineResult.ok,
      );
      engine.nextSnapshot = _rig(inputs: inputs, material: const {1, 3});
      expect(repo.holdsMaterialFrom(_slot0), isTrue);
      expect(repo.holdsMaterialFrom(1), isTrue);
      final retired = repo.prepareRetireSource(
        repo.mixSettingsSnapshot,
        source: _slot0,
      );
      expect(retired!.laneInputs[(1, 0)], _slot0);
      expect(retired.laneInputs[(2, 0)], -1);
      expect(retired.laneInputs[(3, 0)], -1);
      expect(retired.monitorLevels.containsKey(_slot0), isFalse);
      expect(retired.inputSetup.pan.containsKey(_slot0), isFalse);
      final all = repo.prepareRetireSource(
        repo.mixSettingsSnapshot,
        source: _slot0,
        keepMaterialRoutes: false,
      );
      expect(all!.laneInputs[(1, 0)], -1);
    });

    test('is refused while a track it feeds captures', () {
      engine.nextSnapshot = _rig(
        inputs: const {0: _slot0},
        capturing: const {0},
      );
      final repo = start()..setInstrumentSources(const [_keys]);
      expect(repo.sourceCapturing(_slot0), isTrue);
      expect(
        repo.prepareRetireSource(repo.mixSettingsSnapshot, source: _slot0),
        isNull,
      );
    });

    test('refuses a device channel', () {
      final repo = start();
      expect(
        repo.prepareRetireSource(repo.mixSettingsSnapshot, source: 0),
        isNull,
      );
      expect(repo.retireSourceMonitor(0), EngineResult.invalid);
    });

    test('forgets the live monitor', () async {
      final repo = start()
        ..setInstrumentSources(const [_keys])
        ..setMonitorInputMode(input: _slot0, mode: MonitorMode.on)
        ..setMonitorOutput(input: _slot0, mask: 0xc)
        ..setMonitorMute(input: _slot0, muted: true)
        ..setMonitorEffects(
          input: _slot0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        );
      expect(repo.hasMonitor(_slot0), isTrue);
      final announced = <int>[];
      final watch = repo.monitorChanges.listen(announced.add);
      addTearDown(watch.cancel);
      expect(repo.retireSourceMonitor(_slot0), EngineResult.ok);
      expect(repo.hasMonitor(_slot0), isFalse);
      expect(repo.allMonitors().keys, isNot(contains(_slot0)));
      expect(repo.monitorMode(_slot0), MonitorMode.off);
      expect(repo.monitorOutput(_slot0), 0x3);
      expect(repo.monitorMuted(_slot0), isFalse);
      expect(repo.monitorEffects(_slot0), isEmpty);
      expect(engine.monitorInputEnabled[_slot0], isFalse);
      await pumpEventQueue();
      expect(announced, contains(_slot0));
    });

    test('an audition monitor lives in the engine alone', () async {
      final repo = start();
      final announced = <int>[];
      final watch = repo.monitorChanges.listen(announced.add);
      addTearDown(watch.cancel);
      expect(repo.setAuditionMonitor(_slot0, open: true), EngineResult.ok);
      expect(engine.monitorInputEnabled[_slot0], isTrue);
      expect(engine.monitorOutput[_slot0], 0x3);
      expect(engine.monitorMute[_slot0], isFalse);
      expect(repo.hasMonitor(_slot0), isFalse);
      expect(repo.monitorMode(_slot0), MonitorMode.off);
      expect(repo.setAuditionMonitor(_slot0, open: false), EngineResult.ok);
      expect(engine.monitorInputEnabled[_slot0], isFalse);
      await pumpEventQueue();
      expect(announced, isEmpty);
      expect(repo.setAuditionMonitor(0, open: true), EngineResult.invalid);
      engine.monitorMuteResult = le.EngineResult.invalid;
      expect(repo.setAuditionMonitor(_slot0, open: true), EngineResult.invalid);
      repo.stopEngine();
      expect(
        repo.setAuditionMonitor(_slot0, open: true),
        EngineResult.notRunning,
      );
    });

    test('keeps the monitor when the engine refuses to clear it', () {
      final repo = start()
        ..setInstrumentSources(const [_keys])
        ..setMonitorInputMode(input: _slot0, mode: MonitorMode.on)
        ..setMonitorMute(input: _slot0, muted: true);
      engine.monitorMuteResult = le.EngineResult.invalid;
      expect(repo.retireSourceMonitor(_slot0), EngineResult.invalid);
      expect(repo.hasMonitor(_slot0), isTrue);
      expect(repo.monitorMuted(_slot0), isTrue);
      expect(repo.sourceNamed(_slot0), isTrue);
    });

    test('the mix is retired once nothing but a take-held route is left', () {
      engine.nextSnapshot = _rig(inputs: const {0: _slot0});
      final repo = start()..setInstrumentSources(const [_keys]);
      expect(repo.sourceMixRetired(_slot0), isTrue);
      final base = repo.mixSettingsSnapshot;
      expect(
        repo.applyMixSettings(
          base.copyWith(monitorLevels: const {_slot0: 0.5}),
        ),
        EngineResult.ok,
      );
      expect(repo.sourceMixRetired(_slot0), isFalse);
      expect(
        repo.applyMixSettings(
          base.copyWith(laneInputs: const {(0, 0): _slot0}),
        ),
        EngineResult.ok,
      );
      expect(repo.sourceMixRetired(_slot0), isFalse);
      expect(repo.record(), EngineResult.ok);
      engine.nextSnapshot = _rig(
        inputs: const {0: _slot0},
        material: const {0},
      );
      expect(repo.sourceMixRetired(_slot0), isTrue);
    });

    test('a slot is named while a route, a level, a pan, a monitor or a '
        'take names it', () {
      engine.nextSnapshot = _rig(inputs: const {0: _slot0});
      final repo = start()..setInstrumentSources(const [_keys]);
      expect(repo.sourceNamed(_slot0), isFalse);
      repo.setMonitorInputMode(input: _slot0, mode: MonitorMode.on);
      expect(repo.sourceNamed(_slot0), isTrue);
      expect(repo.retireSourceMonitor(_slot0), EngineResult.ok);
      expect(repo.sourceNamed(_slot0), isFalse);
      final base = repo.mixSettingsSnapshot;
      for (final named in [
        base.copyWith(laneInputs: const {(0, 0): _slot0}),
        base.copyWith(monitorLevels: const {_slot0: 0.5}),
        base.copyWith(inputSetup: InputSetup(pan: const {_slot0: 0.5})),
      ]) {
        expect(repo.applyMixSettings(named), EngineResult.ok);
        expect(repo.sourceNamed(_slot0), isTrue);
        expect(repo.applyMixSettings(base), EngineResult.ok);
        expect(repo.sourceNamed(_slot0), isFalse);
      }
      expect(
        repo.applyMixSettings(
          base.copyWith(laneInputs: const {(0, 0): _slot0}),
        ),
        EngineResult.ok,
      );
      expect(repo.record(), EngineResult.ok);
      expect(repo.applyMixSettings(base), EngineResult.ok);
      engine.nextSnapshot = _rig(material: const {0});
      expect(repo.sourceNamed(_slot0), isTrue);
    });
  });
}

final Matcher isOk = predicate<EngineResult>((r) => r.isOk, 'ok');
