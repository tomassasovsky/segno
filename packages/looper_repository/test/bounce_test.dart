import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart'
    show BounceGroup, EngineSnapshot, LaneSnapshot, TrackSnapshot;
import 'package:segno_engine/segno_engine.dart'
    as le
    show
        EngineResult,
        LatencyState,
        RenderJobState,
        RenderJobStatus,
        TrackState;

import 'helpers/fake_audio_engine.dart';

/// Eight tracks, those in [playing] holding a take, those in [muted] muted.
EngineSnapshot _rig(Set<int> playing, {Set<int> muted = const {}}) =>
    EngineSnapshot(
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
            state: playing.contains(i)
                ? le.TrackState.playing
                : le.TrackState.empty,
            volume: 1,
            muted: muted.contains(i),
            lengthFrames: playing.contains(i) ? 48000 : 0,
            undoDepth: 0,
            rms: 0,
            peak: 0,
            lanes: [
              LaneSnapshot(
                inputChannel: 0,
                outputMask: 3,
                volume: 1,
                muted: muted.contains(i),
                lengthFrames: 0,
                rms: 0,
                peak: 0,
              ),
            ],
          ),
      ],
    );

/// A Bounce's transaction in the repository (#1202, Part 5): what it sends,
/// what it remembers when the engine answers, and what it holds until then.
void main() {
  const render = SelectedRender(sources: {0, 1}, tails: RenderTailRule.cut);
  final drive = BuiltInEffect(type: TrackEffectType.drive);

  late FakeAudioEngine engine;
  late StreamController<void> ticker;
  late LooperRepository repo;

  setUp(() {
    engine = FakeAudioEngine()..nextSnapshot = _rig({0, 1});
    ticker = StreamController<void>.broadcast(sync: true);
    repo = LooperRepository(
      engine: engine,
      ticker: ticker.stream,
      renderPollInterval: const Duration(milliseconds: 1),
    )..startEngine(const EngineConfig());
  });

  tearDown(() async {
    engine.answerWithheld();
    await repo.dispose();
    await ticker.close();
  });

  Future<BounceOutcome> bounce({int to = 2, bool keep = false}) =>
      repo.bounce(render, destination: to, keepSources: keep).run!.outcome;

  /// Starts one and returns once the engine holds its request unanswered.
  Future<({Future<BounceOutcome> outcome})> parked() async {
    engine.withholdReceipts = true;
    final outcome = bounce();
    while (engine.bounces.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    return (outcome: outcome);
  }

  test('sends the rendered job with a stereo pair at unity', () async {
    repo
      ..setVolume(0.5, channel: 2)
      ..setLaneInput(channel: 2, lane: 0, inputChannel: 1);
    await repo.settleMixSettings();

    expect(await bounce(), const BounceOutcome(result: EngineResult.ok));

    final sent = engine.bounces.single;
    expect(sent.job, 1);
    expect(sent.destination, 2);
    expect(sent.keepSources, isFalse);
    expect(sent.topology!.laneCounts, {2: 2});
    expect(sent.topology!.trackLevels, {2: 1});
    expect(sent.topology!.laneInputs, {(2, 0): 1, (2, 1): 1});
    expect(sent.topology!.images[(2, 0)]!.pan, -1);
    expect(sent.topology!.images[(2, 1)]!.pan, 1);
    expect(engine.renderRequests.last.mixFx, isFalse);
  });

  test('never renders All tracks effects', () async {
    await repo
        .bounce(render.copyWith(mixFx: true), destination: 2, keepSources: true)
        .run!
        .outcome;
    expect(engine.renderRequests.last.mixFx, isFalse);
  });

  test('remembers the destination as the engine has it', () async {
    final lanes = <(int, int)>[];
    final tracks = <int>[];
    repo
      ..setVolume(0.5, channel: 2)
      ..setLaneEffects(effects: [drive], channel: 2, lane: 0)
      ..setTrackEffects(effects: [drive], channel: 2)
      ..onLaneChainChanged = ((channel, lane) => lanes.add((channel, lane)))
      ..onTrackChainChanged = tracks.add;
    await repo.settleMixSettings();
    await repo.settleFxRecipes();

    expect((await bounce()).landed, isTrue);

    expect(repo.laneCount(2), 2);
    expect(repo.mixSettingsSnapshot.trackLevels[2] ?? 1, 1);
    expect(repo.laneEffects(2, 0), isEmpty);
    expect(repo.trackEffects(2), isEmpty);
    expect(lanes, contains((2, 0)));
    expect(tracks, [2]);
  });

  test('Undo puts the destination back as it was, and Redo repeats', () async {
    repo
      ..setVolume(0.5, channel: 2)
      ..setLaneEffects(effects: [drive], channel: 2, lane: 0);
    await repo.settleMixSettings();
    await repo.settleFxRecipes();
    await bounce();
    const group = BounceGroup(destination: 2, sources: {0, 1}, whole: true);
    for (final track in [0, 1, 2]) {
      engine.bounceGroups[(track, redo: false)] = group;
    }

    expect(await repo.undoBounce(channel: 2), EngineResult.ok);
    final undo = engine.bounceRecoveries.single;
    expect(undo.redo, isFalse);
    expect(undo.topology!.trackLevels, {2: 0.5});
    expect(undo.laneFx.first.slots, hasLength(1));
    // The lane the Redo still needs plays and records nothing.
    expect(undo.topology!.laneInputs[(2, 1)], -1);
    expect(undo.topology!.laneOutputs[(2, 1)], 0);
    expect(repo.mixSettingsSnapshot.trackLevels[2], 0.5);
    expect(repo.laneEffects(2, 0), hasLength(1));

    engine.bounceGroups
      ..clear()
      ..[(2, redo: true)] = group;
    expect(await repo.redoBounce(channel: 2), EngineResult.ok);
    expect(engine.bounceRecoveries.last.topology!.trackLevels, {2: 1});
    expect(engine.bounceRecoveries.last.laneFx.first.slots, isEmpty);
    expect(repo.laneEffects(2, 0), isEmpty);
  });

  test('Undo on a cleared source undoes the whole Bounce', () async {
    await bounce();
    engine.bounceGroups[(0, redo: false)] = const BounceGroup(
      destination: 2,
      sources: {0, 1},
      whole: true,
    );
    expect(repo.undo(), EngineResult.ok);
    await pumpEventQueue();
    expect(engine.bounceRecoveries.single.destination, 2);
  });

  test('Undo says a newer edit comes first and sends nothing', () async {
    final refusals = <RecoveryRefusal>[];
    final sub = repo.recoveryRefusals.listen(refusals.add);
    addTearDown(sub.cancel);
    engine.bounceGroups[(2, redo: false)] = const BounceGroup(
      destination: 2,
      sources: {0},
      whole: false,
    );
    expect(repo.undo(channel: 2), EngineResult.tracksChanged);
    await pumpEventQueue();
    expect(engine.bounceRecoveries, isEmpty);
    expect(refusals.single.result, EngineResult.tracksChanged);
  });

  test('the newest Bounce blocks the ones before it', () async {
    final refusals = <RecoveryRefusal>[];
    final sub = repo.recoveryRefusals.listen(refusals.add);
    addTearDown(sub.cancel);
    BounceGroup group(int to) =>
        BounceGroup(destination: to, sources: const {}, whole: true);
    await bounce(keep: true);
    await bounce(to: 3, keep: true);
    engine.bounceGroups[(2, redo: false)] = group(2);
    // An overdub sits on the newest one.
    expect(repo.latestBounce(redo: false)!.bounce.destination, 3);
    expect(repo.latestBounce(redo: false)!.ready, isFalse);
    expect(await repo.undoBounce(channel: 3), EngineResult.tracksChanged);
    await pumpEventQueue();
    expect(refusals, hasLength(1));

    final newest = repo.latestBounce(redo: false)!.bounce;
    expect(repo.bounceInPlace(newest), isTrue);
    engine.bounceGroups[(3, redo: false)] = group(3);
    expect(await repo.undoBounce(channel: 3), EngineResult.ok);
    expect(repo.latestBounce(redo: false)!.bounce.destination, 2);
    engine.bounceGroups[(3, redo: true)] = group(3);
    expect(repo.latestBounce(redo: true)!.bounce.destination, 3);
    expect(repo.bounceInPlace(newest), isFalse);
    // A newer edit ended the Redo.
    engine.bounceGroups.remove((3, redo: true));
    expect(repo.latestBounce(redo: true), isNull);
  });

  test('a new recording on its track forgets the Bounce', () async {
    final sub = repo.looperState.listen((_) {});
    addTearDown(sub.cancel);
    await bounce(keep: true);
    ticker.add(null); // The track reads empty, as after a Clear.
    expect(repo.latestBounce(redo: false), isNotNull);
    expect(repo.holdsBounce, isTrue);
    engine.nextSnapshot = _rig({0, 1, 2});
    ticker.add(null);
    expect(repo.latestBounce(redo: false), isNull);
    expect(repo.holdsBounce, isFalse);
  });

  test('a result longer than a track can be is refused at once', () {
    repo.measureBounce(render);
    expect(engine.renderRequests.last.maxFrames, 60 * 48000);
    repo.bounce(render, destination: 2, keepSources: true).run!.cancel();
    expect(engine.renderRequests.last.maxFrames, 60 * 48000);
  });

  test('a refused Bounce changes nothing', () async {
    repo
      ..setVolume(0.5, channel: 2)
      ..setLaneEffects(effects: [drive], channel: 2, lane: 0);
    await repo.settleMixSettings();
    await repo.settleFxRecipes();
    for (final (admission, answer) in [
      (le.EngineResult.tracksChanged, le.EngineResult.ok),
      (le.EngineResult.ok, le.EngineResult.notReady),
    ]) {
      engine
        ..bounceAdmission = admission
        ..bounceResult = answer;
      expect((await bounce()).landed, isFalse);
      expect(repo.mixSettingsSnapshot.trackLevels[2], 0.5);
      expect(repo.laneEffects(2, 0), hasLength(1));
      expect(repo.laneCount(2), 1);
      expect(repo.bounceRevision, 0);
    }
    // Nothing is held afterwards.
    expect(repo.setVolume(0.6, channel: 2), EngineResult.ok);
  });

  test('cancelling before it is sent changes nothing', () async {
    engine.renderStatuses = const [
      le.RenderJobStatus(state: le.RenderJobState.rendering, permille: 10),
    ];
    final run = repo.bounce(render, destination: 2, keepSources: false).run!
      ..cancel();
    engine.renderStatuses = const [
      le.RenderJobStatus(state: le.RenderJobState.done, permille: 1000),
    ];
    expect((await run.outcome).cancelled, isTrue);
    expect(engine.bounces, isEmpty);
  });

  test('cancelling while it waits in the engine takes it back', () async {
    engine.withholdReceipts = true;
    final run = repo.bounce(render, destination: 2, keepSources: false).run!;
    while (engine.bounces.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    run.cancel();
    expect(engine.withdrawals, [2]);
    engine.answerWithheld();
    expect((await run.outcome).cancelled, isTrue);
    expect(repo.laneCount(2), 1);
    expect(repo.bounceRevision, 0);
    // One that has ended leaves the next one alone.
    engine.withholdReceipts = false;
    run.cancel();
    expect(engine.withdrawals, [2]);
  });

  test('a Record press while it goes in is refused, not retried', () async {
    final refusals = <int>[];
    final sub = repo.recordRefusals.listen(refusals.add);
    addTearDown(sub.cancel);
    final (:outcome) = await parked();

    expect(repo.record(), EngineResult.notReady);
    expect(repo.recordRetryPending(0), isFalse);

    engine
      ..calls.clear()
      ..nextSnapshot = _rig({2})
      ..answerWithheld();
    expect((await outcome).landed, isTrue);
    for (var i = 0; i < 6; i++) {
      ticker.add(null);
      await pumpEventQueue();
    }
    expect(engine.calls.where((c) => c.startsWith('record')), isEmpty);
    expect(refusals, [0]);
    expect(repo.bounceRevision, 2);
  });

  test('its tracks take no edit while it goes in', () async {
    final (:outcome) = await parked();
    expect(repo.undo(), EngineResult.notReady);
    expect(repo.redo(), EngineResult.notReady);
    expect(repo.peel(), EngineResult.notReady);
    expect(repo.setVolume(0.5, channel: 2), EngineResult.notReady);
    expect(
      repo.setLaneEffects(effects: [drive], channel: 2, lane: 0),
      EngineResult.notReady,
    );
    engine.answerWithheld();
    expect((await outcome).landed, isTrue);
    expect(repo.setVolume(0.5, channel: 2), EngineResult.ok);
  });

  test('a mix edit elsewhere goes in at once and leaves its rows', () async {
    repo.setVolume(0.5, channel: 2);
    await repo.settleMixSettings();
    final (:outcome) = await parked();
    engine
      ..publishMixCommands = false
      ..commandsAreSettled = false;
    // Sent just before the Bounce lands, confirmed just after.
    expect(repo.setVolume(0.25, channel: 4), EngineResult.ok);
    expect(engine.calls.last, 'setMix');
    engine.answerWithheld();
    expect((await outcome).landed, isTrue);
    engine
      ..publishMixCommands = true
      ..publishMix()
      ..commandsAreSettled = true;
    expect(await repo.settleMixSettings(), EngineResult.ok);
    final mix = repo.mixSettingsSnapshot;
    expect(mix.trackLevels[4], 0.25);
    expect(mix.trackLevels[2] ?? 1, 1);
    expect(mix.laneCounts[2], 2);
  });

  test('a mute on one of its tracks goes first', () async {
    final (:outcome) = await parked();
    // Nothing to change: the Bounce goes on.
    expect(
      repo.setLaneMute(muted: false, channel: 0, lane: 0),
      EngineResult.ok,
    );
    expect(engine.withdrawals, isEmpty);
    expect(repo.setLaneMute(muted: true, channel: 0, lane: 0), EngineResult.ok);
    expect(engine.withdrawals, [0]);
    expect(repo.laneMuted(0, 0), isTrue);
    engine.answerWithheld();
    expect((await outcome).result, EngineResult.tracksChanged);
    expect(repo.laneMuted(0, 0), isTrue);
    expect(repo.laneCount(2), 1);
    expect(repo.bounceRevision, 0);
  });

  test("Stop's mute under it comes back from its Undo as an ordinary one, as "
      'the engine has it', () async {
    engine.nextSnapshot = _rig({0, 1, 2}, muted: {2});
    expect(repo.setMute(muted: true, channel: 2, byStop: true).isOk, isTrue);
    Lane lane() => repo.state.tracks[2].lanes.first;
    ticker.add(null);
    expect((await bounce()).landed, isTrue);
    const group = BounceGroup(destination: 2, sources: {0, 1}, whole: true);
    for (final track in [0, 1, 2]) {
      engine.bounceGroups[(track, redo: false)] = group;
    }
    expect(await repo.undoBounce(channel: 2), EngineResult.ok);
    ticker.add(null);
    expect(lane().muted, isTrue);
    expect(lane().mutedByStop, isFalse);
  });

  test("Stop's mute on one of its tracks is still Stop's", () async {
    final (:outcome) = await parked();
    expect(repo.setMute(muted: true, byStop: true), EngineResult.ok);
    engine.answerWithheld();
    expect((await outcome).result, EngineResult.tracksChanged);
    expect(engine.stopMutes, [(0, 0)]);
  });

  test('an input that moves meanwhile leaves its empty destination, heard '
      'through its effects, alone', () async {
    repo.setMonitorThrough(channel: 2, mode: MonitorThrough.armed);
    final (:outcome) = await parked();
    engine.sourceImages.clear();
    expect(
      repo.applyMixSettings(
        repo.mixSettingsSnapshot.copyWith(
          inputSetup: InputSetup(pan: const {0: -0.5}),
        ),
      ),
      EngineResult.ok,
    );
    expect(engine.sourceImages, isEmpty);
    engine.answerWithheld();
    expect((await outcome).landed, isTrue);
  });

  test('a Clear on one of its tracks goes first', () async {
    final (:outcome) = await parked();
    engine.calls.clear();
    expect(repo.clear(), EngineResult.ok);
    expect(engine.withdrawals, [0]);
    expect(engine.calls.where((c) => c.startsWith('clear')), isEmpty);
    engine.answerWithheld();
    expect((await outcome).result, EngineResult.tracksChanged);
    expect(engine.calls.where((c) => c.startsWith('clear')), hasLength(1));
  });

  test('a mute too late to go first applies to the result', () async {
    final (:outcome) = await parked();
    // The engine has applied it; only its answer is still to be read.
    engine.answerWithheld();
    expect(repo.setLaneMute(muted: true, channel: 2, lane: 0), EngineResult.ok);
    expect((await outcome).landed, isTrue);
    expect(repo.laneCount(2), 2);
    expect(repo.laneMuted(2, 0), isTrue);
  });

  test('a mute before it is sent drops it', () async {
    engine
      ..publishMixCommands = false
      ..commandsAreSettled = false;
    repo.setVolume(0.5, channel: 4);
    final outcome = bounce();
    var refused = false;
    // Held as soon as the render is done, behind the edit in flight.
    while (!refused) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
      refused = repo.peel() == EngineResult.notReady;
    }
    expect(repo.setLaneMute(muted: true, channel: 0, lane: 0), EngineResult.ok);
    expect(repo.laneMuted(0, 0), isTrue);
    engine
      ..publishMixCommands = true
      ..publishMix()
      ..commandsAreSettled = true;
    expect((await outcome).result, EngineResult.tracksChanged);
    expect(engine.bounces, isEmpty);
  });

  test('one applied just before the engine stops is remembered', () async {
    final (:outcome) = await parked();
    engine.answerWithheld();
    repo.stopEngine();
    await outcome;
    expect(repo.laneCount(2), 2);
    expect(repo.bounceRevision, 2);
  });

  test('one the engine stopped before applying changes nothing', () async {
    final (:outcome) = await parked();
    repo.stopEngine();
    expect((await outcome).landed, isFalse);
    expect(repo.laneCount(2), 1);
    expect(repo.bounceRevision, 0);
  });

  test('a second Bounce after an Undo keeps its right channel', () async {
    await bounce();
    engine.bounceGroups[(2, redo: false)] = const BounceGroup(
      destination: 2,
      sources: {0, 1},
      whole: true,
    );
    expect(await repo.undoBounce(channel: 2), EngineResult.ok);
    await bounce();
    final topology = engine.bounces.last.topology!;
    expect(topology.laneOutputs, {(2, 0): 3, (2, 1): 3});
    expect(topology.laneInputs, {(2, 0): 0, (2, 1): 0});
  });

  test('says when the mix is another, once per motion', () async {
    var adopted = 0;
    repo.onMixAdopted = (channel) => adopted += channel;
    await bounce();
    expect(adopted, 2);
    engine.bounceResult = le.EngineResult.notReady;
    await bounce();
    expect(adopted, 2);
  });

  test('a press begun before it cannot record over a cleared source', () async {
    final refusals = <int>[];
    final sub = repo.recordRefusals.listen(refusals.add);
    addTearDown(sub.cancel);
    final before = repo.bounceRevision;
    await bounce();
    expect(repo.refuseRecordAfterBounce(0, pressedAt: before), isTrue);
    expect(repo.refuseRecordAfterBounce(4, pressedAt: before), isFalse);
    expect(
      repo.refuseRecordAfterBounce(0, pressedAt: repo.bounceRevision),
      isFalse,
    );
    await pumpEventQueue();
    expect(refusals, [0]);
  });

  test('every refused Undo is reported', () async {
    final refusals = <RecoveryRefusal>[];
    final sub = repo.recoveryRefusals.listen(refusals.add);
    addTearDown(sub.cancel);
    await bounce();
    engine
      ..bounceGroups[(2, redo: false)] = const BounceGroup(
        destination: 2,
        sources: {0, 1},
        whole: true,
      )
      ..bounceAdmission = le.EngineResult.capacity;
    expect(repo.undo(channel: 2), EngineResult.ok);
    await pumpEventQueue();
    expect(refusals.single.result, EngineResult.capacity);
  });

  test('an Undo elsewhere cannot restore a Clear under it', () async {
    repo.setLaneEffects(channel: 2, lane: 0, effects: [drive]);
    await repo.settleFxRecipes();
    engine.undoRestoresClearChannels = {2};
    expect(repo.clear(channel: 2), EngineResult.ok);
    await repo.settleFxRecipes();
    final (:outcome) = await parked();
    expect(repo.undoClearAll(), isNotNull);
    repo.undo(channel: 5);
    expect(engine.undoChannels, isNot(contains(2)));
    engine.answerWithheld();
    expect((await outcome).landed, isTrue);
    await repo.settleFxRecipes();
    expect(repo.laneEffects(2, 0), isEmpty);
    expect(repo.record(channel: 2), EngineResult.ok);
  });

  for (final restoresClear in [true, false]) {
    final undone = restoresClear ? 'that clear' : 'the Bounce';
    test('after a later clear elsewhere, an Undo with restoresClear '
        '$restoresClear takes back $undone', () async {
      await bounce();
      engine
        ..bounceGroups[(2, redo: false)] = const BounceGroup(
          destination: 2,
          sources: {0, 1},
          whole: true,
        )
        ..undoRestoresClearChannels = {5};
      expect(repo.clear(channel: 5), EngineResult.ok);
      await repo.settleFxRecipes();
      expect(
        repo.undo(channel: 2, restoresClear: restoresClear),
        EngineResult.ok,
      );
      await pumpEventQueue();
      expect(engine.undoChannels, restoresClear ? [5] : isEmpty);
      expect(engine.bounceRecoveries, hasLength(restoresClear ? 0 : 1));
    });
  }

  test('a session load does not wait for an engine that is gone', () {
    fakeAsync((clock) {
      engine.withholdReceipts = true;
      BounceOutcome? bounced;
      unawaited(bounce().then((outcome) => bounced = outcome));
      clock.elapse(const Duration(milliseconds: 200));
      expect(engine.bounces, hasLength(1));
      engine.withholdReceipts = false;
      var loaded = false;
      unawaited(
        repo
            .applySession(const SessionRig())
            .whenComplete(() => loaded = true)
            .catchError((Object _) {}),
      );
      clock.elapse(const Duration(seconds: 15));
      expect(loaded, isTrue);
      expect(bounced!.landed, isFalse);
      expect(repo.bounceRevision, 0);
    });
  });
}
