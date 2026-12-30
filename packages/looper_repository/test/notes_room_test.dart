import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' as le;

import 'helpers/fake_audio_engine.dart';

const _input = FxAddress(stage: FxStage.input);

/// Effects that ring no tail, so one that is off costs nothing at once.
List<TrackEffect> _cabs(int count, {bool enabled = true, FxRack? rack}) => [
  for (var i = 0; i < count; i++)
    BuiltInEffect(type: TrackEffectType.ampCab, enabled: enabled, rack: rack),
];

/// Notes when the time for notes is sent among the other calls.
class _Engine extends FakeAudioEngine {
  le.EngineResult roomResult = le.EngineResult.ok;
  final List<int> rooms = [];

  @override
  le.EngineResult setNotesRoom(int nsPerFrame) {
    if (!roomResult.isOk) return roomResult;
    calls.add('setNotesRoom');
    rooms.add(nsPerFrame);
    return le.EngineResult.ok;
  }
}

void main() {
  // SEG-341.
  group('the time the notes of the instruments have', () {
    late _Engine engine;
    late LooperRepository repo;
    late StreamController<void> ticks;

    /// The effects one chain can have on an input.
    int cabsThatFit() {
      var count = 0;
      while (fxChainCostNs(_cabs(count + 1), period: 32, sampleRate: 48000) <=
          fxBudgetNs(48000, period: 32)) {
        count++;
      }
      return count;
    }

    void run(int rate, int period) => engine.nextSnapshot = le.EngineSnapshot(
      isRunning: true,
      sampleRate: rate,
      bufferFrames: period,
      inputChannels: 4,
      outputChannels: 4,
      framesProcessed: 0,
      xrunCount: 0,
      inputRms: 0,
      inputPeak: 0,
      outputRms: 0,
      latencyState: le.LatencyState.idle,
      measuredLatencyMs: -1,
      tracks: const [le.TrackSnapshot.empty(), le.TrackSnapshot.empty()],
    );

    int roomNow() => notesRoomNs(repo.fxCostNs, sampleRate: 48000, period: 32);

    setUp(() {
      engine = _Engine();
      run(48000, 32);
      ticks = StreamController<void>.broadcast(sync: true);
      addTearDown(ticks.close);
      repo = LooperRepository(engine: engine, ticker: ticks.stream);
      addTearDown(repo.dispose);
      addTearDown(repo.looperState.listen((_) {}).cancel);
    });

    void start() => repo.startEngine(const EngineConfig(sampleRate: 48000));

    test('is sent when the engine starts, and again after a restart', () {
      start();
      final all = notesRoomNs(0, sampleRate: 48000, period: 32);
      expect(engine.rooms, [all]);
      repo.stopEngine();
      start();
      expect(engine.rooms, [all, all]);
    });

    test('gets smaller before a chain reaches the engine', () {
      start();
      engine.calls.clear();
      repo.setMonitorEffects(input: 0, effects: _cabs(3));
      expect(engine.rooms.last, roomNow());
      expect(engine.rooms.last, lessThan(engine.rooms.first));
      expect(
        engine.calls.indexOf('setNotesRoom'),
        lessThan(engine.calls.indexOf('setFxRecipe')),
      );
      expect(engine.calls, contains('setNotesRoom'));
    });

    test('gets smaller before an effect, a rack or a chain is switched on', () {
      const rack = FxRack(id: 'r', name: 'R', bypassed: true);
      final off = _cabs(3, enabled: false);
      final racked = _cabs(3, rack: rack);
      const loop = FxAddress(stage: FxStage.loop, lane: 0);
      const track = FxAddress(stage: FxStage.track);
      const all = FxAddress(stage: FxStage.allTracks);
      const output = FxAddress(stage: FxStage.output);
      final chains = <FxAddress, void Function(List<TrackEffect>)>{
        _input: (fx) => repo.setMonitorEffects(input: 0, effects: fx),
        loop: (fx) => repo.setLaneEffects(channel: 0, lane: 0, effects: fx),
        track: (fx) => repo.setTrackEffects(channel: 0, effects: fx),
        all: (fx) => repo.setAllTracksEffects(effects: fx),
        output: (fx) => repo.setOutputEffects(bus: 0, effects: fx),
      };
      final effectOn = <FxAddress, void Function()>{
        _input: () =>
            repo.setMonitorEffectEnabled(input: 0, index: 0, enabled: true),
        loop: () => repo.setLaneEffectEnabled(
          channel: 0,
          lane: 0,
          index: 0,
          enabled: true,
        ),
        track: () =>
            repo.setTrackEffectEnabled(channel: 0, index: 0, enabled: true),
        all: () => repo.setAllTracksEffectEnabled(index: 0, enabled: true),
        output: () =>
            repo.setOutputEffectEnabled(bus: 0, index: 0, enabled: true),
      };
      final chainSwitch = <FxAddress, void Function({required bool enabled})>{
        _input: ({required enabled}) =>
            repo.setMonitorChainEnabled(input: 0, enabled: enabled),
        loop: ({required enabled}) =>
            repo.setLaneChainEnabled(channel: 0, lane: 0, enabled: enabled),
        track: ({required enabled}) =>
            repo.setTrackChainEnabled(channel: 0, enabled: enabled),
        all: ({required enabled}) =>
            repo.setAllTracksChainEnabled(enabled: enabled),
        output: ({required enabled}) =>
            repo.setOutputChainEnabled(bus: 0, enabled: enabled),
      };
      start();
      void expectFirst(FxAddress at, String what, void Function() switchOn) {
        ticks.add(null);
        engine.calls.clear();
        final before = engine.rooms.last;
        switchOn();
        final reason = '$what at ${at.stage}';
        expect(engine.rooms.last, lessThan(before), reason: reason);
        expect(engine.rooms.last, roomNow(), reason: reason);
        final sent = engine.calls.indexOf('setNotesRoom');
        final on = engine.calls.indexWhere(
          (call) => call.endsWith('FxEnabled') || call.endsWith('ChainEnabled'),
        );
        expect(sent, isNonNegative, reason: reason);
        expect(sent, lessThan(on), reason: reason);
      }

      for (final MapEntry(key: at, value: put) in chains.entries) {
        put(off);
        expectFirst(at, 'an effect', effectOn[at]!);
        put(racked);
        expectFirst(
          at,
          'a rack',
          () => repo.setRackEnabled(address: at, rackId: 'r', enabled: true),
        );
        put(_cabs(3));
        chainSwitch[at]!(enabled: false);
        expectFirst(at, 'a chain', () => chainSwitch[at]!(enabled: true));
        put(const []);
      }
    });

    test('grows from the poll, once the chain that left is gone', () {
      start();
      repo.setMonitorEffects(input: 0, effects: _cabs(3));
      final small = engine.rooms.last;
      ticks.add(null);
      engine.publishRecipes = false;
      repo.setMonitorEffects(input: 0, effects: const []);
      ticks.add(null);
      expect(engine.rooms.last, small, reason: 'the chain still runs');
      engine.publishRecipe((le.FxOwner.monitor, 0, 0));
      ticks.add(null);
      expect(engine.rooms.last, notesRoomNs(0, sampleRate: 48000, period: 32));
    });

    test('is sent once while nothing changes', () {
      start();
      for (var i = 0; i < 5; i++) {
        ticks.add(null);
      }
      expect(engine.rooms, hasLength(1));
    });

    test('is sent again when the engine refused it', () {
      engine.roomResult = le.EngineResult.notReady;
      start();
      expect(engine.rooms, isEmpty);
      engine.roomResult = le.EngineResult.ok;
      ticks.add(null);
      expect(engine.rooms, [notesRoomNs(0, sampleRate: 48000, period: 32)]);
    });

    test('follows the sample rate and the block length', () {
      start();
      run(96000, 64);
      start();
      expect(engine.rooms.last, notesRoomNs(0, sampleRate: 96000));
    });

    test('is never less than what is set aside, also with the effects at '
        'their limit', () {
      start();
      repo.setMonitorEffects(input: 0, effects: _cabs(cabsThatFit()));
      expect(repo.state.fxHeld, isEmpty);
      expect(engine.rooms.last, greaterThanOrEqualTo(1250));
      expect(engine.rooms.last, lessThan(1400));
      // One more is held off, and the notes keep their time.
      repo.setTrackEffects(channel: 0, effects: _cabs(20));
      expect(repo.state.fxHeld, isNotEmpty);
      expect(engine.rooms.last, greaterThanOrEqualTo(1250));
    });
  });
}
