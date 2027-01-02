import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' as le;

import 'helpers/fake_audio_engine.dart';

const _input = FxAddress(stage: FxStage.input);
const _lane = FxAddress(stage: FxStage.loop, lane: 0);

/// Effects that ring no tail, so one that is off costs nothing at once.
List<TrackEffect> _cabs(
  int count, {
  bool enabled = true,
  FxRack? rack,
  FxPlacement placement = FxPlacement.post,
}) => [
  for (var i = 0; i < count; i++)
    BuiltInEffect(
      type: TrackEffectType.ampCab,
      enabled: enabled,
      rack: rack,
      placement: placement,
    ),
];

/// An EQ with none of its sections running.
BuiltInEffect _flatEq() {
  final eq = BuiltInEffect(type: TrackEffectType.eq, slotId: 'eq');
  return eq.copyWith(params: [...eq.params]..[14] = 0);
}

/// Notes when the time for notes is sent among the other calls.
class _Engine extends FakeAudioEngine {
  le.EngineResult roomResult = le.EngineResult.ok;
  final List<int> rooms = [];

  /// How often the engine's state was read.
  int snapshots = 0;

  @override
  le.EngineSnapshot snapshot() {
    snapshots++;
    return super.snapshot();
  }

  @override
  le.EngineResult setTrackMonitorThrough({
    required int channel,
    required le.MonitorThrough mode,
  }) {
    calls.add('setTrackMonitorThrough');
    return super.setTrackMonitorThrough(channel: channel, mode: mode);
  }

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

    void run(int rate, int period, {bool counting = false}) =>
        engine.nextSnapshot = le.EngineSnapshot(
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
          tracks: [
            for (var i = 0; i < 8; i++)
              le.TrackSnapshot(
                state: le.TrackState.empty,
                volume: 1,
                muted: false,
                lengthFrames: 0,
                undoDepth: 0,
                rms: 0,
                peak: 0,
                pending: counting && i == 0,
                lanes: const [
                  le.LaneSnapshot(
                    inputChannel: 0,
                    outputMask: 3,
                    volume: 1,
                    muted: false,
                    lengthFrames: 0,
                    rms: 0,
                    peak: 0,
                  ),
                ],
              ),
          ],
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
      expect(engine.rooms.last, roomNow());
      expect(engine.rooms.last, lessThan(1400));
    });

    test('is not touched by a chain that is held off', () {
      start();
      repo.setMonitorEffects(input: 0, effects: _cabs(3));
      ticks.add(null);
      final room = engine.rooms.last;
      expect(room, greaterThan(2000));
      engine.rooms.clear();

      repo.setTrackEffects(channel: 0, effects: _cabs(cabsThatFit() + 4));
      expect(repo.state.fxHeld, isNotEmpty);
      ticks.add(null);
      expect(engine.rooms, isEmpty);

      // The holds are worked out again from nothing.
      repo.setFxReach([
        FxControlReach(whenOn: {const FxSwitchKey.chain(_input)}),
      ]);
      expect(repo.state.fxHeld, isNotEmpty);
      ticks.add(null);
      expect(engine.rooms, isEmpty);
      expect(roomNow(), room);
    });

    test('gets smaller before a setting makes an effect dearer', () {
      final octaver = [BuiltInEffect(type: TrackEffectType.octaver)];
      const mode = 3;
      final sets =
          <
            String,
            ({
              void Function(List<TrackEffect>) put,
              void Function(double value) turn,
            })
          >{
            'setMonitorInputFxParam': (
              put: (fx) => repo.setMonitorEffects(input: 0, effects: fx),
              turn: (value) => repo.setMonitorEffectParam(
                input: 0,
                index: 0,
                param: mode,
                value: value,
              ),
            ),
            'setLaneFxParam': (
              put: (fx) =>
                  repo.setLaneEffects(channel: 0, lane: 0, effects: fx),
              turn: (value) => repo.setLaneEffectParam(
                channel: 0,
                lane: 0,
                index: 0,
                param: mode,
                value: value,
              ),
            ),
            'setTrackFxParam': (
              put: (fx) => repo.setTrackEffects(channel: 0, effects: fx),
              turn: (value) => repo.setTrackEffectParam(
                channel: 0,
                index: 0,
                param: mode,
                value: value,
              ),
            ),
            'setAllTracksFxParam': (
              put: (fx) => repo.setAllTracksEffects(effects: fx),
              turn: (value) => repo.setAllTracksEffectParam(
                index: 0,
                param: mode,
                value: value,
              ),
            ),
            'setOutputFxParam': (
              put: (fx) => repo.setOutputEffects(bus: 0, effects: fx),
              turn: (value) => repo.setOutputEffectParam(
                bus: 0,
                index: 0,
                param: mode,
                value: value,
              ),
            ),
          };
      start();
      for (final MapEntry(key: write, value: (:put, :turn)) in sets.entries) {
        put(octaver);
        ticks.add(null);
        final before = engine.rooms.last;
        engine.calls.clear();
        turn(1);
        expect(engine.rooms.last, lessThan(before), reason: write);
        expect(engine.rooms.last, roomNow(), reason: write);
        expect(engine.calls, contains(write));
        expect(
          engine.calls.indexOf('setNotesRoom'),
          lessThan(engine.calls.indexOf(write)),
          reason: write,
        );
        // Cheaper again, it gives the time back at the next look.
        turn(0);
        ticks.add(null);
        expect(engine.rooms.last, before, reason: write);
        put(const []);
      }
    });

    test('gets smaller before a setting makes an effect dearer beside the '
        'one a control moves', () {
      start();
      repo
        ..setMonitorEffects(input: 0, effects: [_flatEq()])
        ..setFxReach([
          FxControlReach(moves: {const FxParamKey(_input, 'eq', 4)}),
        ]);
      ticks.add(null);
      final before = engine.rooms.last;
      engine.calls.clear();
      repo.setMonitorEffectParam(input: 0, index: 0, param: 1, value: 1);
      expect(engine.rooms.last, lessThan(before));
      expect(engine.rooms.last, roomNow());
      expect(
        engine.calls.indexOf('setNotesRoom'),
        lessThan(engine.calls.indexOf('setMonitorInputFxParam')),
      );
    });

    test('gets smaller before the first band of an EQ runs at 44.1 kHz', () {
      run(44100, 32);
      start();
      repo.setMonitorEffects(input: 0, effects: [_flatEq()]);
      ticks.add(null);
      final before = engine.rooms.last;
      repo.setMonitorEffectParam(input: 0, index: 0, param: 1, value: 1);
      expect(engine.rooms.last, lessThan(before));
    });

    test('gets smaller before a setting makes a take run its effects '
        'live', () async {
      start();
      repo.setMonitorEffects(
        input: 0,
        effects: _cabs(3, placement: FxPlacement.pre),
      );
      await repo.settleFxRecipes();
      await repo.settleMixSettings();
      ticks.add(null);
      expect(repo.record(), EngineResult.ok);
      ticks.add(null);
      repo.setMonitorEffects(input: 0, effects: const []);
      ticks.add(null);
      final before = engine.rooms.last;
      expect(before, notesRoomNs(0, sampleRate: 48000, period: 32));
      engine.calls.clear();
      repo.setLaneEffectParam(
        channel: 0,
        lane: 0,
        index: 0,
        param: 0,
        value: 0.9,
      );
      expect(engine.rooms.last, lessThan(before));
      expect(engine.rooms.last, roomNow());
      expect(
        engine.calls.indexOf('setNotesRoom'),
        lessThan(engine.calls.indexOf('setLaneFxParam')),
      );
    });

    for (final MapEntry(key: how, value: edit)
        in <String, void Function(LooperRepository)>{
          'a rack switched off': (repo) =>
              repo.setRackEnabled(address: _lane, rackId: 'r', enabled: false),
          'an effect switched off': (repo) => repo.setLaneEffectEnabled(
            channel: 0,
            lane: 0,
            index: 0,
            enabled: false,
          ),
          'a setting': (repo) => repo.setLaneEffectParam(
            channel: 0,
            lane: 0,
            index: 0,
            param: 0,
            value: 0.9,
          ),
        }.entries) {
      test('is not touched by a take that plays its image on, as its effects '
          'do not fit live: $how', () async {
        start();
        repo.setMonitorEffects(
          input: 0,
          effects: [
            ..._cabs(3, placement: FxPlacement.pre),
            ..._cabs(
              1,
              placement: FxPlacement.pre,
              rack: const FxRack(id: 'r', name: 'R'),
            ),
          ],
        );
        await repo.settleFxRecipes();
        await repo.settleMixSettings();
        ticks.add(null);
        expect(repo.record(), EngineResult.ok);
        ticks.add(null);
        repo.setMonitorEffects(input: 0, effects: _cabs(cabsThatFit() - 2));
        ticks.add(null);
        expect(repo.state.fxHeld, isEmpty);
        final room = engine.rooms.last;
        engine.rooms.clear();

        edit(repo);
        expect(repo.state.fxHeld, {_lane});
        ticks.add(null);
        expect(engine.rooms, isEmpty);
        expect(roomNow(), room);
      });
    }

    test("gets smaller before a track's effects are heard on its input", () {
      start();
      repo
        ..setMonitorEffects(input: 0, effects: _cabs(2))
        ..setTrackEffects(channel: 0, effects: _cabs(2));
      ticks.add(null);
      final before = engine.rooms.last;
      engine.calls.clear();
      repo.setMonitorThrough(channel: 0, mode: MonitorThrough.recording);
      expect(repo.monitorThroughHeld(0), isFalse);
      expect(engine.rooms.last, lessThan(before));
      expect(engine.rooms.last, roomNow());
      expect(
        engine.calls.indexOf('setNotesRoom'),
        lessThan(engine.calls.indexOf('setTrackMonitorThrough')),
      );
    });

    test('follows every change at the next look', () {
      start();
      final octaver = BuiltInEffect(
        type: TrackEffectType.octaver,
        params: const [0.5, 0.5, 0.5, 1],
      );
      repo
        ..setMonitorEffects(input: 0, effects: [octaver])
        ..setAllTracksEffects(effects: [octaver])
        ..setOutputEffects(bus: 0, effects: _cabs(1))
        ..setMonitorEffects(input: 1, effects: [_flatEq()])
        ..setTrackEffects(channel: 0, effects: _cabs(2))
        ..setTrackEffects(
          channel: 1,
          effects: _cabs(
            2,
            rack: const FxRack(id: 'r', name: 'R'),
          ),
        )
        ..setFxReach([
          FxControlReach(
            moves: {
              const FxParamKey(
                FxAddress(stage: FxStage.input, index: 1),
                'eq',
                4,
              ),
            },
          ),
        ]);
      ticks.add(null);
      final changes = <String, void Function()>{
        // A control moves the gain of one band, so this makes two that run.
        'another band of an EQ': () =>
            repo.setMonitorEffectParam(input: 1, index: 0, param: 1, value: 1),
        "an input's setting": () =>
            repo.setMonitorEffectParam(input: 0, index: 0, param: 3, value: 0),
        "All tracks' setting": () =>
            repo.setAllTracksEffectParam(index: 0, param: 3, value: 0),
        'an effect switched off': () =>
            repo.setTrackEffectEnabled(channel: 0, index: 0, enabled: false),
        'a rack switched off': () => repo.setRackEnabled(
          address: const FxAddress(stage: FxStage.track, index: 1),
          rackId: 'r',
          enabled: false,
        ),
        'a chain switched off': () =>
            repo.setOutputChainEnabled(bus: 0, enabled: false),
        'a control that can switch it on': () => repo.setFxReach([
          FxControlReach(
            whenOn: {const FxSwitchKey.chain(FxAddress(stage: FxStage.output))},
          ),
        ]),
        'no control': () => repo.setFxReach(const []),
        'a chain removed': () =>
            repo.setTrackEffects(channel: 0, effects: const []),
        'a linked pair': () => repo.setInputPair(input: 0, paired: true),
      };
      for (final MapEntry(key: what, value: change) in changes.entries) {
        final before = engine.rooms.last;
        change();
        for (var i = 0; i < 3; i++) {
          ticks.add(null);
        }
        expect(engine.rooms.last, isNot(before), reason: what);
        expect(engine.rooms.last, roomNow(), reason: what);
      }
    });

    test('is not worked out again at a look with nothing changed, also while '
        'the engine has not taken a chain, or the time', () {
      start();
      repo
        ..setMonitorEffects(input: 0, effects: _cabs(3))
        ..setMonitorThrough(channel: 0, mode: MonitorThrough.recording);
      ticks.add(null);
      int weighed(int looks) {
        final before = repo.fxWeighings;
        for (var i = 0; i < looks; i++) {
          ticks.add(null);
        }
        return repo.fxWeighings - before;
      }

      expect(weighed(5), 0);

      engine.publishRecipes = false;
      repo.setMonitorEffects(input: 0, effects: const []);
      ticks.add(null);
      expect(repo.fxRecipesSettled, isFalse);
      expect(weighed(5), 0, reason: 'a chain waits');

      engine
        ..roomResult = le.EngineResult.notReady
        ..publishRecipe((le.FxOwner.monitor, 0, 0));
      expect(weighed(5), 0, reason: 'the time was refused');
      engine.roomResult = le.EngineResult.ok;
      expect(weighed(1), 0);
      expect(engine.rooms.last, roomNow());
    });

    test('is worked out a few times for a press on two chains, however many '
        'controls alternate', () {
      start();
      const other = FxAddress(stage: FxStage.track, index: 1);
      const track = FxAddress(stage: FxStage.track);
      List<TrackEffect> chain({required bool on}) => _cabs(
        2,
        rack: FxRack(id: 'r', name: 'R', bypassed: !on),
      );
      for (var t = 0; t < 8; t++) {
        repo.setTrackEffects(
          channel: t,
          effects: chain(on: t.isEven),
        );
      }
      repo.setFxReach([
        for (var t = 0; t < 8; t += 2)
          FxControlReach(
            whenOn: {
              FxSwitchKey.rack(FxAddress(stage: FxStage.track, index: t), 'r'),
            },
            whenOff: {
              FxSwitchKey.rack(
                FxAddress(stage: FxStage.track, index: t + 1),
                'r',
              ),
            },
          ),
      ]);
      ticks.add(null);
      final before = repo.fxWeighings;
      repo.fxPress(
        {
          track: (entries: chain(on: false), on: true),
          other: (entries: chain(on: true), on: true),
        },
        () => repo
          ..setTrackEffects(channel: 0, effects: chain(on: false))
          ..setTrackEffects(channel: 1, effects: chain(on: true)),
      );
      ticks.add(null);
      expect(repo.fxWeighings - before, lessThanOrEqualTo(7));
    });

    test('is worked out from one reading of the engine a look', () {
      start();
      repo.setMonitorEffects(input: 0, effects: _cabs(3));
      ticks
        ..add(null)
        ..add(null);
      final before = engine.snapshots;
      ticks.add(null);
      expect(engine.snapshots - before, 1);
    });

    test('counts an effect edited while its track counted in, once the take '
        'has landed', () async {
      start();
      repo.setMonitorEffects(input: 0, effects: _cabs(1));
      await repo.settleFxRecipes();
      engine.publishRecordImages = false;
      await repo.settleMixSettings();
      ticks.add(null);
      expect(repo.record(), EngineResult.ok);
      run(48000, 32, counting: true);
      repo.setLaneEffects(channel: 0, lane: 0, effects: _cabs(2));
      ticks.add(null);
      engine.publishImage(0);
      ticks.add(null);
      expect(repo.fxRecipesSettled, isTrue);
      repo.setMonitorEffects(input: 0, effects: const []);
      ticks.add(null);
      // Only the take's own effect is left.
      expect(repo.laneEffects(0, 0), hasLength(1));
      expect(engine.rooms.last, roomNow());
    });

    test('is smaller from before a Bounce Undo brings effects back, until '
        'the engine answers', () async {
      start();
      final cabs = _cabs(3);
      repo.setLaneEffects(channel: 0, lane: 0, effects: cabs);
      await repo.settleMixSettings();
      await repo.settleFxRecipes();
      final outcome = await repo
          .bounce(
            const SelectedRender(sources: {1}, tails: RenderTailRule.cut),
            destination: 0,
            keepSources: true,
          )
          .run!
          .outcome;
      expect(outcome.result, EngineResult.ok);
      ticks.add(null);
      final all = notesRoomNs(0, sampleRate: 48000, period: 32);
      expect(engine.rooms.last, all);

      engine.bounceGroups[(0, redo: false)] = const le.BounceGroup(
        destination: 0,
        sources: {},
        whole: true,
      );
      engine
        ..withholdReceipts = true
        ..calls.clear();
      final undo = repo.undoBounce(channel: 0);
      while (engine.bounceRecoveries.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      final small = notesRoomNs(
        fxLoadNs(
          serial: 0,
          jobs: [fxChainCostNs(cabs, period: 32, sampleRate: 48000)],
          period: 32,
          trackJobs: 1,
        ),
        sampleRate: 48000,
        period: 32,
      );
      expect(engine.rooms.last, small);
      expect(
        engine.calls.indexOf('setNotesRoom'),
        lessThan(engine.calls.indexOf('undoBounce')),
      );
      ticks.add(null);
      expect(engine.rooms.last, small, reason: 'not answered yet');
      engine.answerWithheld();
      ticks.add(null);
      await undo;
      ticks.add(null);
      expect(repo.laneEffects(0, 0), hasLength(3));
      expect(engine.rooms.last, small);
    });
  });
}
