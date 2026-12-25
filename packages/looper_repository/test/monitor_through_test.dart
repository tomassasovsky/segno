import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' as le;

import 'helpers/fake_audio_engine.dart';

/// Ed's Rack (fx_holds_test.dart): 2,440 ns a frame at 96 kHz / 64 frames,
/// where the budget is 6,834.
List<TrackEffect> _rack({FxPlacement placement = FxPlacement.pre}) => [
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
    BuiltInEffect(type: type, placement: placement),
];

le.TrackSnapshot _track(
  le.TrackState state, {
  int undoDepth = 0,
  int redoDepth = 0,
  bool clearRestore = false,
}) => le.TrackSnapshot(
  state: state,
  volume: 1,
  muted: false,
  lengthFrames: state == le.TrackState.empty ? 0 : 96000,
  undoDepth: undoDepth,
  redoDepth: redoDepth,
  clearRestore: clearRestore,
  rms: 0,
  peak: 0,
);

le.EngineSnapshot _snapshot({
  le.TrackSnapshot first = const le.TrackSnapshot.empty(),
  int bufferFrames = 64,
}) => le.EngineSnapshot(
  isRunning: true,
  sampleRate: 96000,
  bufferFrames: bufferFrames,
  inputChannels: 8,
  outputChannels: 4,
  framesProcessed: 0,
  xrunCount: 0,
  inputRms: 0,
  inputPeak: 0,
  outputRms: 0,
  latencyState: le.LatencyState.idle,
  measuredLatencyMs: -1,
  tracks: [first, for (var t = 1; t < 8; t++) const le.TrackSnapshot.empty()],
);

class _Engine extends FakeAudioEngine {
  bool refusesClear = false;

  @override
  le.EngineResult clear({int channel = 0}) =>
      refusesClear ? le.EngineResult.notReady : super.clear(channel: channel);
}

void main() {
  late _Engine engine;
  late LooperRepository repo;
  late StreamController<void> ticks;

  /// Starts a rig with [workers], racks on the inputs of [inputs] and on the
  /// tracks of [tracks].
  void start({
    int workers = 2,
    List<int> inputs = const [],
    List<int> tracks = const [],
  }) {
    engine = _Engine()
      ..fxWorkersRequested = workers
      ..fxWorkersRunning = workers
      ..nextSnapshot = _snapshot();
    ticks = StreamController<void>.broadcast(sync: true);
    addTearDown(ticks.close);
    repo = LooperRepository(engine: engine, ticker: ticks.stream)
      ..startEngine(const EngineConfig(sampleRate: 96000));
    addTearDown(repo.dispose);
    for (final input in inputs) {
      repo.setMonitorEffects(input: input, effects: _rack());
    }
    for (final track in tracks) {
      repo.setTrackEffects(channel: track, effects: _rack());
    }
  }

  EngineResult turnOn(
    int channel, [
    MonitorThrough mode = MonitorThrough.armed,
  ]) => repo.setMonitorThrough(channel: channel, mode: mode);

  /// What the engine has in force for [channel].
  le.MonitorThrough inForce(int channel) =>
      engine.monitorThroughCalls
          .where((call) => call.$1 == channel)
          .lastOrNull
          ?.$2 ??
      le.MonitorThrough.off;

  group('the charge', () {
    test('is the same for When armed and When recording', () {
      start(inputs: [0], tracks: [0]);
      final off = repo.fxCostNs;
      expect(turnOn(0), EngineResult.ok);
      final armed = repo.fxCostNs;
      expect(turnOn(0, MonitorThrough.recording), EngineResult.ok);
      expect(repo.fxCostNs, armed);
      expect(armed, greaterThan(off));
      expect(turnOn(0, MonitorThrough.off), EngineResult.ok);
      expect(repo.fxCostNs, off);
    });

    test('with workers is unchanged without effects on the input, or with '
        'only lane effects on the track', () {
      start(inputs: [1], tracks: [0]);
      final noInput = repo.fxCostNs;
      turnOn(0);
      expect(repo.fxCostNs, noInput);

      start(inputs: [0, 1]);
      repo.setLaneEffects(channel: 0, lane: 0, effects: _rack());
      final lanesOnly = repo.fxCostNs;
      turnOn(0);
      expect(repo.fxCostNs, lanesOnly);
    });

    test('is unchanged while the track chain is off and no control reaches '
        'it', () {
      start(inputs: [0]);
      repo
        ..setTrackEffects(
          channel: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        )
        ..setTrackChainEnabled(channel: 0, enabled: false);
      final off = repo.fxCostNs;
      turnOn(0);
      expect(repo.fxCostNs, off);
    });

    test('with no workers adds the track jobs', () {
      start(workers: 0, inputs: [0], tracks: [0]);
      final off = repo.fxCostNs;
      turnOn(0);
      expect(repo.fxCostNs - off, kFxTrackJobNs);
    });

    test('follows the inputs the track records', () {
      start(inputs: [1], tracks: [0]);
      turnOn(0);
      final before = repo.fxCostNs;
      repo.setLaneInput(channel: 0, lane: 0, inputChannel: 1);
      expect(repo.fxCostNs, greaterThan(before));
    });
  });

  group('no room', () {
    test('turning it on is refused and changes nothing', () {
      start(inputs: [0, 1, 2, 3], tracks: [0]);
      final cost = repo.fxCostNs;
      expect(turnOn(0), EngineResult.capacity);
      expect(repo.monitorThrough(0), MonitorThrough.off);
      expect(repo.fxCostNs, cost);
      expect(engine.monitorThroughCalls, isEmpty);
      expect(repo.state.fxHeld, isEmpty);
    });

    test('an effect that no longer fits because of it is weighed as such', () {
      start(inputs: [0, 1], tracks: [0]);
      final growth = {const FxAddress(stage: FxStage.input, index: 2): _rack()};
      expect(repo.fxGrowthNs(growth), lessThanOrEqualTo(repo.fxRoomNs));
      expect(turnOn(0), EngineResult.ok);
      expect(repo.fxGrowthNs(growth), greaterThan(repo.fxRoomNs));
    });

    test('a change of input ignores it, holds no chain, and room brings it '
        'back', () {
      start(inputs: [0, 1, 2], tracks: [3]);
      repo.setLaneInput(channel: 3, lane: 0, inputChannel: 3);
      expect(turnOn(3), EngineResult.ok); // input 3 has no effects
      expect(inForce(3), le.MonitorThrough.armed);

      repo.setLaneInput(channel: 3, lane: 0, inputChannel: 0);
      expect(inForce(3), le.MonitorThrough.off);
      expect(repo.monitorThroughHeld(3), isTrue);
      expect(repo.monitorThrough(3), MonitorThrough.armed);
      expect(repo.state.fxHeld, isEmpty);
      expect(repo.fxRoomNs, greaterThanOrEqualTo(0));

      repo.setMonitorEffects(input: 2, effects: const []);
      expect(inForce(3), le.MonitorThrough.armed);
      expect(repo.monitorThroughHeld(3), isFalse);
    });

    test('every track that has no room is ignored', () {
      start(workers: 0, inputs: [0], tracks: [0]);
      repo.setTrackEffects(
        channel: 1,
        effects: [BuiltInEffect(type: TrackEffectType.drive)],
      );
      expect(turnOn(1), EngineResult.ok);
      expect(turnOn(0), EngineResult.ok);
      // Neither fits any more: with no workers one alone charges both jobs.
      repo.setMonitorEffects(
        input: 1,
        effects: [
          for (var i = 0; i < 6; i++)
            BuiltInEffect(type: TrackEffectType.reverb),
        ],
      );
      expect(repo.state.fxHeld, isEmpty);
      expect(repo.monitorThroughHeld(0), isTrue);
      expect(repo.monitorThroughHeld(1), isTrue);
    });

    test('a track there is room for is not ignored because of another', () {
      start(inputs: [0, 1, 2, 3], tracks: [0]);
      repo
        ..setMonitorThrough(
          channel: 0,
          mode: MonitorThrough.armed,
          restoring: true,
        )
        ..setLaneInput(channel: 1, lane: 0, inputChannel: 5)
        ..setTrackEffects(
          channel: 1,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        );
      expect(repo.monitorThroughHeld(0), isTrue);
      expect(turnOn(1), EngineResult.ok);
      expect(inForce(1), le.MonitorThrough.armed);
      expect(inForce(0), le.MonitorThrough.off);
    });

    test('the room a tail leaves when it ends brings it back, though nothing '
        'else changes', () async {
      start(workers: 1, inputs: [0], tracks: [0]);
      addTearDown(repo.looperState.listen((_) {}).cancel);
      await pumpEventQueue(); // the poll runs while it is listened to
      repo
        ..setMonitorEffects(
          input: 2,
          effects: [
            for (var i = 0; i < 16; i++)
              BuiltInEffect(type: TrackEffectType.reverb),
          ],
        )
        ..setMonitorThrough(
          channel: 0,
          mode: MonitorThrough.armed,
          restoring: true,
        )
        ..setMonitorChainEnabled(input: 2, enabled: false);
      expect(repo.monitorThroughHeld(0), isTrue);
      expect(repo.state.fxHeld, isEmpty);
      for (var i = 0; i < 4; i++) {
        ticks.add(null);
      }
      expect(repo.monitorThroughHeld(0), isFalse);
      expect(inForce(0), le.MonitorThrough.armed);
    });

    test('a restart with fewer workers ignores it before it switches a chain '
        'off', () {
      start(inputs: [0, 1], tracks: [0]);
      repo.setMonitorEffects(
        input: 2,
        effects: [
          for (var i = 0; i < 6; i++)
            BuiltInEffect(type: TrackEffectType.reverb),
        ],
      );
      expect(turnOn(0), EngineResult.ok);
      engine
        ..fxWorkersRequested = 1
        ..fxWorkersRunning = 1;
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig(sampleRate: 96000));
      expect(repo.monitorThroughHeld(0), isTrue);
      expect(repo.state.fxHeld, isEmpty);
    });

    test('it stays ignored while a chain is off for lack of room', () {
      start(workers: 0, inputs: [0], tracks: [0]);
      expect(turnOn(0), EngineResult.ok);
      repo.setMonitorEffects(input: 1, effects: [..._rack(), ..._rack()]);
      expect(repo.state.fxHeld, isNotEmpty);
      expect(repo.monitorThroughHeld(0), isTrue);
      expect(inForce(0), le.MonitorThrough.off);
    });

    test('it gives way to a pair being linked (SEG-256)', () {
      start(inputs: [0], tracks: [0, 1]);
      expect(turnOn(0), EngineResult.ok);
      expect(repo.monitorThroughHeld(0), isFalse);
      expect(repo.setInputPair(input: 0, paired: true), EngineResult.ok);
      expect(repo.monitorThroughHeld(0), isTrue);
      expect(inForce(0), le.MonitorThrough.off);
      expect(repo.setInputPair(input: 0, paired: false), EngineResult.ok);
      expect(repo.monitorThroughHeld(0), isFalse);
      expect(inForce(0), le.MonitorThrough.armed);
    });

    test('it gives way to the chain a right input gets back when its pair is '
        'unlinked (SEG-256)', () {
      start(inputs: [1, 2, 3], tracks: [0]);
      repo.setLaneInput(channel: 0, lane: 0, inputChannel: 2);
      // The left input has no effects, so the pair rests the right one's.
      expect(repo.setInputPair(input: 0, paired: true), EngineResult.ok);
      expect(turnOn(0), EngineResult.ok);
      expect(repo.setInputPair(input: 0, paired: false), EngineResult.ok);
      expect(repo.monitorThroughHeld(0), isTrue);
      const right = FxAddress(stage: FxStage.input, index: 1);
      expect(repo.fxChainHeld(right), isFalse);
      expect(repo.fxRoomNs, greaterThanOrEqualTo(0));
    });

    test('it never refuses a control assignment or an audio setting', () {
      start(inputs: [0, 1], tracks: [0]);
      repo
        ..setMonitorEffects(input: 2, effects: _rack())
        ..setMonitorChainEnabled(input: 2, enabled: false);
      const chain = FxSwitchKey.chain(
        FxAddress(stage: FxStage.input, index: 2),
      );
      final reach = [
        FxControlReach(whenOn: {chain}),
      ];
      final room = repo.fxRoomAt(96000, 64);
      expect(repo.fxReachFits(reach), isTrue);
      expect(turnOn(0), EngineResult.ok);
      expect(repo.fxReachFits(reach), isTrue);
      expect(repo.fxRoomAt(96000, 64), room);
      repo.setFxReach(reach);
      expect(repo.monitorThroughHeld(0), isTrue);
      expect(repo.state.fxHeld, isEmpty);
    });

    test('a take prints the same with it on and off', () {
      int preCount(MonitorThrough mode) {
        start(inputs: [1], tracks: [0]);
        repo.setMonitorEffects(
          input: 0,
          effects: _rack(placement: FxPlacement.post),
        );
        expect(turnOn(0, mode), EngineResult.ok);
        expect(repo.record(), EngineResult.ok);
        return engine.recipes[(le.FxOwner.lane, 0, 0)]!.preCount;
      }

      expect(preCount(MonitorThrough.armed), preCount(MonitorThrough.off));
      // The take's own effects run on; the setting gives way to them.
      expect(repo.state.fxHeld, isEmpty);
    });
  });

  group('what the engine is told', () {
    test('each change once, and all of it again after a restart', () {
      start();
      turnOn(0);
      turnOn(0);
      turnOn(2, MonitorThrough.recording);
      repo
        ..setSelectedTrack(2, armed: true)
        ..setSelectedTrack(2, armed: true)
        ..setMonitorInputMode(input: 1, mode: MonitorMode.auto);
      expect(engine.monitorThroughCalls, [
        (0, le.MonitorThrough.armed),
        (2, le.MonitorThrough.recording),
      ]);
      expect(engine.armedTrackCalls, [2]);
      expect(engine.monitorWhileRecording[1], isTrue);

      engine.monitorThroughCalls.clear();
      engine.armedTrackCalls.clear();
      engine.monitorWhileRecording.clear();
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig(sampleRate: 96000));
      expect(engine.monitorThroughCalls, [
        (0, le.MonitorThrough.armed),
        (2, le.MonitorThrough.recording),
      ]);
      expect(engine.armedTrackCalls, [2]);
      expect(engine.monitorWhileRecording, {1: true});

      repo.setMonitorInputMode(input: 1, mode: MonitorMode.on);
      expect(engine.monitorWhileRecording[1], isFalse);
    });

    /// What the engine was told of the armed track since the last call.
    List<int?> armed() {
      final calls = [...engine.armedTrackCalls];
      engine.armedTrackCalls.clear();
      return calls;
    }

    test('a track on Selected is the armed one while it is selected, in any '
        'mode, and one on Armed only in Record mode', () {
      start();
      turnOn(0, MonitorThrough.selected);
      turnOn(1);
      expect(engine.monitorThroughCalls, [
        (0, le.MonitorThrough.armed),
        (1, le.MonitorThrough.armed),
      ]);
      repo.setSelectedTrack(0, armed: true);
      expect(armed(), [0]);
      // The mode changes: nothing moves.
      repo
        ..setSelectedTrack(0, armed: false)
        ..setSelectedTrack(0, armed: true)
        ..setSelectedTrack(0, armed: false);
      expect(armed(), isEmpty);
      // The selection does, to one that needs Record mode and back.
      repo.setSelectedTrack(1, armed: false);
      expect(armed(), [null]);
      repo.setSelectedTrack(1, armed: true);
      expect(armed(), [1]);
      repo.setSelectedTrack(0, armed: false);
      expect(armed(), [0]);
    });

    test('a selection that goes between tracks on Selected and on Armed is '
        'told in one step each, never through none', () {
      start();
      turnOn(0, MonitorThrough.selected);
      turnOn(1, MonitorThrough.selected);
      turnOn(2);
      for (final track in [0, 1, 0, 1]) {
        repo.setSelectedTrack(track, armed: false);
      }
      expect(armed(), [0, 1, 0, 1]);
      for (final track in [2, 0, 2, 1]) {
        repo.setSelectedTrack(track, armed: true);
      }
      expect(armed(), [2, 0, 2, 1]);
    });

    test('choosing or leaving Selected on the selected track applies at '
        'once, outside Record mode too', () {
      start();
      repo.setSelectedTrack(0, armed: false);
      turnOn(0);
      expect(armed(), isEmpty);
      turnOn(0, MonitorThrough.selected);
      expect(armed(), [0]);
      turnOn(0, MonitorThrough.recording);
      expect(armed(), [null]);
      expect(inForce(0), le.MonitorThrough.recording);
      turnOn(0, MonitorThrough.selected);
      expect(armed(), [0]);
      turnOn(0, MonitorThrough.off);
      expect(armed(), [null]);
      expect(inForce(0), le.MonitorThrough.off);
    });

    test('a restarted engine hears of a track on Selected again', () {
      start();
      turnOn(0, MonitorThrough.selected);
      repo.setSelectedTrack(0, armed: false);
      armed();
      engine.monitorThroughCalls.clear();
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig(sampleRate: 96000));
      expect(engine.monitorThroughCalls, [(0, le.MonitorThrough.armed)]);
      expect(armed(), [0]);
    });

    test('a session load brings Selected in on the selected track, and takes '
        'it away', () async {
      start();
      repo.setSelectedTrack(1, armed: false);
      armed();
      await repo.applySession(
        const SessionRig(trackMonitorThrough: {1: MonitorThrough.selected}),
      );
      expect(repo.allMonitorThrough(), {1: MonitorThrough.selected});
      expect(inForce(1), le.MonitorThrough.armed);
      expect(armed(), [1]);
      await repo.applySession(
        const SessionRig(trackMonitorThrough: {1: MonitorThrough.armed}),
      );
      expect(armed(), [null]);
    });

    test('Selected gives way when there is no room, as the others do', () {
      start(inputs: [0, 1, 2, 3], tracks: [0]);
      repo.setSelectedTrack(0, armed: false);
      expect(turnOn(0, MonitorThrough.selected), EngineResult.capacity);
      expect(repo.monitorThrough(0), MonitorThrough.off);
      repo.setMonitorThrough(
        channel: 0,
        mode: MonitorThrough.selected,
        restoring: true,
      );
      expect(repo.monitorThroughHeld(0), isTrue);
      expect(inForce(0), le.MonitorThrough.off);
    });

    test("Stop's mute carries its mark on every lane, another does not", () {
      start();
      repo
        ..setLaneCount(channel: 0, count: 2)
        ..setMute(muted: true)
        ..setMute(muted: false);
      expect(engine.stopMutes, isEmpty);
      repo.setMute(muted: true, byStop: true);
      expect(engine.stopMutes, [(0, 0), (0, 1)]);
      expect(repo.trackMuted(0), isTrue);
    });
  });

  group('the balance and pan of lanes with no take', () {
    const left = (gain: 1.0, pan: -0.5);

    void panInput(double pan) => repo.applyMixSettings(
      repo.mixSettingsSnapshot.copyWith(inputSetup: InputSetup(pan: {0: pan})),
    );

    test('follow the input when it is turned on and when the input moves', () {
      start();
      panInput(-0.5);
      expect(engine.sourceImages[(0, 0)], isNot(left));
      turnOn(0);
      expect(engine.sourceImages[(0, 0)], left);
      panInput(0.25);
      expect(engine.sourceImages[(0, 0)], (gain: 1.0, pan: 0.25));
      // The take brings what the lane has already.
      repo.record();
      expect(engine.lastRecordImage!.lanes[0], (gain: 1.0, pan: 0.25));
    });

    test('are left alone on a track that holds a take or can get one back', () {
      for (final track in [
        _track(le.TrackState.playing),
        _track(le.TrackState.empty, undoDepth: 1),
        _track(le.TrackState.empty, redoDepth: 1),
        _track(le.TrackState.empty, clearRestore: true),
      ]) {
        start();
        engine.nextSnapshot = _snapshot(first: track);
        turnOn(0);
        engine.sourceImages.clear();
        panInput(-0.5);
        expect(engine.sourceImages, isEmpty);
      }
    });

    test('wait while a command that could bring a take is in flight', () {
      start();
      panInput(-0.5);
      engine
        ..sourceImages.clear()
        ..commandsAreSettled = false;
      turnOn(0);
      expect(engine.sourceImages, isEmpty);
      engine.commandsAreSettled = true;
      turnOn(0, MonitorThrough.recording);
      expect(engine.sourceImages[(0, 0)], left);
    });

    test('sending them does not hold up a Record press', () {
      start();
      panInput(-0.5);
      engine.publishMixCommands = false;
      turnOn(0);
      expect(engine.pendingMix, isNotNull);
      expect(repo.record(), EngineResult.ok);
    });
  });

  test('a session load sets every track', () async {
    start();
    turnOn(0);
    turnOn(1);
    await repo.applySession(
      const SessionRig(trackMonitorThrough: {1: MonitorThrough.recording}),
    );
    expect(repo.allMonitorThrough(), {1: MonitorThrough.recording});
    expect(inForce(0), le.MonitorThrough.off);
    expect(inForce(1), le.MonitorThrough.recording);
  });

  test('a session load that fails with the old rig still in place keeps its '
      'settings', () async {
    start();
    turnOn(0);
    engine.refusesClear = true;
    await expectLater(
      repo.applySession(
        const SessionRig(trackMonitorThrough: {1: MonitorThrough.recording}),
      ),
      throwsStateError,
    );
    expect(repo.allMonitorThrough(), {0: MonitorThrough.armed});
    expect(inForce(0), le.MonitorThrough.armed);
  });

  test('saved settings come back without room, and wait for it', () {
    start(inputs: [0, 1, 2, 3], tracks: [0]);
    expect(
      repo.setMonitorThrough(
        channel: 0,
        mode: MonitorThrough.armed,
        restoring: true,
      ),
      EngineResult.ok,
    );
    expect(repo.monitorThrough(0), MonitorThrough.armed);
    expect(repo.monitorThroughHeld(0), isTrue);
    expect(inForce(0), le.MonitorThrough.off);
  });

  group('the state', () {
    LooperState shown({bool muted = false}) {
      engine.nextSnapshot = _snapshot(
        first: le.TrackSnapshot(
          state: le.TrackState.playing,
          volume: 1,
          muted: muted,
          lengthFrames: 96000,
          undoDepth: 0,
          rms: 0,
          peak: 0,
          lanes: [
            le.LaneSnapshot(
              inputChannel: 0,
              outputMask: 0x3,
              volume: 1,
              muted: muted,
              lengthFrames: 96000,
              rms: 0,
              peak: 0,
            ),
          ],
        ),
      );
      ticks.add(null);
      return repo.state;
    }

    test('shows each track’s setting, and the selected track', () {
      start();
      turnOn(0);
      repo.setSelectedTrack(2, armed: true);
      final state = shown();
      expect(state.tracks[0].monitorThrough, MonitorThrough.armed);
      expect(state.tracks[0].monitorThroughHeld, isFalse);
      expect(state.tracks[1].monitorThrough, MonitorThrough.off);
      expect(state.selectedTrack, 2);
      expect(state.armedTrack, 2);
      repo.setSelectedTrack(2, armed: false);
      expect(shown().selectedTrack, 2);
      expect(repo.state.armedTrack, isNull);
    });

    test('shows which mute is Stop’s', () async {
      start();
      addTearDown(repo.looperState.listen((_) {}).cancel);
      await pumpEventQueue();
      shown();
      repo.setMute(muted: true, byStop: true);
      expect(shown(muted: true).tracks[0].lanes[0].mutedByStop, isTrue);
      expect(shown().tracks[0].lanes[0].mutedByStop, isFalse);
      repo.setMute(muted: false);
      shown();
      repo.setMute(muted: true);
      shown(muted: true);
      // A Stop on a track the player muted leaves the player's mute.
      repo.setMute(muted: true, byStop: true);
      expect(shown(muted: true).tracks[0].lanes[0].mutedByStop, isFalse);
    });
  });
}
