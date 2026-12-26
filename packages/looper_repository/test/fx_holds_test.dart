import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:segno_engine/segno_engine.dart' show LaneSource;

import 'helpers/fake_audio_engine.dart';

/// Ed's Rack, the plan's unit: 2,331 ns a frame at 96 kHz / 64 frames on the
/// console's own table (#1508, #1724, #1755; 2,665 in the plan). The budget
/// there is 6,834, so two fit on the callback and a third does not, and six
/// fit the inputs with two workers and a seventh does not.
List<TrackEffect> _rack() => [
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
    // At Pre, as an input's effects come by default: a take records them.
    BuiltInEffect(type: type, placement: FxPlacement.pre),
];

const _empty = [
  le.TrackSnapshot.empty(),
  le.TrackSnapshot.empty(),
  le.TrackSnapshot.empty(),
  le.TrackSnapshot.empty(),
  le.TrackSnapshot.empty(),
  le.TrackSnapshot.empty(),
  le.TrackSnapshot.empty(),
  le.TrackSnapshot.empty(),
];

const _running = le.EngineSnapshot(
  isRunning: true,
  sampleRate: 96000,
  bufferFrames: 64,
  inputChannels: 8,
  outputChannels: 4,
  framesProcessed: 0,
  xrunCount: 0,
  inputRms: 0,
  inputPeak: 0,
  outputRms: 0,
  latencyState: le.LatencyState.idle,
  measuredLatencyMs: -1,
  tracks: _empty,
);

/// Every track playing a take, so a record press overdubs.
final _playing = le.EngineSnapshot(
  isRunning: true,
  sampleRate: 96000,
  bufferFrames: 64,
  inputChannels: 8,
  outputChannels: 4,
  framesProcessed: 0,
  xrunCount: 0,
  inputRms: 0,
  inputPeak: 0,
  outputRms: 0,
  latencyState: le.LatencyState.idle,
  measuredLatencyMs: -1,
  tracks: [
    for (var t = 0; t < 8; t++)
      const le.TrackSnapshot(
        state: le.TrackState.playing,
        volume: 1,
        muted: false,
        lengthFrames: 96000,
        undoDepth: 0,
        rms: 0,
        peak: 0,
      ),
  ],
);

/// Two empty tracks on input 0, the first waiting on the engine's
/// [trigger] code (0 the grid, 1 a sound), -1 for none.
le.EngineSnapshot _twoEmpty({
  int trigger = -1,
  le.TrackState second = le.TrackState.empty,
}) => le.EngineSnapshot(
  isRunning: true,
  sampleRate: 96000,
  bufferFrames: 64,
  inputChannels: 8,
  outputChannels: 4,
  framesProcessed: 0,
  xrunCount: 0,
  inputRms: 0,
  inputPeak: 0,
  outputRms: 0,
  latencyState: le.LatencyState.idle,
  measuredLatencyMs: -1,
  tracks: [
    for (var t = 0; t < 2; t++)
      le.TrackSnapshot(
        state: t == 0 ? le.TrackState.empty : second,
        volume: 1,
        muted: false,
        lengthFrames: 0,
        undoDepth: 0,
        rms: 0,
        peak: 0,
        pending: trigger >= 0 && t == 0,
        pendingTrigger: t == 0 ? trigger : -1,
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

FxAddress _input(int index) => FxAddress(stage: FxStage.input, index: index);

FxAddress _lane(int track, [int lane = 0]) =>
    FxAddress(stage: FxStage.loop, index: track, lane: lane);

void main() {
  late FakeAudioEngine engine;
  late LooperRepository repo;

  setUp(() {
    engine = FakeAudioEngine()..nextSnapshot = _running;
    repo = LooperRepository(engine: engine)
      ..startEngine(const EngineConfig(sampleRate: 96000));
    addTearDown(repo.dispose);
  });

  test("Ed's Rack charges what the tests assume", () {
    expect(fxChainCostNs(_rack()), 2440);
    expect(fxBudgetNs(96000), 6834);
  });

  group('a take plays what was heard (#1713)', () {
    test('a take records its input chain heard, keeps the chain by value and '
        'charges nothing for it', () {
      repo.setMonitorEffects(input: 0, effects: _rack());
      final input = repo.fxCostNs;
      repo.record();
      expect(engine.lastRecordImage!.heardLanes, {0});
      expect(repo.laneEffects(0, 0), hasLength(9));
      expect(repo.fxChainHeld(_lane(0)), isFalse);
      expect(repo.fxCostNs, input);
      expect(engine.laneSources[(0, 0)], LaneSource.heard);
    });

    test('takes never come in switched off, however many there are', () {
      repo.setMonitorEffects(input: 0, effects: _rack());
      for (var channel = 0; channel < 4; channel++) {
        repo.record(channel: channel);
      }
      for (var channel = 0; channel < 4; channel++) {
        expect(repo.laneEffects(channel, 0), hasLength(9));
        expect(engine.recipes[(le.FxOwner.lane, channel, 0)]!.enabled, isTrue);
      }
      expect(repo.state.fxHeld, isEmpty);
      expect(repo.state.fxHoldNotice, isEmpty);
      expect(repo.fxRoomNs, greaterThanOrEqualTo(0));
    });

    test('takes started together are each heard', () {
      engine.publishRecordImages = false;
      repo
        ..setMonitorEffects(input: 0, effects: _rack())
        ..record()
        ..record(channel: 1);
      engine
        ..publishImage(0)
        ..publishImage(1);
      // The takes land on the next projection.
      repo.setTrackChainEnabled(channel: 7, enabled: true);
      expect(repo.fxChainHeld(_lane(0)), isFalse);
      expect(repo.fxChainHeld(_lane(1)), isFalse);
      expect(engine.heardLanes, {(0, 0), (1, 0)});
    });

    test("editing a take's chain re-amps it, charged like any chain, and "
        'editing it back plays what was heard again', () {
      repo
        ..setMonitorEffects(input: 0, effects: _rack())
        ..record();
      final printed = repo.laneEffects(0, 0);
      final before = repo.fxCostNs;
      expect(
        repo.setLaneEffects(channel: 0, lane: 0, effects: printed.sublist(1)),
        EngineResult.ok,
      );
      expect(engine.laneSources[(0, 0)], LaneSource.clean);
      expect(repo.fxCostNs, greaterThan(before));
      expect(repo.lanePrintedWhenEdited(0, 0), printed);
      expect(repo.allLaneChains()[(0, 0)]!.meta!.printed, printed);
      expect(
        repo.setLaneEffects(channel: 0, lane: 0, effects: printed),
        EngineResult.ok,
      );
      expect(engine.laneSources[(0, 0)], LaneSource.heard);
      expect(repo.fxCostNs, before);
      expect(repo.lanePrintedWhenEdited(0, 0), isNull);
    });

    test('a fresh take recorded dry forgets what an earlier take was '
        'printed with', () {
      repo
        ..setMonitorEffects(input: 0, effects: _rack())
        ..record()
        ..setLaneEffects(
          channel: 0,
          lane: 0,
          effects: [BuiltInEffect(type: TrackEffectType.eq)],
        );
      expect(repo.lanePrintedWhenEdited(0, 0), isNotNull);
      engine.heardLanes.clear();
      repo
        ..setMonitorEffects(input: 0, effects: const [])
        ..record();
      expect(engine.lastRecordImage!.heardLanes, isEmpty);
      expect(repo.lanePrintedWhenEdited(0, 0), isNull);
      expect(repo.allLaneChains()[(0, 0)]?.meta?.printed, isNull);
    });

    group('a re-amp the Effects page did not weigh (#1741)', () {
      /// A take through input 0's rack, and a second rack on input 1: the
      /// two input racks fit; the take's own copy, re-amped, would be a
      /// third.
      void rig() => repo
        ..setMonitorEffects(input: 0, effects: _rack())
        ..record()
        ..setMonitorEffects(input: 1, effects: _rack());

      List<TrackEffect> edited() {
        final chain = repo.laneEffects(0, 0);
        final first = chain.first as BuiltInEffect;
        return [
          first.copyWith(params: [for (final p in first.params) p / 2]),
          ...chain.skip(1),
        ];
      }

      test('is held where the page would refuse it, said by the standing '
          'notice, and the take plays what was heard', () {
        rig();
        expect(
          repo.fxGrowthNs({_lane(0): edited()}),
          greaterThan(repo.fxRoomNs),
          reason: 'the page would refuse this edit',
        );
        expect(
          repo.setLaneEffectParam(
            channel: 0,
            lane: 0,
            index: 0,
            param: 0,
            value: 0.1,
          ),
          EngineResult.ok,
        );
        expect(repo.fxChainHeld(_lane(0)), isTrue);
        expect(repo.state.fxHeld, contains(_lane(0)));
        expect(repo.state.fxHoldNotice, contains(_lane(0)));
        expect(engine.laneSources[(0, 0)], LaneSource.heard);
        expect(repo.fxRoomNs, greaterThanOrEqualTo(0));
      });

      test('runs where the page would admit it, workers included', () {
        engine.fxWorkersRunning = 2;
        repo
          ..stopEngine()
          ..startEngine(const EngineConfig(sampleRate: 96000))
          ..setMonitorEffects(input: 0, effects: _rack())
          ..record();
        expect(
          repo.fxGrowthNs({_lane(0): edited()}),
          lessThanOrEqualTo(repo.fxRoomNs),
          reason: 'the page would admit this edit',
        );
        repo.setLaneEffectParam(
          channel: 0,
          lane: 0,
          index: 0,
          param: 0,
          value: 0.1,
        );
        expect(repo.fxChainHeld(_lane(0)), isFalse);
        expect(repo.state.fxHoldNotice, isEmpty);
        expect(engine.laneSources[(0, 0)], LaneSource.clean);
      });
    });

    group("an input chain's Post entries (#1741)", () {
      final reverb = BuiltInEffect(
        type: TrackEffectType.reverb,
        placement: FxPlacement.pre,
      );
      final delay = BuiltInEffect(type: TrackEffectType.delay);

      test('a take records the Pre run heard, and its lane runs and is '
          'charged for the Post entries', () {
        repo.setMonitorEffects(input: 0, effects: [reverb, delay]);
        final input = repo.fxCostNs;
        repo.record();
        expect(engine.lastRecordImage!.heardLanes, {0});
        final lane = repo.laneEffects(0, 0);
        expect(lane.map((fx) => fx.placement), [
          FxPlacement.pre,
          FxPlacement.post,
        ]);
        expect(engine.recipes[(le.FxOwner.lane, 0, 0)]!.preCount, 1);
        expect(engine.recipes[(le.FxOwner.monitor, 0, 0)]!.preCount, 1);
        expect(engine.laneSources[(0, 0)], LaneSource.heard);
        expect(repo.fxCostNs - input, fxChainCostNs([delay]));
      });

      test('an edit of a Post entry is no re-amp; one of the Pre run is', () {
        repo
          ..setMonitorEffects(input: 0, effects: [reverb, delay])
          ..record();
        final lane = repo.laneEffects(0, 0);
        repo.setLaneEffects(
          channel: 0,
          lane: 0,
          effects: [
            lane[0],
            (lane[1] as BuiltInEffect).copyWith(params: const [.1, .1, .1]),
          ],
        );
        expect(engine.laneSources[(0, 0)], LaneSource.heard);
        repo.setLaneEffects(
          channel: 0,
          lane: 0,
          effects: [
            (lane[0] as BuiltInEffect).copyWith(params: const [.1, .1, .1]),
            lane[1],
          ],
        );
        expect(engine.laneSources[(0, 0)], LaneSource.clean);
      });

      test(
        'Post entries that do not fit are recorded into the take: they '
        'land at Pre, nothing on the lane is held, and its track says so',
        () async {
          final printed = <int>[];
          final sub = repo.fxTakePrinted.listen(printed.add);
          addTearDown(sub.cancel);
          final post = [
            for (final fx in _rack())
              (fx as BuiltInEffect).copyWith(placement: FxPlacement.post),
          ];
          repo
            ..setMonitorEffects(input: 1, effects: _rack())
            ..setMonitorEffects(input: 0, effects: [reverb, ...post]);
          final before = repo.fxCostNs;
          repo.record();
          expect(engine.lastRecordImage!.heardLanes, {0});
          final lane = repo.laneEffects(0, 0);
          expect(lane, hasLength(10));
          expect(lane.every((fx) => fx.placement == FxPlacement.pre), isTrue);
          // The image is the whole chain's: the lane carries no Post entry,
          // which is what tells the engine to record past the Pre run.
          final recipe = engine.recipes[(le.FxOwner.lane, 0, 0)]!;
          expect(recipe.preCount, recipe.slots.length);
          expect(repo.fxChainHeld(_lane(0)), isFalse);
          expect(repo.state.fxHoldNotice, isEmpty);
          expect(engine.laneSources[(0, 0)], LaneSource.heard);
          expect(repo.fxCostNs, before);
          await pumpEventQueue();
          expect(printed, [0]);
        },
      );

      test('an input chain that is all Post and does not fit is recorded '
          'into the take, so the take is heard, not dry', () async {
        final printed = <int>[];
        final sub = repo.fxTakePrinted.listen(printed.add);
        addTearDown(sub.cancel);
        final post = [
          for (final fx in _rack())
            (fx as BuiltInEffect).copyWith(placement: FxPlacement.post),
        ];
        repo
          ..setMonitorEffects(input: 1, effects: _rack())
          ..setMonitorEffects(input: 0, effects: post);
        final before = repo.fxCostNs;
        repo.record();
        expect(engine.lastRecordImage!.heardLanes, {0});
        expect(
          repo.laneEffects(0, 0).map((fx) => fx.placement),
          everyElement(FxPlacement.pre),
        );
        expect(repo.state.fxHeld, isEmpty);
        expect(engine.laneSources[(0, 0)], LaneSource.heard);
        expect(repo.fxCostNs, before);
        await pumpEventQueue();
        expect(printed, [0]);
      });

      test(
        'Post entries that fit still run live, and nothing is said',
        () async {
          final printed = <int>[];
          final sub = repo.fxTakePrinted.listen(printed.add);
          addTearDown(sub.cancel);
          repo
            ..setMonitorEffects(input: 0, effects: [reverb, delay])
            ..record();
          expect(repo.laneEffects(0, 0).last.placement, FxPlacement.post);
          expect(engine.recipes[(le.FxOwner.lane, 0, 0)]!.preCount, 1);
          await pumpEventQueue();
          expect(printed, isEmpty);
        },
      );

      test("takes pressed together weigh each other's Post entries", () {
        final post = [
          for (final fx in _rack())
            (fx as BuiltInEffect).copyWith(placement: FxPlacement.post),
        ];
        repo
          ..setMonitorEffects(input: 0, effects: post)
          ..setLaneInput(channel: 1, lane: 0, inputChannel: 0)
          ..record()
          ..record(channel: 1);
        // The first take's Post rack fits beside the input's; the second's,
        // pressed before the first landed, does not, and is recorded in.
        expect(engine.recipes[(le.FxOwner.lane, 0, 0)]!.preCount, 0);
        expect(engine.lastRecordImage!.heardLanes, {0});
        expect(engine.recipes[(le.FxOwner.lane, 1, 0)]!.preCount, 9);
      });

      test('a take waiting for its start counts its Post entries in every '
          'weighing, and says it printed only once it lands', () async {
        final printed = <int>[];
        final sub = repo.fxTakePrinted.listen(printed.add);
        addTearDown(sub.cancel);
        final post = [
          for (final fx in _rack())
            (fx as BuiltInEffect).copyWith(placement: FxPlacement.post),
        ];
        // Both takes wait for their start: the engine has published
        // neither image, and its commands have not settled.
        engine.publishRecordImages = false;
        repo
          ..setLaneInput(channel: 1, lane: 0, inputChannel: 0)
          ..setMonitorEffects(input: 0, effects: [reverb, ...post]);
        engine.commandsAreSettled = false;
        expect(repo.record(), EngineResult.ok);
        // Its Post rack fits and runs live once it lands. Until then the
        // lane still has its old chain, but the room is the take's: a rack
        // added now does not fit.
        expect(repo.fxGrowthNs({_input(1): _rack()}), greaterThan(0));
        expect(repo.fxRoomNs, lessThan(fxChainCostNs(_rack())));
        await pumpEventQueue();
        expect(printed, isEmpty);
        // A second take, waiting too, has no room left: it records its Post
        // rack in, and says so once its image lands.
        expect(repo.record(channel: 1), EngineResult.ok);
        expect(engine.lastRecordImage!.laneFx[0]!.preCount, 10);
        await pumpEventQueue();
        expect(printed, isEmpty);
        engine
          ..commandsAreSettled = true
          ..publishImage(1);
        // The take lands on the next projection: any write.
        repo.setVolume(.5, channel: 5);
        expect(repo.laneEffects(1, 0), hasLength(10));
        await pumpEventQueue();
        expect(printed, [1]);
      });

      for (final (trigger, preCount, what) in [
        (1, 0, 'does not count the take it replaces'),
        (0, 9, 'counts a take waiting for the bar'),
      ]) {
        test('a press that waits for a sound $what', () {
          final post = [
            for (final fx in _rack())
              (fx as BuiltInEffect).copyWith(placement: FxPlacement.post),
          ];
          engine
            ..publishRecordImages = false
            ..nextSnapshot = _twoEmpty();
          repo
            ..setRecordStartSettings(
              countInBars: 0,
              soundStart: true,
              editKind: RecordStartEditKind.sound,
            )
            ..setLaneInput(channel: 1, lane: 0, inputChannel: 0)
            ..setMonitorEffects(input: 0, effects: post);
          expect(repo.record(), EngineResult.ok);
          engine.nextSnapshot = _twoEmpty(trigger: trigger);
          // The rack fits beside the input's once, not twice.
          expect(repo.record(channel: 1), EngineResult.ok);
          expect(engine.lastRecordImage!.laneFx[0]!.preCount, preCount);
        });
      }

      test('an overdub that ends the wait for a sound frees the room its take '
          'held', () {
        final post = [
          for (final fx in _rack())
            (fx as BuiltInEffect).copyWith(placement: FxPlacement.post),
        ];
        engine
          ..publishRecordImages = false
          ..nextSnapshot = _twoEmpty(second: le.TrackState.playing);
        repo
          ..setRecordStartSettings(
            countInBars: 0,
            soundStart: true,
            editKind: RecordStartEditKind.sound,
          )
          ..setMonitorEffects(input: 0, effects: post);
        final room = repo.fxRoomNs;
        expect(repo.record(), EngineResult.ok);
        engine.nextSnapshot = _twoEmpty(
          trigger: 1,
          second: le.TrackState.playing,
        );
        expect(repo.fxRoomNs, lessThan(room));
        expect(repo.record(channel: 1), EngineResult.ok);
        // The engine dropped the wait at the press; the next read says so.
        engine
          ..pendingImages.remove(0)
          ..nextSnapshot = _twoEmpty(second: le.TrackState.overdubbing);
        repo.setVolume(.5, channel: 1);
        expect(repo.fxRoomNs, room);
      });

      test("R2 never holds a heard take's Post entries", () {
        final post = [
          for (final fx in _rack())
            (fx as BuiltInEffect).copyWith(placement: FxPlacement.post),
        ];
        repo
          ..setMonitorEffects(input: 0, effects: [reverb, ...post])
          ..record();
        // Two racks fit: the take's Post rack runs live.
        expect(repo.laneEffects(0, 0).last.placement, FxPlacement.post);
        // The boot restore lands a third: the rig is over budget. Holding
        // the take would make room, but it plays its Post rack; the input
        // is held instead.
        repo.setMonitorEffects(input: 1, effects: _rack());
        expect(repo.fxChainHeld(_lane(0)), isFalse);
        expect(repo.state.fxHeld, {_input(1)});
        expect(engine.laneSources[(0, 0)], LaneSource.heard);
      });

      test('an overdub over a take recorded dry, through an input that is '
          'all Post, records it into an image', () {
        engine.nextSnapshot = _playing;
        repo
          ..setMonitorEffects(input: 0, effects: [delay])
          ..record();
        expect(engine.calls, contains('heardAttach'));
        expect(engine.heardLanes, {(0, 0)});
      });

      test('an input chain that is all Post records clean, its effects live '
          'on the lane', () {
        repo
          ..setMonitorEffects(input: 0, effects: [delay])
          ..record();
        expect(engine.lastRecordImage!.heardLanes, isEmpty);
        expect(repo.laneEffects(0, 0).single.placement, FxPlacement.post);
      });
    });

    test("switching a take's chain off plays it clean and dry", () {
      repo
        ..setMonitorEffects(input: 0, effects: _rack())
        ..record()
        ..setLaneChainEnabled(channel: 0, lane: 0, enabled: false);
      expect(engine.laneSources[(0, 0)], LaneSource.clean);
      repo.setLaneChainEnabled(channel: 0, lane: 0, enabled: true);
      expect(engine.laneSources[(0, 0)], LaneSource.heard);
    });

    test('a re-amped take whose chain the rig cannot run falls back to what '
        'was heard, never to dry', () {
      repo
        ..setMonitorEffects(input: 0, effects: _rack())
        ..record();
      repo.setLaneEffects(
        channel: 0,
        lane: 0,
        effects: repo.laneEffects(0, 0).sublist(1),
      );
      expect(engine.laneSources[(0, 0)], LaneSource.clean);
      // Two more input racks put the rig over: the re-amped lane, the newest
      // stage, is held (with one more, the lane's rack without its Dual
      // Octaver still fits beside them, #1755).
      repo
        ..setMonitorEffects(input: 1, effects: _rack())
        ..setMonitorEffects(input: 2, effects: _rack());
      expect(repo.fxChainHeld(_lane(0)), isTrue);
      expect(engine.laneSources[(0, 0)], LaneSource.heard);
    });

    test('a take the engine could not give an image plays its chain live, '
        'weighed as a rig is', () {
      engine.refuseHeardImages = true;
      repo
        ..setMonitorEffects(input: 0, effects: _rack())
        ..setMonitorEffects(input: 1, effects: _rack())
        ..record();
      expect(repo.laneEffects(0, 0), hasLength(9));
      expect(repo.fxChainHeld(_lane(0)), isTrue);
      expect(repo.fxRoomNs, greaterThanOrEqualTo(0));
    });

    test("an input chain that is off because it didn't fit is heard dry, "
        'so a take does not copy it or record it heard', () {
      repo
        ..setMonitorEffects(input: 0, effects: _rack())
        ..setMonitorEffects(input: 1, effects: _rack())
        ..setMonitorEffects(input: 2, effects: _rack());
      expect(repo.fxChainHeld(_input(2)), isTrue);
      repo
        ..setLaneInput(channel: 0, lane: 0, inputChannel: 2)
        ..record();
      expect(repo.laneEffects(0, 0), isEmpty);
      expect(engine.lastRecordImage!.heardLanes, isEmpty);
    });

    test('a dry input records clean only', () {
      repo.record();
      expect(repo.laneEffects(0, 0), isEmpty);
      expect(engine.lastRecordImage!.heardLanes, isEmpty);
      expect(repo.state.fxHeld, isEmpty);
    });

    test('an overdub that could not attach an image yet is refused, not '
        'recorded dry', () {
      engine
        ..nextSnapshot = _playing
        ..heardAttachResult = le.EngineResult.notReady;
      repo.setMonitorEffects(input: 0, effects: _rack());
      engine.calls.clear();
      expect(repo.record(), EngineResult.notReady);
      expect(engine.calls, isNot(contains('record')));
      engine.heardAttachResult = le.EngineResult.ok;
      expect(repo.record(), EngineResult.ok);
      expect(engine.heardLanes, {(0, 0)});
    });

    test('an overdub with no memory for its image is refused, not recorded '
        'dry', () async {
      engine
        ..nextSnapshot = _playing
        ..heardAttachResult = le.EngineResult.capacity;
      final full = <int>[];
      final reported = repo.memoryRefusals.listen(full.add);
      addTearDown(reported.cancel);
      repo.setMonitorEffects(input: 0, effects: _rack());
      engine.calls.clear();
      expect(repo.record(), EngineResult.capacity);
      expect(engine.calls, isNot(contains('record')));
      await pumpEventQueue();
      expect(full, [0]);
    });

    test('an overdub over a dry take with no chain of its own records '
        "through the input's effects; one over a take with its own chain "
        'does not', () {
      engine.nextSnapshot = _playing;
      repo
        ..setMonitorEffects(input: 0, effects: _rack())
        ..record();
      expect(engine.calls, contains('heardAttach'));
      expect(engine.heardLanes, {(0, 0)});
      expect(engine.laneSources[(0, 0)], LaneSource.heard);
      // Its take was heard with no chain on the lane: one added re-amps it.
      repo.setLaneEffects(channel: 0, lane: 0, effects: [_rack().first]);
      expect(engine.laneSources[(0, 0)], LaneSource.clean);
      expect(repo.lanePrintedWhenEdited(0, 0), isEmpty);

      engine.calls.clear();
      repo.setLaneEffects(channel: 1, lane: 0, effects: _rack());
      engine.calls.clear();
      repo.record(channel: 1);
      expect(engine.calls, isNot(contains('heardAttach')));
    });
  });

  group('R2: a rig that comes up over budget', () {
    test('holds the newest stage first, names what was on, and saves '
        'nothing', () {
      // The boot restore lands chain by chain on a running engine: a lane's,
      // then two inputs'. The third rack holds the lane, not the input.
      repo
        ..setLaneEffects(channel: 2, lane: 0, effects: _rack())
        ..setMonitorEffects(input: 0, effects: _rack())
        ..setMonitorEffects(input: 1, effects: _rack());
      expect(repo.fxChainHeld(_lane(2)), isTrue);
      expect(repo.fxChainHeld(_input(0)), isFalse);
      expect(repo.fxChainHeld(_input(1)), isFalse);
      // The live lane is switched off on the engine before the input's
      // recipe goes out; that recipe is on.
      expect(engine.laneFxChainEnabled[(2, 0)], isFalse);
      expect(engine.recipes[(le.FxOwner.monitor, 1, 0)]!.enabled, isTrue);
      expect(repo.state.fxHoldNotice, [_lane(2)]);
      expect(repo.allLaneChains()[(2, 0)]!.chainEnabled, isTrue);
      expect(repo.allLaneChains()[(2, 0)]!.entries, hasLength(9));
      // A fourth: the inputs are next, the highest first.
      repo.setMonitorEffects(input: 3, effects: _rack());
      expect(repo.fxChainHeld(_input(3)), isTrue);
      expect(engine.recipes[(le.FxOwner.monitor, 3, 0)]!.enabled, isFalse);
      expect(repo.state.fxHoldNotice, [_lane(2), _input(3)]);
      expect(repo.monitorChainEnabled(3), isTrue);
      expect(repo.fxRoomNs, greaterThanOrEqualTo(0));
    });

    test('a chain the player had off is held without a notice', () {
      // A control can switch it on, so it is charged though off (#1723).
      repo
        ..setFxReach([
          FxControlReach(whenOn: {FxSwitchKey.chain(_lane(2))}),
        ])
        // Off from the start: switched off just now, its reverb and Mode
        // delay would still be draining (#1733).
        ..setLaneEffects(
          channel: 2,
          lane: 0,
          effects: _rack(),
          chainEnabled: false,
        )
        ..setMonitorEffects(input: 0, effects: _rack())
        ..setMonitorEffects(input: 1, effects: _rack());
      expect(repo.fxChainHeld(_lane(2)), isTrue);
      expect(repo.state.fxHoldNotice, isEmpty);
    });

    test('emptying a held chain drops its hold, and a new chain there is '
        'weighed afresh', () {
      repo
        ..setMonitorEffects(input: 0, effects: _rack())
        ..setMonitorEffects(input: 1, effects: _rack())
        ..setMonitorEffects(input: 2, effects: _rack())
        ..setMonitorEffects(input: 2, effects: const []);
      expect(repo.state.fxHeld, isEmpty);
      expect(repo.state.fxHoldNotice, isEmpty);
      repo
        ..setMonitorEffects(input: 1, effects: const [])
        ..setMonitorEffects(input: 2, effects: _rack());
      expect(repo.fxChainHeld(_input(2)), isFalse);
    });

    test('a take never joins the standing notice', () {
      repo
        ..setMonitorEffects(input: 0, effects: _rack())
        ..setMonitorEffects(input: 1, effects: _rack())
        ..setMonitorEffects(input: 2, effects: _rack())
        ..record();
      expect(repo.fxChainHeld(_lane(0)), isFalse);
      expect(repo.state.fxHoldNotice, [_input(2)]);
    });

    test('a chain the player has off goes first: holding it changes no '
        'sound', () {
      repo
        ..setFxReach([
          FxControlReach(whenOn: {FxSwitchKey.chain(_input(3))}),
        ])
        ..setMonitorEffects(input: 3, effects: _rack(), chainEnabled: false)
        ..setLaneEffects(channel: 2, lane: 0, effects: _rack())
        ..setMonitorEffects(input: 0, effects: _rack());
      expect(repo.fxChainHeld(_input(3)), isTrue);
      expect(repo.fxChainHeld(_lane(2)), isFalse);
      expect(repo.state.fxHoldNotice, isEmpty);
    });

    test('a chain the player has off that no control reaches charges '
        'nothing, so nothing is held (#1723)', () {
      repo
        ..setMonitorEffects(input: 3, effects: _rack(), chainEnabled: false)
        ..setLaneEffects(channel: 2, lane: 0, effects: _rack())
        ..setMonitorEffects(input: 0, effects: _rack());
      expect(repo.state.fxHeld, isEmpty);
      // A binding that reaches it comes in over budget, as a session's
      // bindings can: it is admitted as a restore is.
      repo.setFxReach([
        FxControlReach(whenOn: {FxSwitchKey.chain(_input(3))}),
      ]);
      expect(repo.fxChainHeld(_input(3)), isTrue);
      expect(repo.fxRoomNs, greaterThanOrEqualTo(0));
      // The binding gone, the hold goes with it.
      repo.setFxReach(const []);
      expect(repo.state.fxHeld, isEmpty);
    });

    test('a chain the player has off that no control reaches is never held: '
        'holding it frees nothing (#1723)', () {
      repo
        ..setMonitorEffects(input: 3, effects: _rack(), chainEnabled: false)
        ..setMonitorEffects(input: 0, effects: _rack())
        ..setMonitorEffects(input: 1, effects: _rack())
        ..setMonitorEffects(input: 2, effects: _rack());
      expect(repo.fxChainHeld(_input(3)), isFalse);
      expect(repo.fxChainHeld(_input(2)), isTrue);
    });

    test('dismissing the notice keeps the chains off', () {
      repo
        ..setMonitorEffects(input: 0, effects: _rack())
        ..setMonitorEffects(input: 1, effects: _rack())
        ..setMonitorEffects(input: 2, effects: _rack())
        ..dismissFxHoldNotice();
      expect(repo.state.fxHoldNotice, isEmpty);
      expect(repo.fxChainHeld(_input(2)), isTrue);
    });

    test('the notice stands until every chain it names is back on', () {
      repo
        ..setMonitorEffects(input: 0, effects: _rack())
        ..setMonitorEffects(input: 1, effects: _rack())
        ..setMonitorEffects(input: 2, effects: _rack())
        ..setMonitorEffects(input: 0, effects: const []);
      expect(repo.state.fxHoldNotice, [_input(2)]);
      expect(
        repo.setMonitorChainEnabled(input: 2, enabled: true),
        EngineResult.ok,
      );
      expect(repo.state.fxHoldNotice, isEmpty);
      expect(repo.state.fxHeld, isEmpty);
    });

    test('without its workers a rig is held; with them back, everything is '
        'on as saved', () {
      // Three racks on the inputs fit two workers (the per-core rule).
      engine.fxWorkersRunning = 2;
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig(sampleRate: 96000));
      for (var input = 0; input < 3; input++) {
        repo.setMonitorEffects(input: input, effects: _rack());
      }
      expect(repo.state.fxHeld, isEmpty);
      // The workers do not start: the same rig comes up held.
      engine.fxWorkersRunning = 0;
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig(sampleRate: 96000));
      expect(repo.state.fxHeld, {_input(2)});
      expect(repo.state.fxHoldNotice, [_input(2)]);
      expect(repo.monitorChainEnabled(2), isTrue);
      // They are back: nothing is held.
      engine.fxWorkersRunning = 2;
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig(sampleRate: 96000));
      expect(repo.state.fxHeld, isEmpty);
      expect(repo.state.fxHoldNotice, isEmpty);
    });
  });

  test('an edit that adds processing to a held chain changes no load', () {
    repo
      ..setMonitorEffects(input: 0, effects: _rack())
      ..setMonitorEffects(input: 1, effects: _rack())
      ..setMonitorEffects(input: 2, effects: _rack());
    expect(
      repo.fxGrowthNs({
        _input(2): [..._rack(), ..._rack()],
      }),
      0,
    );
  });
}
