import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:looper_repository/src/engine_contract.dart';
import 'package:looper_repository/src/looper_repository.dart'
    show resolvedPrimaryTrack;
// The audio-config + effect types are domain types here (from the barrel); the
// engine-typed fixtures fed to the fake engine use the `le` prefix.
import 'package:segno_engine/segno_engine.dart'
    hide
        AudioDevice,
        BuiltInEffect,
        CallbackWindowStats,
        ClickMode,
        EngineConfig,
        EngineResult,
        FxChannelInput,
        FxChannelOutput,
        FxChannels,
        FxParamCurve,
        FxParamInfo,
        FxParamUnit,
        FxPlacement,
        FxRack,
        GridDivision,
        HistoryEntry,
        HistoryKind,
        LaneCacheState,
        LatencyState,
        LoopbackInfo,
        LoopbackKind,
        LooperMode,
        LooperModeGate,
        PluginEffect,
        PluginFormat,
        PluginParamInfo,
        PluginRef,
        RecordStartEditKind,
        RecordTiming,
        ReopenOutcome,
        SpeedFactor,
        TempoSource,
        TrackEffect,
        TrackEffectType,
        TrackHistory,
        TrackState,
        encodeTrackEffects,
        fxPreCount,
        kMaxLanes,
        kTrackEffectMax;
import 'package:segno_engine/segno_engine.dart' as le;

import 'helpers/fake_audio_engine.dart';
import 'helpers/one_shot_edits.dart';

final EngineSnapshot _playingSnapshot = _playingAt(24000);

const _nativeEmptySlots = <TrackSnapshot>[
  TrackSnapshot.empty(),
  TrackSnapshot.empty(),
  TrackSnapshot.empty(),
  TrackSnapshot.empty(),
  TrackSnapshot.empty(),
  TrackSnapshot.empty(),
  TrackSnapshot.empty(),
  TrackSnapshot.empty(),
];

/// The fake device has eight native slots even when only a few have content.
/// A shorter raw vector is reserved for the explicit malformed-receipt tests.
List<TrackSnapshot> _nativeSlots(List<TrackSnapshot> tracks) => [
  ...tracks,
  for (var channel = tracks.length; channel < 8; channel++)
    const TrackSnapshot.empty(),
];

/// [n] playing takes of one master loop; [emptyRedoOnly] tracks are empty
/// with one redo step instead, [clearRestore] tracks are empty with a clear
/// restore point.
EngineSnapshot _playingTracksSnapshot(
  int n, {
  Set<int> emptyRedoOnly = const {},
  Set<int> clearRestore = const {},
}) => EngineSnapshot(
  isRunning: true,
  sampleRate: 48000,
  bufferFrames: 128,
  inputChannels: 2,
  outputChannels: 4,
  framesProcessed: 0,
  xrunCount: 0,
  inputRms: 0,
  inputPeak: 0,
  outputRms: 0,
  latencyState: le.LatencyState.idle,
  measuredLatencyMs: -1,
  masterLengthFrames: 96000,
  tracks: _nativeSlots([
    for (var i = 0; i < n; i++)
      if (emptyRedoOnly.contains(i))
        const TrackSnapshot(
          state: le.TrackState.empty,
          volume: 0.8,
          muted: false,
          lengthFrames: 0,
          undoDepth: 0,
          redoDepth: 1,
          rms: 0,
          peak: 0,
        )
      else if (clearRestore.contains(i))
        const TrackSnapshot(
          state: le.TrackState.empty,
          volume: 0.8,
          muted: false,
          lengthFrames: 0,
          undoDepth: 0,
          clearRestore: true,
          rms: 0,
          peak: 0,
        )
      else
        const TrackSnapshot(
          state: le.TrackState.playing,
          volume: 0.8,
          muted: false,
          lengthFrames: 96000,
          undoDepth: 0,
          rms: 0.3,
          peak: 0.5,
        ),
  ]),
);

/// One empty track with an arm as the engine publishes it: `pending` and the
/// trailing `pending_trigger` code beside it.
EngineSnapshot _pendingSnapshot({
  required bool pending,
  required int trigger,
}) => EngineSnapshot(
  isRunning: true,
  sampleRate: 48000,
  bufferFrames: 128,
  inputChannels: 2,
  outputChannels: 4,
  framesProcessed: 0,
  xrunCount: 0,
  inputRms: 0,
  inputPeak: 0,
  outputRms: 0,
  latencyState: le.LatencyState.idle,
  measuredLatencyMs: -1,
  tracks: _nativeSlots([
    TrackSnapshot(
      state: le.TrackState.empty,
      volume: 0.8,
      muted: false,
      lengthFrames: 0,
      undoDepth: 0,
      rms: 0,
      peak: 0,
      pending: pending,
      pendingTrigger: trigger,
    ),
  ]),
);

/// One playing track with independently controlled playhead and meter
/// values. The track's own position follows the master's, as a sole track's
/// does.
EngineSnapshot _playingAt(
  int masterPositionFrames, {
  double peak = 0.5,
  le.TrackState state = le.TrackState.playing,
  int lengthFrames = 96000,
  int captureFrames = 0,
  int captureTargetFrames = 0,
  int captureVizPoints = 0,
  int masterLengthFrames = 96000,
}) => EngineSnapshot(
  isRunning: true,
  sampleRate: 48000,
  bufferFrames: 128,
  inputChannels: 2,
  outputChannels: 4,
  framesProcessed: 0,
  xrunCount: 0,
  inputRms: 0,
  inputPeak: 0,
  outputRms: 0,
  latencyState: le.LatencyState.idle,
  measuredLatencyMs: -1,
  masterLengthFrames: masterLengthFrames,
  masterPositionFrames: masterPositionFrames,
  tracks: _nativeSlots([
    TrackSnapshot(
      state: state,
      volume: 0.8,
      muted: false,
      lengthFrames: lengthFrames,
      positionFrames: masterPositionFrames,
      captureFrames: captureFrames,
      captureTargetFrames: captureTargetFrames,
      captureVizPoints: captureVizPoints,
      undoDepth: 1,
      rms: 0.3,
      peak: peak,
      inputMask: 0x2,
      outputMask: 0x2,
    ),
  ]),
);

/// One playing track with one real lane — the cache-telemetry gate is a
/// per-lane concern, and [_playingSnapshot]'s tracks carry no lanes.
final _laneSnapshot = EngineSnapshot(
  isRunning: true,
  sampleRate: 48000,
  bufferFrames: 128,
  inputChannels: 2,
  outputChannels: 4,
  framesProcessed: 0,
  xrunCount: 0,
  inputRms: 0,
  inputPeak: 0,
  outputRms: 0,
  latencyState: le.LatencyState.idle,
  measuredLatencyMs: -1,
  masterLengthFrames: 96000,
  tracks: _nativeSlots([
    const TrackSnapshot(
      state: le.TrackState.playing,
      volume: 1,
      muted: false,
      lengthFrames: 96000,
      undoDepth: 0,
      rms: 0,
      peak: 0,
      lanes: [
        LaneSnapshot(
          inputChannel: 0,
          outputMask: 0x3,
          volume: 1,
          muted: false,
          lengthFrames: 96000,
          rms: 0,
          peak: 0,
        ),
      ],
    ),
  ]),
);

/// Four frames made at a rate of their own.
class _RatedRecording extends RecordedAudio {
  const new({super.sampleRate = 44100, super.lengthFrames}) : super(frames: 4);

  @override
  Stream<Float32List> blocks() => Stream.value(Float32List(4));
}

/// Four frames long, of which only two can be read.
class _BrokenRecording extends RecordedAudio {
  const new() : super(frames: 4);

  @override
  Stream<Float32List> blocks() async* {
    yield Float32List.fromList([1, 2]);
    throw const FormatException('ends early');
  }
}

class _RefusingLaneMuteEngine extends FakeAudioEngine {
  bool refuseMute = false;

  @override
  le.EngineResult setLaneMute({
    required bool muted,
    int channel = 0,
    int lane = 0,
    bool byStop = false,
  }) => refuseMute && muted
      ? le.EngineResult.invalid
      : super.setLaneMute(
          muted: muted,
          channel: channel,
          lane: lane,
          byStop: byStop,
        );
}

class _RefusingMonitorMuteEngine extends FakeAudioEngine {
  bool refuseMute = false;
  int muteCalls = 0;
  final monitorSteps = <({bool enabled, bool muted, int output})>[];

  le.EngineResult _sampleMonitor(int input, le.EngineResult result) {
    if (result.isOk) {
      monitorSteps.add((
        enabled: monitorInputEnabled[input] ?? false,
        muted: monitorMute[input] ?? false,
        output: monitorOutput[input] ?? 3,
      ));
    }
    return result;
  }

  @override
  le.EngineResult setMonitorInputMute({
    required int input,
    required bool muted,
  }) {
    muteCalls++;
    if (refuseMute) return le.EngineResult.invalid;
    return _sampleMonitor(
      input,
      super.setMonitorInputMute(input: input, muted: muted),
    );
  }

  @override
  le.EngineResult setMonitorInputEnabled({
    required int input,
    required bool enabled,
  }) => _sampleMonitor(
    input,
    super.setMonitorInputEnabled(input: input, enabled: enabled),
  );

  @override
  le.EngineResult setMonitorInputOutput({
    required int input,
    required int mask,
  }) => _sampleMonitor(
    input,
    super.setMonitorInputOutput(input: input, mask: mask),
  );
}

void main() {
  test(
    'invalid Session Fade amounts refuse before revision or engine mutation',
    () async {
      final engine = FakeAudioEngine();
      final repository = LooperRepository(engine: engine);
      addTearDown(repository.dispose);
      expect(repository.startEngine(const EngineConfig()), EngineResult.ok);
      engine.nextSnapshot = engine.nextSnapshot.copyWith(
        isRunning: true,
        devicePresent: true,
        sampleRate: 48000,
      );
      SessionRig rig(double amount) => SessionRig(
        baseLengthFrames: 4,
        tracks: [
          SessionRigTrack(
            channel: 0,
            fadeAmount: amount,
            reversed: false,
            lanes: [
              SessionRigLane(
                lane: 0,
                layers: [
                  RecordedSamples(Float32List.fromList([.5, .5, .5, .5])),
                ],
                volume: 1,
                muted: false,
                outputMask: 1,
                inputChannel: 0,
              ),
            ],
          ),
        ],
      );
      final revision = repository.sessionRevision;
      final before = repository.state.tracks;
      final calls = [...engine.calls];
      for (final amount in [double.nan, double.infinity, -.1, 1.1]) {
        await expectLater(
          repository.applySession(rig(amount)),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'preflight error',
              'session mix cannot be restored',
            ),
          ),
        );
        expect(repository.sessionRevision, revision);
        expect(repository.state.tracks, before);
        expect(engine.calls, calls);
      }
      // The same live, complete rig passes when only its amount becomes valid.
      await repository.applySession(rig(.25));
      expect(repository.sessionRevision, revision + 1);
      expect(repository.state.tracks[0].state, TrackState.stopped);
      expect(repository.state.tracks[0].fade.amount, .25);
      expect(engine.importedTracks[0], everyElement(.5));
    },
  );

  late FakeAudioEngine engine;
  late StreamController<void> ticker;

  setUp(() {
    engine = FakeAudioEngine();
    ticker = StreamController<void>.broadcast();
  });

  tearDown(() => ticker.close());

  LooperRepository buildRepo() =>
      LooperRepository(engine: engine, ticker: ticker.stream);

  test('hands every polled snapshot to engineSnapshots, read once, and '
      'closes it on dispose', () async {
    engine.nextSnapshot = _playingSnapshot;
    final seen = <EngineSnapshot>[];
    final snapshots = StreamController<EngineSnapshot>(sync: true);
    var closed = false;
    snapshots.stream.listen(seen.add, onDone: () => closed = true);
    final repo = LooperRepository(
      engine: engine,
      ticker: ticker.stream,
      engineSnapshots: snapshots,
    );
    final sub = repo.looperState.listen((_) {});
    addTearDown(sub.cancel);
    await Future<void>.delayed(Duration.zero);
    final calls = engine.snapshotCalls;
    ticker.add(null);
    await Future<void>.delayed(Duration.zero);
    expect(seen, hasLength(2));
    expect(engine.snapshotCalls, calls + 1, reason: 'no second engine read');
    await sub.cancel();
    await repo.dispose();
    expect(closed, isTrue);
  });

  group('lastState (the cached projection)', () {
    test("serves the poll's projection without walking the engine", () async {
      engine.nextSnapshot = _playingSnapshot;
      final repo = buildRepo();
      addTearDown(repo.dispose);
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      // The listen above ran one poll; let it land.
      await Future<void>.delayed(Duration.zero);

      final walked = engine.snapshotCalls;
      final first = repo.lastState;
      final second = repo.lastState;

      expect(
        engine.snapshotCalls,
        walked,
        reason: 'a cached read must not cross the FFI boundary at all',
      );
      expect(
        identical(first, second),
        isTrue,
        reason: 'the same projection object, not an equal rebuild of it',
      );
    });

    test('equals what a fresh engine walk projects', () async {
      engine.nextSnapshot = _playingSnapshot;
      final repo = buildRepo();
      addTearDown(repo.dispose);
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero);

      // The whole substitution rests on this: `_project` is pure over the
      // snapshot, so the cache is not a staler answer, it is the SAME answer
      // arrived at without paying for it again.
      expect(repo.lastState, repo.state);
    });

    test('follows the poll', () async {
      engine.nextSnapshot = _playingSnapshot;
      final repo = buildRepo();
      addTearDown(repo.dispose);
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero);
      expect(repo.lastState.track.lanes, isEmpty);

      engine.nextSnapshot = _laneSnapshot;
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      expect(
        repo.lastState.track.lanes,
        hasLength(1),
        reason: 'the cache is refreshed by the poll, not frozen at first read',
      );
    });

    test('falls back to a real walk once polling has STOPPED', () async {
      engine.nextSnapshot = _playingSnapshot;
      final repo = buildRepo();
      addTearDown(repo.dispose);
      final sub = repo.looperState.listen((_) {});
      await Future<void>.delayed(Duration.zero);
      expect(repo.lastState.track.lanes, isEmpty);

      // Polling is wired to onListen/onCancel, so the last listener leaving
      // freezes the cache. "Nothing has ever polled" and "nothing is polling
      // any more" are the same situation from a reader's point of view, and
      // serving a frozen projection to either is how a caller ends up acting
      // on a rig that has moved on.
      await sub.cancel();
      engine.nextSnapshot = _laneSnapshot;
      final walked = engine.snapshotCalls;

      expect(repo.lastState.track.lanes, hasLength(1));
      expect(
        engine.snapshotCalls,
        greaterThan(walked),
        reason: 'a frozen cache was served after the poll refreshing it died',
      );
    });

    test('falls back to a real walk before the first poll lands', () {
      engine.nextSnapshot = _playingSnapshot;
      final repo = buildRepo();
      addTearDown(repo.dispose);

      // Nobody has listened, so nothing has polled and there is no cache. A
      // reader must still see the engine rather than an invented empty rig.
      expect(engine.snapshotCalls, 0);
      expect(repo.lastState.transport.deviceRunning, isTrue);
      expect(engine.snapshotCalls, greaterThan(0));
    });
  });

  group('cache telemetry gate', () {
    // The shared snapshot above carries no lanes, and this gate is entirely
    // about per-LANE reads — so seed one lane to observe.
    setUp(() => engine.nextSnapshot = _laneSnapshot);

    test('is off by default and polls no lane', () {
      final repo = buildRepo();
      addTearDown(repo.dispose);

      expect(repo.cacheTelemetryEnabled, isFalse);
      expect(
        repo.state.tracks.first.lanes.first.cacheState,
        isNull,
        reason: 'unobserved is not the same as live',
      );
      // The point of the gate: a cache-state sweep drains the engine and runs
      // a scheduler pass, so an off gate must not merely hide the result — it
      // must not ask.
      expect(engine.laneCacheSweeps, 0);
    });

    test('turning it on republishes immediately with observed states', () {
      final repo = buildRepo();
      addTearDown(repo.dispose);
      engine.seededLaneCacheStates[(0, 0)] = le.LaneCacheState.cached;

      repo.setCacheTelemetryEnabled(enabled: true);

      expect(
        repo.state.tracks.first.lanes.first.cacheState,
        LaneCacheState.cached,
      );
      expect(engine.laneCacheSweeps, 1);
    });

    test('turning it back off clears every lane state and stops reading', () {
      final repo = buildRepo()..setCacheTelemetryEnabled(enabled: true);
      addTearDown(repo.dispose);
      engine.laneCacheSweeps = 0;

      repo.setCacheTelemetryEnabled(enabled: false);

      expect(repo.state.tracks.first.lanes.first.cacheState, isNull);
      expect(engine.laneCacheSweeps, 0);
    });

    test(
      'a local edit reuses the last refresh instead of re-reading the engine',
      () {
        // _reproject() runs on every local edit — including each frame of a
        // dragged FX knob. Reading telemetry there would put a drain plus a
        // scheduler sweep inside the gesture _reproject exists to keep
        // responsive, so the projection must reuse the polled states.
        final repo = buildRepo()..setCacheTelemetryEnabled(enabled: true);
        addTearDown(repo.dispose);
        repo.setLaneEffects(
          channel: 0,
          lane: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        );
        engine.laneCacheSweeps = 0;

        for (var i = 0; i < 10; i++) {
          repo.setLaneEffectParam(
            channel: 0,
            lane: 0,
            index: 0,
            param: 0,
            value: i / 10,
          );
        }

        expect(engine.laneCacheSweeps, 0);
      },
    );

    test('a poll runs exactly one batched sweep', () {
      final repo = buildRepo()..setCacheTelemetryEnabled(enabled: true);
      addTearDown(repo.dispose);
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      engine.laneCacheSweeps = 0;

      ticker.add(null);

      // One tick, ONE sweep for every lane at once (#418) — never a per-lane
      // read loop, and no duplicate from a projection that also polls.
      return Future<void>.delayed(Duration.zero, () {
        expect(engine.laneCacheSweeps, 1);
      });
    });

    test('setting the same value is a no-op', () {
      final repo = buildRepo();
      addTearDown(repo.dispose);
      engine.laneCacheSweeps = 0;

      repo.setCacheTelemetryEnabled(enabled: false);

      // No republish, so no sweep — the guard is what keeps a redundant
      // preference write from costing a full poll.
      expect(engine.laneCacheSweeps, 0);
    });
  });

  group('poll interval', () {
    test('reports and updates the configured cadence', () {
      final repo = LooperRepository(
        engine: engine,
        ticker: ticker.stream,
        pollInterval: const Duration(milliseconds: 32),
      );
      addTearDown(repo.dispose);

      expect(repo.pollInterval, const Duration(milliseconds: 32));

      repo.setPollInterval(const Duration(milliseconds: 8));
      expect(repo.pollInterval, const Duration(milliseconds: 8));

      // Setting the same value is a no-op.
      repo.setPollInterval(const Duration(milliseconds: 8));
      expect(repo.pollInterval, const Duration(milliseconds: 8));
    });

    test('default-timer polling keeps running after a cadence change', () {
      // No injected ticker: the real Timer path is exercised.
      final repo = LooperRepository(
        engine: engine,
        pollInterval: const Duration(milliseconds: 32),
      );
      addTearDown(repo.dispose);

      // Subscribing starts the default poll timer.
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);

      repo.setPollInterval(const Duration(milliseconds: 8));
      expect(repo.pollInterval, const Duration(milliseconds: 8));
    });
  });

  group('projection', () {
    test('maps a snapshot into looper domain models', () {
      engine.nextSnapshot = _playingSnapshot;
      final repo = buildRepo();

      final state = repo.state;
      expect(state.transport.deviceRunning, isTrue);
      expect(state.transport.masterLengthFrames, 96000);
      expect(state.track.state, TrackState.playing);
      // The native snapshot reports effective gain; projection retains the
      // independent live fader so source balance is not saved twice.
      expect(state.track.volume, closeTo(1, 1e-6));
      expect(state.track.muted, isFalse);
      expect(state.track.lengthFrames, 96000);
      expect(state.track.canUndo, isTrue);
      expect(state.track.hasContent, isTrue);
      expect(state.track.inputMask, 0x2);
      expect(state.track.outputMask, 0x2);
      expect(state.status.deviceName, 'Fake Device');
      expect(state.status.sampleRate, 48000);
      expect(state.status.inputChannels, 2);
      expect(state.status.outputChannels, 4);
      expect(state.status.isConnected, isTrue);
    });

    test("a pending arm carries the engine's trigger; none reads null", () {
      engine.nextSnapshot = _pendingSnapshot(pending: true, trigger: 1);
      expect(buildRepo().state.track.pendingTrigger, ArmTrigger.sound);

      engine.nextSnapshot = _pendingSnapshot(pending: false, trigger: -1);
      expect(buildRepo().state.track.pendingTrigger, isNull);
    });

    group('readLoopNotes', () {
      TrackSnapshot track(le.TrackState state, {int length = 96000}) =>
          TrackSnapshot(
            state: state,
            volume: 0.8,
            muted: false,
            lengthFrames: length,
            undoDepth: 0,
            rms: 0,
            peak: 0,
          );

      test('pairs where each note was played with where it is heard, and says '
          'when they are not known yet (SEG-306)', () {
        engine.nextSnapshot = engine.nextSnapshot.copyWith(
          tracks: [track(le.TrackState.playing)],
        );
        final repo = buildRepo();
        engine.loopNotes = Float32List.fromList([0.25, 0.5, 0.75, 0.625]);
        expect(repo.readLoopNotes(0), const [
          LoopNote(played: 0.25, heard: 0.5),
          LoopNote(played: 0.75, heard: 0.625),
        ]);
        engine.loopNotes = null;
        expect(repo.readLoopNotes(0), isNull);
      });

      test('asks the engine nothing for a track with no finished loop', () {
        engine.nextSnapshot = engine.nextSnapshot.copyWith(
          tracks: [track(le.TrackState.recording), const TrackSnapshot.empty()],
        );
        final repo = buildRepo();
        for (final channel in [0, 1, 9]) {
          expect(repo.readLoopNotes(channel), isEmpty);
        }
        expect(engine.calls, isNot(contains('readLoopNotes')));
      });
    });

    group('readTrackWaveform', () {
      int reads() => engine.calls.where((c) => c == 'readTrackVisual').length;

      /// One playing track of 96000 frames at [position], with the steady
      /// facts a content change moves.
      EngineSnapshot at(
        int position, {
        le.TrackState state = le.TrackState.playing,
        int undoDepth = 1,
        int trackLength = 96000,
        int? trackPosition,
        int masterLength = 96000,
        le.LooperMode mode = le.LooperMode.multi,
      }) => EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        inputChannels: 2,
        outputChannels: 4,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        masterLengthFrames: masterLength,
        masterPositionFrames: position,
        looperMode: mode,
        tracks: [
          TrackSnapshot(
            state: state,
            volume: 0.8,
            muted: false,
            lengthFrames: trackLength,
            positionFrames: trackPosition ?? position,
            undoDepth: undoDepth,
            rms: 0.3,
            peak: 0.5,
          ),
        ],
      );

      test('re-reads every call until the playhead has swept a full lap past '
          'a content change, then once per lap', () {
        engine.nextSnapshot = at(24000);
        final repo = buildRepo();
        engine.visual = Float32List.fromList([0.5]);
        expect(repo.readTrackWaveform(0), [0.5]);
        final first = reads();

        // The engine's tap rewrites the buffer bucket by bucket as the head
        // moves, so the shape read at the change is the previous pass's.
        engine.nextSnapshot = at(48000);
        repo.readTrackWaveform(0);
        engine.nextSnapshot = at(72000);
        repo.readTrackWaveform(0);
        expect(reads(), first + 2, reason: 'mid-sweep calls must re-read');

        // The wrap, then past the change position: the lap is swept.
        engine.nextSnapshot = at(8000);
        repo.readTrackWaveform(0);
        engine
          ..nextSnapshot = at(30000)
          ..visual = Float32List.fromList([0.75]);
        expect(repo.readTrackWaveform(0), [0.75]);
        final swept = reads();

        engine
          ..nextSnapshot = at(50000)
          ..visual = Float32List.fromList([0.125]);
        expect(repo.readTrackWaveform(0), [0.75]);
        engine.nextSnapshot = at(90000);
        expect(repo.readTrackWaveform(0), [0.75]);
        expect(reads(), swept, reason: 'a swept lap is a lookup');

        // The next wrap takes one more copy.
        engine.nextSnapshot = at(4000);
        expect(repo.readTrackWaveform(0), [0.125]);
        expect(reads(), swept + 1);
      });

      test('a content change starts a new sweep', () {
        engine.nextSnapshot = at(0);
        final repo = buildRepo()..readTrackWaveform(0);
        // Sweep a lap.
        for (final p in [30000, 60000, 90000, 10000, 20000]) {
          engine.nextSnapshot = at(p);
          repo.readTrackWaveform(0);
        }
        final swept = reads();
        engine.nextSnapshot = at(40000);
        repo.readTrackWaveform(0);
        expect(reads(), swept);

        // An undo moves the steady facts: re-read now and on every call
        // until the head passes this position again.
        engine.nextSnapshot = at(50000, undoDepth: 0);
        repo.readTrackWaveform(0);
        engine.nextSnapshot = at(70000, undoDepth: 0);
        repo.readTrackWaveform(0);
        expect(reads(), swept + 2);
      });

      test('a stopped track keeps its last shape without reading', () {
        engine.nextSnapshot = at(24000);
        final repo = buildRepo();
        engine.visual = Float32List.fromList([0.75]);
        repo.readTrackWaveform(0);
        engine.nextSnapshot = at(24000, state: le.TrackState.stopped);
        expect(repo.readTrackWaveform(0), [0.75]);
        final stopped = reads();
        engine.visual = Float32List.fromList([0]);
        expect(repo.readTrackWaveform(0), [0.75]);
        expect(repo.readTrackWaveform(0), [0.75]);
        expect(reads(), stopped);
      });

      test('a capturing track is read on every call', () {
        engine.nextSnapshot = at(1000, state: le.TrackState.overdubbing);
        final repo = buildRepo()..readTrackWaveform(0);
        engine.nextSnapshot = at(2000, state: le.TrackState.overdubbing);
        repo.readTrackWaveform(0);
        engine.nextSnapshot = at(3000, state: le.TrackState.overdubbing);
        repo.readTrackWaveform(0);
        expect(reads(), 3);
      });

      test('an empty track reads nothing and forgets its copy', () {
        engine.nextSnapshot = at(24000);
        final repo = buildRepo();
        engine.visual = Float32List.fromList([0.75]);
        repo.readTrackWaveform(0);
        engine.nextSnapshot = const EngineSnapshot.initial();
        expect(repo.readTrackWaveform(0), isEmpty);
        expect(repo.readTrackWaveform(3), isEmpty);

        // A take recorded later under the same steady facts is a new shape:
        // it starts its own sweep instead of inheriting the finished one.
        final before = reads();
        engine
          ..nextSnapshot = at(24000)
          ..visual = Float32List.fromList([0.25]);
        expect(repo.readTrackWaveform(0), [0.25]);
        expect(reads(), before + 1);
      });

      test('the poll forgets a track that lost its content, so the readers '
          'never have to ask for an empty one', () async {
        engine.nextSnapshot = at(24000);
        final repo = buildRepo();
        addTearDown(repo.dispose);
        final sub = repo.looperState.listen((_) {});
        addTearDown(sub.cancel);
        ticker.add(null);
        await Future<void>.delayed(Duration.zero);
        engine.visual = Float32List.fromList([0.75]);
        repo.readTrackWaveform(0);
        // Sweep a lap so the copy would otherwise be held.
        for (final p in [60000, 90000, 10000, 30000]) {
          engine.nextSnapshot = at(p);
          ticker.add(null);
          await Future<void>.delayed(Duration.zero);
          repo.readTrackWaveform(0);
        }
        final swept = reads();

        // Cleared, then a take of the same length again: the readers only
        // ask while there is content, so the poll must do the forgetting.
        engine.nextSnapshot = const EngineSnapshot.initial();
        ticker.add(null);
        await Future<void>.delayed(Duration.zero);
        engine
          ..nextSnapshot = at(40000)
          ..visual = Float32List.fromList([0.25]);
        ticker.add(null);
        await Future<void>.delayed(Duration.zero);
        expect(repo.readTrackWaveform(0), [0.25]);
        expect(reads(), swept + 1);
      });

      test("a multiple's copy sweeps the full track before caching", () {
        engine.nextSnapshot = at(24000, trackLength: 192000);
        final repo = buildRepo()..readTrackWaveform(0);
        for (final p in [60000, 90000, 104000, 126000, 166000, 4000]) {
          engine.nextSnapshot = at(
            p % 96000,
            trackLength: 192000,
            trackPosition: p,
          );
          repo.readTrackWaveform(0);
        }
        engine
          ..nextSnapshot = at(30000, trackLength: 192000, trackPosition: 30000)
          ..visual = Float32List.fromList([0.75]);
        expect(repo.readTrackWaveform(0), [0.75], reason: 'full track swept');
        final swept = reads();
        engine
          ..nextSnapshot = at(8000, trackLength: 192000, trackPosition: 104000)
          ..visual = Float32List.fromList([0.125]);
        expect(repo.readTrackWaveform(0), [0.75]);
        expect(reads(), swept, reason: 'a master wrap is not a track wrap');
        engine.nextSnapshot = at(
          4000,
          trackLength: 192000,
          trackPosition: 4000,
        );
        expect(repo.readTrackWaveform(0), [0.125]);
        expect(reads(), swept + 1);
      });

      test('a divided track refreshes on its own wrap within the master', () {
        engine.nextSnapshot = at(
          10000,
          trackLength: 24000,
          mode: le.LooperMode.sync,
        );
        final repo = buildRepo()..readTrackWaveform(0);
        for (final p in [20000, 26000, 36000]) {
          engine.nextSnapshot = at(
            p,
            trackLength: 24000,
            trackPosition: p % 24000,
            mode: le.LooperMode.sync,
          );
          repo.readTrackWaveform(0);
        }
        final swept = reads();
        engine
          ..nextSnapshot = at(
            44000,
            trackLength: 24000,
            trackPosition: 20000,
            mode: le.LooperMode.sync,
          )
          ..visual = Float32List.fromList([0.125]);
        repo.readTrackWaveform(0);
        expect(reads(), swept);
        engine.nextSnapshot = at(
          50000,
          trackLength: 24000,
          trackPosition: 2000,
          mode: le.LooperMode.sync,
        );
        expect(repo.readTrackWaveform(0), [0.125]);
        expect(reads(), swept + 1);
      });

      test("in Free mode the sweep is the track's own lap", () {
        // No master loop at all: the transport's progress is 0 throughout,
        // and the track's own clock is what the tap follows.
        EngineSnapshot free(int p) =>
            at(0, masterLength: 0, trackPosition: p, mode: le.LooperMode.free);
        engine.nextSnapshot = free(24000);
        final repo = buildRepo()..readTrackWaveform(0);
        for (final p in [60000, 90000, 8000]) {
          engine.nextSnapshot = free(p);
          repo.readTrackWaveform(0);
        }
        engine
          ..nextSnapshot = free(30000)
          ..visual = Float32List.fromList([0.75]);
        expect(repo.readTrackWaveform(0), [0.75]);
        final swept = reads();
        engine
          ..nextSnapshot = free(60000)
          ..visual = Float32List.fromList([0.125]);
        expect(repo.readTrackWaveform(0), [0.75]);
        expect(reads(), swept);
        engine.nextSnapshot = free(2000);
        expect(repo.readTrackWaveform(0), [0.125]);
        expect(reads(), swept + 1);
      });
    });

    group('looper mode (accepted design, slice 2)', () {
      test("the gate is the engine's answer while running, open otherwise", () {
        final repo = buildRepo();
        engine.nextLooperModeGate = le.LooperModeGate.spans;
        expect(repo.looperModeGate(LooperMode.multi), LooperModeGate.open);
        engine.nextLooperModeGate = le.LooperModeGate.open;
        repo.startEngine(const EngineConfig());
        engine.nextLooperModeGate = le.LooperModeGate.spans;
        expect(repo.looperModeGate(LooperMode.multi), LooperModeGate.spans);
      });

      group('what blocks a mode and the action that clears it (SEG-195)', () {
        int calls(String name) => engine.calls.where((c) => c == name).length;

        /// Three playing takes; once the engine runs, track [channel]
        /// reads as [track].
        LooperRepository rigWith(int channel, TrackSnapshot track) {
          final rig = _playingTracksSnapshot(3);
          engine.nextSnapshot = rig;
          final repo = buildRepo()..startEngine(const EngineConfig());
          engine.nextSnapshot = rig.copyWith(
            tracks: [
              for (final (i, slot) in rig.tracks.indexed)
                if (i == channel) track else slot,
            ],
          );
          return repo;
        }

        test('lengths that do not fit name the tracks the engine would '
            'clear', () {
          engine.nextSnapshot = _playingTracksSnapshot(3);
          final repo = buildRepo()..startEngine(const EngineConfig());
          engine
            ..nextLooperModeGate = le.LooperModeGate.spans
            ..nextLooperModeUnfit = [2];
          expect(
            repo.looperModeBlock(LooperMode.multi),
            const LooperModeBlock(LooperModeGate.spans, channels: [2]),
          );
        });

        test('clearing them is one clear: one Undo restores them all', () {
          engine.nextSnapshot = _playingTracksSnapshot(3);
          final repo = buildRepo()..startEngine(const EngineConfig());
          engine
            ..nextLooperModeGate = le.LooperModeGate.spans
            ..nextLooperModeUnfit = [1, 2]
            ..undoRestoresClearChannels = {1, 2};
          expect(repo.clearLooperModeBlock(LooperMode.multi).channels, [1, 2]);
          expect(calls('clearUndoable'), 2);
          engine.nextLooperModeGate = le.LooperModeGate.open;
          expect(repo.undo(channel: 1), EngineResult.ok);
          expect(calls('undo'), 2);
        });

        test('a take names the capturing tracks and ends as the record '
            "control's Stop ends it", () {
          final repo = rigWith(
            1,
            const TrackSnapshot(
              state: le.TrackState.overdubbing,
              volume: 0.8,
              muted: false,
              lengthFrames: 96000,
              undoDepth: 0,
              rms: 0,
              peak: 0,
            ),
          );
          engine.nextLooperModeGate = le.LooperModeGate.capturing;
          expect(
            repo.clearLooperModeBlock(LooperMode.song),
            const LooperModeBlock(LooperModeGate.capturing, channels: [1]),
          );
          expect(calls('cancelCountIn'), 1);
          expect(calls('stopRecordControl'), 1);
          expect(calls('clearUndoable'), 0);
        });

        test('a take whose end is already armed is left to end', () {
          final repo = rigWith(
            1,
            const TrackSnapshot(
              state: le.TrackState.overdubbing,
              volume: 0.8,
              muted: false,
              lengthFrames: 96000,
              undoDepth: 0,
              rms: 0,
              peak: 0,
              pending: true,
              pendingTrigger: 0,
            ),
          );
          engine.nextLooperModeGate = le.LooperModeGate.capturing;
          // A second Stop would drop the armed end and the take would go on.
          expect(
            repo.clearLooperModeBlock(LooperMode.song),
            const LooperModeBlock(LooperModeGate.capturing, channels: [1]),
          );
          expect(calls('stopRecordControl'), 0);
        });

        test('a count-in beside a take is cancelled first and names no '
            'track', () {
          final rig = _playingTracksSnapshot(3);
          engine.nextSnapshot = rig;
          final repo = buildRepo()..startEngine(const EngineConfig());
          engine
            ..nextSnapshot = rig.copyWith(
              countingIn: true,
              tracks: [
                for (final (i, slot) in rig.tracks.indexed)
                  if (i == 1)
                    const TrackSnapshot(
                      state: le.TrackState.overdubbing,
                      volume: 0.8,
                      muted: false,
                      lengthFrames: 96000,
                      undoDepth: 0,
                      rms: 0,
                      peak: 0,
                    )
                  else
                    slot,
              ],
            )
            ..nextLooperModeGate = le.LooperModeGate.capturing;
          // The record control's Stop only cancels a count-in while one
          // runs, so the take is asked about once the count-in is gone.
          expect(repo.clearLooperModeBlock(LooperMode.song).channels, isEmpty);
          expect(calls('cancelCountIn'), 1);
          expect(calls('stopRecordControl'), 0);
        });

        test('a count-in alone names no track and is cancelled', () {
          engine.nextSnapshot = _playingTracksSnapshot(3);
          final repo = buildRepo()..startEngine(const EngineConfig());
          engine.nextLooperModeGate = le.LooperModeGate.capturing;
          expect(repo.clearLooperModeBlock(LooperMode.song).channels, isEmpty);
          expect(calls('cancelCountIn'), 1);
          expect(calls('stopRecordControl'), 0);
        });

        test('an armed action names its tracks and each arm is withdrawn', () {
          final repo = rigWith(
            2,
            const TrackSnapshot(
              state: le.TrackState.empty,
              volume: 0.8,
              muted: false,
              lengthFrames: 0,
              undoDepth: 0,
              rms: 0,
              peak: 0,
              pending: true,
              pendingTrigger: 0,
            ),
          );
          engine.nextLooperModeGate = le.LooperModeGate.queued;
          expect(
            repo.clearLooperModeBlock(LooperMode.song),
            const LooperModeBlock(LooperModeGate.queued, channels: [2]),
          );
          expect(engine.cancelledArms, [2]);
        });

        test('an open or a playing gate has nothing to clear', () {
          engine.nextSnapshot = _playingTracksSnapshot(3);
          final repo = buildRepo()..startEngine(const EngineConfig());
          for (final gate in [
            le.LooperModeGate.open,
            le.LooperModeGate.playing,
          ]) {
            engine.nextLooperModeGate = gate;
            expect(
              repo.clearLooperModeBlock(LooperMode.free).channels,
              isEmpty,
            );
          }
          expect(calls('clearUndoable'), 0);
          expect(calls('cancelCountIn'), 0);
          expect(engine.cancelledArms, isEmpty);
        });
      });

      test('a refused change leaves the remembered mode alone', () {
        final repo = buildRepo()..startEngine(const EngineConfig());
        engine.nextLooperModeGate = le.LooperModeGate.capturing;
        expect(repo.setLooperMode(LooperMode.free), EngineResult.invalid);
        // Re-applied on the next start: still the mode the engine accepted.
        engine.nextLooperModeGate = le.LooperModeGate.open;
        repo
          ..stopEngine()
          ..startEngine(const EngineConfig());
        expect(engine.lastLooperMode, le.LooperMode.multi);
      });

      test(
        'a switch identical reports never confirm is dropped in favour of the '
        'reported mode',
        () async {
          final repo = buildRepo()..startEngine(const EngineConfig());
          addTearDown(repo.dispose);
          final sub = repo.looperState.listen((_) {});
          addTearDown(sub.cancel);
          engine
            ..commandsAreSettled = false
            ..publishModeCommands = false;
          expect(repo.setLooperMode(LooperMode.band), EngineResult.ok);
          // The fake keeps reporting Multi: after enough polls of the running
          // engine the request is taken as dropped on the audio thread.
          engine.nextSnapshot = _playingAt(0);
          expect(repo.settledLooperMode, isNull);
          engine.commandsAreSettled = true;
          for (var i = 1; i <= 12; i++) {
            ticker.add(null);
            await Future<void>.delayed(Duration.zero);
          }
          expect(repo.settledLooperMode, LooperMode.multi);
          repo
            ..stopEngine()
            ..startEngine(const EngineConfig());
          expect(engine.lastLooperMode, le.LooperMode.multi);
        },
      );

      test('the restart replay is armed as a request, so the first report '
          'after a start does not overwrite the remembered mode', () async {
        final repo = buildRepo();
        addTearDown(repo.dispose);
        expect(repo.setLooperMode(LooperMode.band), EngineResult.ok);
        engine.commandsAreSettled = false;
        repo.startEngine(const EngineConfig());
        final sub = repo.looperState.listen((_) {});
        addTearDown(sub.cancel);
        // One report of the engine's default before the replay lands.
        engine.nextSnapshot = _playingAt(100);
        ticker.add(null);
        await Future<void>.delayed(Duration.zero);
        repo
          ..stopEngine()
          ..startEngine(const EngineConfig());
        expect(engine.lastLooperMode, le.LooperMode.band);
      });

      test('an accepted change is remembered and re-applied', () {
        final repo = buildRepo()..startEngine(const EngineConfig());
        engine.nextLooperModeGate = le.LooperModeGate.playing;
        expect(repo.setLooperMode(LooperMode.band), EngineResult.ok);
        repo
          ..stopEngine()
          ..startEngine(const EngineConfig());
        expect(engine.lastLooperMode, le.LooperMode.band);
      });
    });

    group('clear all as one grouped edit (accepted design, slice 2)', () {
      int calls(String name) => engine.calls.where((c) => c == name).length;

      Future<void> pollHistory(LooperRepository repo) async {
        final subscription = repo.looperState.listen((_) {});
        // Let the async stream subscribe before delivering the normal tick.
        await Future<void>.delayed(Duration.zero);
        ticker.add(null);
        await Future<void>.delayed(Duration.zero);
        await subscription.cancel();
      }

      /// Three playing takes; the repository's last state names them.
      LooperRepository rigOfThree() {
        engine.nextSnapshot = _playingTracksSnapshot(3);
        return buildRepo()..startEngine(const EngineConfig());
      }

      test('peel hands the engine its answer and touches no cache', () {
        final repo = rigOfThree();
        expect(repo.peel(channel: 2), EngineResult.ok);
        expect(calls('peel'), 1);
        expect(engine.lastChannel, 2);
        engine.nextPeelResult = le.EngineResult.invalid;
        expect(repo.peel(channel: 1), EngineResult.invalid);
        engine.nextPeelResult = le.EngineResult.notReady;
        expect(repo.peel(), EngineResult.notReady);
        expect(calls('peel'), 3);
        expect(calls('undo'), 0);
        expect(calls('undoRestoresClear'), 0);
        expect(calls('clearRestorePending'), 0);
      });

      test('undo on any member restores every member once', () {
        final repo = rigOfThree();
        engine.undoRestoresClearChannels = {0, 1, 2};
        expect(repo.clearAll([0, 1, 2]), EngineResult.ok);
        expect(repo.clearCount, 1);
        expect(calls('clearUndoable'), 3);
        expect(repo.undo(channel: 2), EngineResult.ok);
        expect(calls('undo'), 3);
        // The group is spent: the next undo is the track's own.
        repo.undo(channel: 1);
        expect(calls('undo'), 4);
      });

      group('undo on an empty track that is not a member (#1634)', () {
        /// Every take cleared as one group; track 4 was empty before the
        /// clear, like the track 1 Clear all re-homes the selection to.
        LooperRepository clearedRig() {
          engine.undoRestoresClearChannels = {0, 1, 2};
          final repo = rigOfThree()..clearAll([0, 1, 2]);
          engine.nextSnapshot = _playingTracksSnapshot(0);
          return repo;
        }

        test('restores the whole clear-all', () {
          final repo = clearedRig();
          expect(repo.undo(channel: 3), EngineResult.ok);
          expect(calls('undo'), 3);
          expect(engine.lastChannel, 2);
        });

        test('the state says so, for every surface that shows Undo', () {
          expect(rigOfThree().state.clearAllUndoable, isFalse);
          final repo = clearedRig();
          expect(repo.state.clearAllUndoable, isTrue);
          expect(repo.state.undoRestoresClear(3), isTrue);
          expect(repo.state.canUndo(3), isTrue);
          // A track armed for a take keeps its own (empty) Undo.
          engine.nextSnapshot = _pendingSnapshot(pending: true, trigger: 0);
          expect(repo.state.canUndo(0), isFalse);
          engine.nextSnapshot = _playingTracksSnapshot(0);
          repo.undo(channel: 3);
          expect(repo.state.clearAllUndoable, isFalse);
          expect(repo.state.canUndo(3), isFalse);
        });

        test('a second Clear all on the empty rig keeps the group '
            '(#1642)', () {
          final repo = clearedRig();
          final clears = repo.clearCount;
          expect(repo.clearAll(const []), EngineResult.ok);
          expect(repo.clearCount, clears);
          expect(repo.state.clearAllUndoable, isTrue);
          expect(repo.undo(channel: 3), EngineResult.ok);
          expect(calls('undo'), 3);
        });

        test('waits with the group for a frozen member', () async {
          engine
            ..undoRestoresClearChannels = {0, 2}
            ..clearRestorePendingChannels = {1};
          final repo = rigOfThree()..clearAll([0, 1, 2]);
          engine.nextSnapshot = _playingTracksSnapshot(0);
          repo.undo(channel: 3);
          expect(calls('undo'), 0);
          engine
            ..undoRestoresClearChannels = {0, 1, 2}
            ..clearRestorePendingChannels = {};
          await pollHistory(repo);
          expect(calls('undo'), 3);
        });

        test('keeps its own undo while a take is armed on it', () {
          // Track 1 is not a member here: its take was not cleared.
          engine.undoRestoresClearChannels = {1, 2};
          final repo = rigOfThree()..clearAll([1, 2]);
          engine.nextSnapshot = _pendingSnapshot(pending: true, trigger: 0);
          repo.undo();
          expect(calls('undo'), 1);
          expect(engine.lastChannel, 0);
        });

        test('keeps its own undo for a take recorded after the clear', () {
          final repo = clearedRig();
          engine.nextSnapshot = _playingTracksSnapshot(
            4,
            clearRestore: {0, 1, 2},
          );
          repo.undo(channel: 3);
          expect(calls('undo'), 1);
          expect(engine.lastChannel, 3);
          // The clear-all is still there for its members.
          repo.undo(channel: 1);
          expect(calls('undo'), 4);
        });

        test('restores the clear-all before an older single clear of its '
            'own', () {
          engine.undoRestoresClearChannels = {0, 1, 2};
          final repo = rigOfThree()
            ..clear()
            ..clearAll([1, 2]);
          engine.nextSnapshot = _playingTracksSnapshot(
            3,
            clearRestore: {0, 1, 2},
          );
          repo.undo();
          // The group's two members, not track 1's own older take.
          expect(calls('undo'), 2);
          expect(engine.lastChannel, 2);
          // The next Undo reaches the older point.
          repo.undo();
          expect(calls('undo'), 3);
          expect(engine.lastChannel, 0);
        });

        test('a single-track clear is restored from it too, but is not a '
            'clear-all (#1707)', () {
          engine.undoRestoresClearChannels = {2};
          final repo = rigOfThree()..clear(channel: 2);
          engine.nextSnapshot = _playingTracksSnapshot(0);
          expect(repo.state.clearAllUndoable, isFalse);
          repo.undo(channel: 3);
          expect(calls('undo'), 1);
          expect(engine.lastChannel, 2);
        });
      });

      group('undo after one track was cleared (#1707)', () {
        /// A take whose next Undo takes back the edit numbered
        /// [historySeq]; the takes at the clear have none (0).
        TrackSnapshot take({
          int undoDepth = 0,
          int redoDepth = 0,
          int historySeq = 0,
          le.TrackState state = le.TrackState.playing,
        }) => TrackSnapshot(
          state: state,
          volume: 0.8,
          muted: false,
          lengthFrames: 96000,
          undoDepth: undoDepth,
          redoDepth: redoDepth,
          historySeq: historySeq,
          rms: 0.3,
          peak: 0.5,
        );
        const cleared = TrackSnapshot(
          state: le.TrackState.empty,
          volume: 0.8,
          muted: false,
          lengthFrames: 0,
          undoDepth: 0,
          clearRestore: true,
          rms: 0,
          peak: 0,
        );
        EngineSnapshot rig(List<TrackSnapshot> tracks) =>
            _playingTracksSnapshot(0).copyWith(tracks: _nativeSlots(tracks));

        /// Tracks 1, 2 and 3 play; track 2 is cleared, as a Track Hold
        /// clears it with track 3 still selected.
        LooperRepository clearedTrackTwo() {
          engine.undoRestoresClearChannels = {1};
          final repo = rigOfThree()..clear(channel: 1);
          engine.nextSnapshot = rig([take(), cleared, take()]);
          return repo;
        }

        test('an Undo on the selected playing track restores the cleared '
            'one', () {
          final repo = clearedTrackTwo();
          expect(repo.undo(channel: 2), EngineResult.ok);
          expect(calls('undo'), 1);
          expect(engine.lastChannel, 1);
          // The clear is spent: the next Undo is track 3's own.
          engine.undoRestoresClearChannels = {};
          repo.undo(channel: 2);
          expect(calls('undo'), 2);
          expect(engine.lastChannel, 2);
        });

        test("an Undo of the track's own history leaves the clear", () {
          final repo = clearedTrackTwo();
          expect(repo.undo(channel: 2, restoresClear: false), EngineResult.ok);
          expect(calls('undo'), 1);
          expect(engine.lastChannel, 2);
          expect(repo.state.undoableClear, UndoableClear.track);
        });

        test('the state says so, for every surface that shows Undo', () {
          final repo = clearedTrackTwo();
          expect(repo.state.undoableClear, UndoableClear.track);
          expect(repo.state.clearAllUndoable, isFalse);
          expect(repo.state.undoRestoresClear(2), isTrue);
          expect(repo.state.undoRestoresClear(1), isTrue);
          repo.undo(channel: 2);
          expect(repo.state.undoableClear, UndoableClear.none);
          expect(repo.state.undoRestoresClear(2), isFalse);
        });

        test('a layer on the asked track since the clear keeps its own '
            'Undo', () {
          final repo = clearedTrackTwo();
          engine.nextSnapshot = rig([
            take(),
            cleared,
            take(undoDepth: 1, historySeq: 5),
          ]);
          expect(repo.state.editedSinceClear, {2});
          expect(repo.state.undoRestoresClear(2), isFalse);
          repo.undo(channel: 2);
          expect(calls('undo'), 1);
          expect(engine.lastChannel, 2);
          // The clear is still there for the cleared track.
          repo.undo(channel: 1);
          expect(calls('undo'), 2);
          expect(engine.lastChannel, 1);
        });

        test('a Peel since the clear keeps its own Undo, though the undo '
            'depth stays the same', () {
          final repo = clearedTrackTwo();
          engine.nextSnapshot = rig([take(), cleared, take(historySeq: 5)]);
          repo.undo(channel: 2);
          expect(engine.lastChannel, 2);
        });

        test('once the newer edit is undone, the clear is the next Undo', () {
          final repo = clearedTrackTwo();
          // The overdub since the clear was undone: the next Undo on track
          // 3 would take back an edit older than the clear.
          engine.nextSnapshot = rig([take(), cleared, take(redoDepth: 1)]);
          expect(repo.state.undoRestoresClear(2), isTrue);
          repo.undo(channel: 2);
          expect(engine.lastChannel, 1);
        });

        test('a take on a track that was empty at the clear keeps its own '
            'Undo', () {
          final repo = clearedTrackTwo();
          engine.nextSnapshot = rig([take(), cleared, take(), take()]);
          repo.undo(channel: 3);
          expect(engine.lastChannel, 3);
        });

        test('a clear with nothing to restore keeps the last clear', () {
          final repo = clearedTrackTwo()..clear(channel: 3);
          expect(repo.state.undoableClear, UndoableClear.track);
          repo.undo(channel: 2);
          expect(engine.undoChannels, [1]);
        });

        test('a track the Clear all was refused on keeps its own Undo', () {
          engine
            ..undoRestoresClearChannels = {0, 1}
            ..refuseClearChannels = {2};
          final repo = rigOfThree()..clearAll([0, 1, 2]);
          engine.nextSnapshot = rig([cleared, cleared, take()]);
          expect(repo.state.clearAllUndoable, isTrue);
          repo.undo(channel: 2);
          expect(engine.undoChannels, [2]);
          // The rig comes back from a cleared track.
          repo.undo(channel: 1);
          expect(engine.undoChannels, [2, 0, 1]);
        });

        test('the state says which Undo and Redo change more than their own '
            'track (SEG-167)', () {
          engine.undoRestoresClearChannels = {0, 1};
          final repo = rigOfThree()..clearAll([0, 1]);
          expect(repo.state.undoIsTrackOnly(0), isFalse);
          expect(repo.state.redoableClearAll, isEmpty);
          repo.undo(channel: 1);
          engine.redoReclearsChannels = {0, 1};
          expect(repo.state.undoIsTrackOnly(0), isTrue);
          expect(repo.state.redoableClearAll, {0, 1});
          repo.redo(channel: 1);
          expect(repo.state.redoableClearAll, isEmpty);
        });

        test("an older restore point of a track's own does not make the last "
            'clear its own (SEG-167)', () {
          engine.undoRestoresClearChannels = {0, 1};
          final repo = rigOfThree()
            ..clear()
            ..clear(channel: 1);
          engine.nextSnapshot = rig([cleared, cleared, take()]);
          expect(repo.state.undoableClearTracks, {1});
          expect(repo.state.undoIsTrackOnly(0), isFalse);
          expect(repo.state.undoIsTrackOnly(1), isTrue);
        });

        test('a track clear leaves an undone Clear all its grouped Redo', () {
          engine.undoRestoresClearChannels = {0, 1};
          final repo = rigOfThree()
            ..clearAll([0, 1])
            ..undo(channel: 1);
          engine.undoRestoresClearChannels = {0, 1, 2};
          repo.clear(channel: 2);
          engine.redoReclearsChannels = {0, 1};
          final clears = repo.clearCount;
          repo.redo(channel: 1);
          expect(repo.clearCount, clears + 1);
          expect(calls('redo'), 2);
          expect(repo.state.clearAllUndoable, isTrue);
        });

        test('a first take recording at the clear keeps its own Undo once it '
            'ends', () {
          engine
            ..undoRestoresClearChannels = {1}
            ..nextSnapshot = rig([
              take(),
              take(),
              take(state: le.TrackState.recording),
            ]);
          final repo = buildRepo()
            ..startEngine(const EngineConfig())
            ..clear(channel: 1);
          engine.nextSnapshot = rig([take(), cleared, take()]);
          repo.undo(channel: 2);
          expect(engine.undoChannels, [2]);
        });

        test("undoing a track's clear leaves an undone Clear all its grouped "
            'Redo', () {
          engine.undoRestoresClearChannels = {0, 1};
          final repo = rigOfThree()
            ..clearAll([0, 1])
            ..undo(channel: 1);
          engine.undoRestoresClearChannels = {0, 1, 2};
          repo
            ..clear(channel: 2)
            ..undo(channel: 2);
          engine.redoReclearsChannels = {0, 1};
          repo.redo(channel: 1);
          expect(calls('redo'), 2);
        });

        test('a grouped Redo keeps the refused track its own Undo', () {
          engine
            ..undoRestoresClearChannels = {0, 1}
            ..refuseClearChannels = {2};
          final repo = rigOfThree()
            ..clearAll([0, 1, 2])
            ..undo(channel: 1);
          engine.redoReclearsChannels = {0, 1};
          repo.redo(channel: 1);
          engine.nextSnapshot = rig([cleared, cleared, take()]);
          expect(repo.state.clearAllUndoable, isTrue);
          expect(repo.state.undoRestoresClear(2), isFalse);
        });

        test('a clear of a capture that held nothing keeps the clear before '
            'it', () async {
          final repo = clearedTrackTwo();
          // Track 4 is cleared in its first block: the frozen point is still
          // to be filed, then the capture turns out to have held nothing.
          engine.clearRestorePendingChannels = {3};
          repo.clear(channel: 3);
          engine.clearRestorePendingChannels = {};
          await pollHistory(repo);
          expect(repo.state.undoableClear, UndoableClear.track);
          repo.undo(channel: 2);
          expect(engine.undoChannels, [1]);
        });

        test('a clear of a capture whose point lands replaces the clear '
            'before it', () async {
          final repo = clearedTrackTwo();
          engine.clearRestorePendingChannels = {3};
          repo.clear(channel: 3);
          engine
            ..clearRestorePendingChannels = {}
            ..undoRestoresClearChannels = {1, 3};
          await pollHistory(repo);
          repo.undo(channel: 2);
          expect(engine.undoChannels, [3]);
        });

        test('an overdub running on the asked track keeps its own Undo', () {
          final repo = clearedTrackTwo();
          engine.nextSnapshot = rig([
            take(),
            cleared,
            take(state: le.TrackState.overdubbing),
          ]);
          repo.undo(channel: 2);
          expect(engine.lastChannel, 2);
        });

        test("another track's edit does not stop it", () {
          final repo = clearedTrackTwo();
          engine.nextSnapshot = rig([take(undoDepth: 1), cleared, take()]);
          repo.undo(channel: 2);
          expect(engine.lastChannel, 1);
        });

        test('a later clear replaces it as the last clear', () {
          engine.undoRestoresClearChannels = {0, 1};
          final repo = rigOfThree()
            ..clear(channel: 1)
            ..clear();
          engine.nextSnapshot = rig([cleared, cleared, take()]);
          repo.undo(channel: 2);
          expect(calls('undo'), 1);
          expect(engine.lastChannel, 0);
          // Track 2's older point is its own Undo's, not track 3's.
          engine.undoRestoresClearChannels = {1};
          repo.undo(channel: 2);
          expect(engine.lastChannel, 2);
          repo.undo(channel: 1);
          expect(engine.lastChannel, 1);
        });

        test('a fresh take on the cleared track retires it', () {
          final repo = clearedTrackTwo();
          // The engine retires the restore point with the new take.
          engine
            ..undoRestoresClearChannels = {}
            ..nextSnapshot = rig([take(), take(), take()]);
          repo.undo(channel: 2);
          expect(engine.lastChannel, 2);
          expect(repo.state.undoableClear, UndoableClear.none);
        });

        test('a redo of the clear makes it the last clear again', () {
          final repo = clearedTrackTwo()..undo(channel: 2);
          engine.redoReclearsChannels = {1};
          expect(repo.redo(channel: 1), EngineResult.ok);
          expect(calls('redo'), 1);
          expect(repo.state.undoableClear, UndoableClear.track);
          repo.undo(channel: 2);
          expect(calls('undo'), 2);
          expect(engine.lastChannel, 1);
        });

        test('it ends the cleared notice of an earlier Clear all', () {
          // Track 4 was empty at the Clear all and took a take since.
          engine.undoRestoresClearChannels = {0, 1, 2};
          final repo = rigOfThree()..clearAll([0, 1, 2]);
          expect(repo.state.clearAllUndoable, isTrue);
          engine.undoRestoresClearChannels = {0, 1, 2, 3};
          repo.clear(channel: 3);
          expect(repo.state.clearAllUndoable, isFalse);
          expect(repo.state.undoableClear, UndoableClear.track);
        });

        test('undoClearAll restores each point once after it', () {
          engine.undoRestoresClearChannels = {0, 1};
          final repo = rigOfThree()
            ..clear()
            ..clear(channel: 1);
          engine.nextSnapshot = rig([cleared, cleared, take()]);
          expect(repo.undoClearAll(), EngineResult.ok);
          expect(calls('undo'), 2);
          expect(engine.undoChannels, [0, 1]);
        });
      });

      test('only takes the clear can give back are members, by the '
          "engine's own account", () {
        // Track 1 had nothing to restore: no point filed, none pending.
        engine
          ..nextSnapshot = _playingTracksSnapshot(3, emptyRedoOnly: {1})
          ..undoRestoresClearChannels = {0, 2};
        final repo = buildRepo()
          ..startEngine(const EngineConfig())
          ..clearAll([0, 1, 2]);
        expect(calls('clearUndoable'), 3); // erased all the same
        repo.undo();
        expect(calls('undo'), 2);
      });

      test('a frozen member is a member from the clear: the grouped undo '
          'waits for every point before restoring any member', () async {
        // Track 1 was capturing: its point is filed a block after the clear.
        engine
          ..undoRestoresClearChannels = {0, 2}
          ..clearRestorePendingChannels = {1};
        final repo = rigOfThree()
          ..clearAll([0, 1, 2])
          ..undo();
        expect(
          calls('undo'),
          0,
        ); // No partial group before all lengths are known.
        // The point lands: the next poll takes the waiting tap.
        engine
          ..undoRestoresClearChannels = {0, 1, 2}
          ..clearRestorePendingChannels = {};
        await pollHistory(repo);
        expect(calls('undo'), 3);
        expect(engine.lastChannel, 2);
      });

      test('a frozen member whose capture held nothing is forgotten by the '
          'waiting tap before the other members are restored', () async {
        engine
          ..undoRestoresClearChannels = {0, 2}
          ..clearRestorePendingChannels = {1};
        final repo = rigOfThree()
          ..clearAll([0, 1, 2])
          ..undo();
        expect(calls('undo'), 0);
        // Reported void: no point, no longer pending.
        engine.clearRestorePendingChannels = {};
        await pollHistory(repo);
        expect(calls('undo'), 2); // nothing to take
        // The redo re-clears the two that came back, as one.
        engine.redoReclearsChannels = {0, 2};
        expect(repo.redo(channel: 2), EngineResult.ok);
        expect(calls('redo'), 2);
      });

      test('redo cancels the entire waiting grouped undo', () async {
        engine
          ..undoRestoresClearChannels = {0, 2}
          ..clearRestorePendingChannels = {1};
        final repo = rigOfThree()
          ..clearAll([0, 1, 2])
          ..undo();
        expect(calls('undo'), 0);
        expect(repo.redo(channel: 2), EngineResult.ok);
        expect(calls('redo'), 0);

        // Completion after cancellation cannot restore a track by itself.
        engine
          ..clearRestorePendingChannels = {}
          ..undoRestoresClearChannels = {0, 1, 2};
        await pollHistory(repo);
        expect(calls('undo'), 0);
        repo.undo();
        expect(calls('undo'), 3);
      });

      test('pending members retain chains and group membership through '
          'repeated clear, undo, redo, and undo', () {
        engine
          ..undoRestoresClearChannels = {0, 2}
          ..clearRestorePendingChannels = {1};
        final repo = rigOfThree();
        final effects = [
          BuiltInEffect(type: TrackEffectType.drive),
          BuiltInEffect(type: TrackEffectType.delay),
          BuiltInEffect(type: TrackEffectType.reverb),
        ];
        for (var channel = 0; channel < 3; channel++) {
          repo
            ..setLaneEffects(
              channel: channel,
              lane: 0,
              effects: [effects[channel]],
            )
            ..setLaneChainEnabled(channel: channel, lane: 0, enabled: false)
            ..setLaneChainMeta(
              channel: channel,
              lane: 0,
              inheritedFrom: [channel],
            );
        }
        final saved = [
          for (var channel = 0; channel < 3; channel++)
            List<TrackEffect>.of(repo.laneEffects(channel, 0)),
        ];
        repo
          ..clearAll([0, 1, 2])
          ..undo();
        expect(calls('undo'), 0);
        engine.redoReclearsChannels = {0, 2};
        repo.redo(channel: 2);
        expect(calls('redo'), 0);
        expect(repo.laneEffects(1, 0), isEmpty);
        engine
          ..clearRestorePendingChannels = {}
          ..undoRestoresClearChannels = {0, 1, 2};
        repo.undo(channel: 1);
        expect(calls('undo'), 3);
        void expectChains() {
          for (var channel = 0; channel < 3; channel++) {
            expect(repo.laneEffects(channel, 0), saved[channel]);
            expect(repo.laneChainEnabled(channel, 0), isFalse);
            expect(repo.laneChainInheritedFrom(channel, 0), [channel]);
          }
        }

        expectChains();
        engine.redoReclearsChannels = {0, 1, 2};
        repo
          ..redo()
          ..undo(channel: 2);
        expect(calls('redo'), 3);
        expect(calls('undo'), 6);
        expectChains();
      });

      test('an incompatible group leaves every take and chain cleared '
          'until a compatible retry', () async {
        engine.undoRestoresClearChannels = {0, 1, 2};
        final repo = rigOfThree();
        final notices = <RecoveryRefusal>[];
        final subscription = repo.recoveryRefusals.listen(notices.add);
        addTearDown(subscription.cancel);
        repo
          ..setLaneEffects(
            channel: 1,
            lane: 0,
            effects: [BuiltInEffect(type: TrackEffectType.delay)],
          )
          ..setLaneMute(channel: 1, lane: 0, muted: true)
          ..clearAll([2, 0, 1]);
        engine.nextHistoryModeGate = le.EngineResult.modeMismatch;
        expect(repo.undo(channel: 2), EngineResult.modeMismatch);
        await Future<void>.delayed(Duration.zero);
        expect(calls('undo'), 0);
        expect(engine.historyModeGateCalls, [(channels: 7, redo: false)]);
        expect(repo.laneEffects(1, 0), isEmpty);
        expect(notices.single.action, RecoveryAction.undo);
        expect(notices.single.result, EngineResult.modeMismatch);

        // A mode change permits the same history operation; it was not spent.
        engine.nextHistoryModeGate = le.EngineResult.ok;
        expect(repo.undo(channel: 1), EngineResult.ok);
        expect(calls('undo'), 3);
        expect(engine.lastChannel, 2);
        expect(repo.laneEffects(1, 0), hasLength(1));
        repo
          ..stopEngine()
          ..startEngine(const EngineConfig());
        expect(engine.laneMute[(1, 0)], isTrue);
      });

      test(
        'a frozen group is checked only when its final length lands',
        () async {
          engine
            ..undoRestoresClearChannels = {0, 2}
            ..clearRestorePendingChannels = {1}
            ..nextHistoryModeGate = le.EngineResult.modeMismatch;
          final repo = rigOfThree()
            ..clearAll([0, 1, 2])
            ..undo();
          expect(engine.historyModeGateCalls, isEmpty);
          expect(calls('undo'), 0);
          engine
            ..clearRestorePendingChannels = {}
            ..undoRestoresClearChannels = {0, 1, 2};
          await pollHistory(repo);
          expect(engine.historyModeGateCalls, [(channels: 7, redo: false)]);
          expect(calls('undo'), 0);
          engine.nextHistoryModeGate = le.EngineResult.ok;
          expect(repo.undo(), EngineResult.ok);
          expect(calls('undo'), 3);
        },
      );

      test('a refused grouped redo keeps all restored chains and its '
          'whole-group retry', () {
        engine.undoRestoresClearChannels = {0, 1, 2};
        final repo = rigOfThree()
          ..setLaneEffects(
            channel: 2,
            lane: 0,
            effects: [BuiltInEffect(type: TrackEffectType.reverb)],
          )
          ..clearAll([0, 1, 2])
          ..undo();
        engine
          ..redoReclearsChannels = {0, 1, 2}
          ..nextHistoryModeGate = le.EngineResult.notReady;
        expect(repo.redo(channel: 1), EngineResult.notReady);
        expect(calls('redo'), 0);
        expect(engine.historyModeGateCalls.last, (channels: 7, redo: true));
        expect(repo.laneEffects(2, 0), hasLength(1));
        engine.nextHistoryModeGate = le.EngineResult.ok;
        expect(repo.redo(channel: 2), EngineResult.ok);
        expect(calls('redo'), 3);
        expect(repo.laneEffects(2, 0), isEmpty);
      });

      test('a frozen member is a member once its point is filed', () {
        engine
          ..undoRestoresClearChannels = {0, 2}
          ..clearRestorePendingChannels = {1};
        final repo = rigOfThree()..clearAll([0, 1, 2]);
        engine
          ..undoRestoresClearChannels = {0, 1, 2}
          ..clearRestorePendingChannels = {};
        repo.undo(channel: 1);
        expect(calls('undo'), 3);
      });

      test('an undo tapped at a single frozen clear restores the chains '
          'the clear emptied', () async {
        engine.nextSnapshot = _playingTracksSnapshot(3);
        final repo = buildRepo()
          ..startEngine(const EngineConfig())
          ..setLaneEffects(
            channel: 1,
            lane: 0,
            effects: [BuiltInEffect(type: TrackEffectType.drive)],
          );
        engine.clearRestorePendingChannels = {1};
        repo.clear(channel: 1);
        expect(repo.laneEffects(1, 0), isEmpty);
        repo.undo(channel: 1);
        expect(calls('undo'), 0); // held until the point lands
        expect(repo.laneEffects(1, 0), isEmpty);
        engine
          ..clearRestorePendingChannels = {}
          ..undoRestoresClearChannels = {1};
        await pollHistory(repo);
        expect(calls('undo'), 1);
        expect(repo.laneEffects(1, 0), hasLength(1));
      });

      test('a waiting tap on a capture that held nothing restores no chain '
          'onto the empty track', () async {
        engine.nextSnapshot = _playingTracksSnapshot(3);
        final repo = buildRepo()
          ..startEngine(const EngineConfig())
          ..setLaneEffects(
            channel: 1,
            lane: 0,
            effects: [BuiltInEffect(type: TrackEffectType.drive)],
          );
        engine.clearRestorePendingChannels = {1};
        repo
          ..clear(channel: 1)
          ..undo(channel: 1);
        engine.clearRestorePendingChannels = {}; // void: no point filed
        await pollHistory(repo);
        expect(calls('undo'), 0);
        expect(repo.laneEffects(1, 0), isEmpty);
      });

      test('a frozen capture is remembered audible: its lane mutes do not '
          'come back with the take', () async {
        engine.nextSnapshot = _playingTracksSnapshot(3);
        final repo = buildRepo()
          ..startEngine(const EngineConfig())
          ..setLaneEffects(
            channel: 1,
            lane: 0,
            effects: [BuiltInEffect(type: TrackEffectType.drive)],
          )
          ..setLaneMute(channel: 1, lane: 0, muted: true);
        engine.clearRestorePendingChannels = {1};
        repo
          ..clear(channel: 1)
          ..undo(channel: 1);
        engine
          ..clearRestorePendingChannels = {}
          ..undoRestoresClearChannels = {1};
        await pollHistory(repo);
        expect(calls('undo'), 1);
        engine.laneMute.clear();
        repo
          ..stopEngine()
          ..startEngine(const EngineConfig());
        expect(engine.laneMute[(1, 0)] ?? false, isFalse);
      });

      test('a frozen member whose capture held nothing leaves the group '
          'without ending it', () {
        // Track 1 was a take with nothing captured yet: pending at the
        // clear, then reported void (no point, no longer pending).
        engine
          ..undoRestoresClearChannels = {0, 2}
          ..clearRestorePendingChannels = {1};
        final repo = rigOfThree()..clearAll([0, 1, 2]);
        engine.clearRestorePendingChannels = {};
        repo.undo(channel: 2);
        expect(calls('undo'), 2); // tracks 0 and 2, as one
      });

      test('a polled retired member cannot re-form a cleared group', () async {
        engine.undoRestoresClearChannels = {0, 1, 2};
        final repo = rigOfThree();
        final subscription = repo.looperState.listen((_) {});
        addTearDown(subscription.cancel);
        await Future<void>.delayed(Duration.zero);
        repo.clearAll([0, 1, 2]);
        engine.undoRestoresClearChannels = {0, 2};
        ticker.add(null);
        await Future<void>.delayed(Duration.zero);
        expect(calls('undo'), 0);
        engine.undoRestoresClearChannels = {0, 1, 2};
        expect(repo.undo(channel: 1), EngineResult.ok);
        expect(calls('undo'), 1);
        expect(engine.lastChannel, 1);
      });

      test('a single clear ends the group and is the last clear (#1707)', () {
        engine.undoRestoresClearChannels = {0, 1, 2};
        final repo = rigOfThree()
          ..clearAll([0, 1])
          ..clear(channel: 2);
        engine.nextSnapshot = _playingTracksSnapshot(
          3,
          clearRestore: {0, 1, 2},
        );
        expect(repo.undo(channel: 1), EngineResult.ok);
        expect(calls('undo'), 1);
        expect(engine.lastChannel, 2);
        // The Clear all's members are their own Undo's now.
        expect(repo.undo(channel: 1), EngineResult.ok);
        expect(calls('undo'), 2);
        expect(engine.lastChannel, 1);
      });

      test('undoClearAll restores the intact group, else each restore '
          'point on its own', () {
        engine
          ..nextSnapshot = _playingTracksSnapshot(3)
          ..undoRestoresClearChannels = {0, 1, 2};
        final repo = buildRepo()
          ..startEngine(const EngineConfig())
          ..clearAll([0, 1, 2]);
        expect(repo.undoClearAll(), EngineResult.ok);
        expect(calls('undo'), 3);

        // A group the engine partly retired: the state reports two restore
        // points, and both come back on their own.
        engine
          ..nextSnapshot = _playingTracksSnapshot(3, clearRestore: {0, 2})
          ..undoRestoresClearChannels = {0, 2};
        repo.clearAll([0, 1, 2]);
        engine.undoRestoresClearChannels = {0}; // 2's point retired
        expect(repo.undoClearAll(), EngineResult.ok);
        expect(calls('undo'), 5);
      });

      test('redo after the grouped undo re-clears the group, doing the '
          "clear's own bookkeeping", () {
        engine.undoRestoresClearChannels = {0, 1};
        final repo = rigOfThree()
          ..clearAll([0, 1])
          ..undo();
        // Every member's next redo is the re-clear: the group re-clears.
        engine.redoReclearsChannels = {0, 1};
        expect(repo.redo(channel: 1), EngineResult.ok);
        expect(calls('redo'), 2);
        expect(repo.undo(channel: 1), EngineResult.ok);
        expect(calls('undo'), 4);
      });

      test('a member whose next redo is a layer stands the group down', () {
        engine.undoRestoresClearChannels = {0, 1};
        final repo = rigOfThree()
          ..clearAll([0, 1])
          ..undo();
        engine.redoReclearsChannels = {1}; // track 0 peeled a layer since
        expect(repo.redo(channel: 1), EngineResult.ok);
        expect(calls('redo'), 1); // track 1's own redo only
        expect(repo.undo(channel: 1), EngineResult.ok);
        expect(calls('undo'), 3); // only track 1 joins the prior two undos
      });

      test('a fresh clear all replaces the group', () {
        engine.undoRestoresClearChannels = {0, 1, 2};
        rigOfThree()
          ..clearAll([0])
          ..clearAll([1, 2])
          ..undo(channel: 1);
        expect(calls('undo'), 2);
      });
    });

    test('projects multiple tracks with their channel indices', () {
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        masterLengthFrames: 48000,
        tracks: [
          TrackSnapshot(
            state: le.TrackState.playing,
            volume: 1,
            muted: false,
            lengthFrames: 48000,
            undoDepth: 0,
            rms: 0,
            peak: 0,
          ),
          TrackSnapshot(
            state: le.TrackState.overdubbing,
            volume: 0.5,
            muted: true,
            lengthFrames: 48000,
            undoDepth: 1,
            rms: 0,
            peak: 0,
          ),
        ],
      );
      final state = buildRepo().state;
      expect(state.tracks, hasLength(2));
      expect(state.tracks[0].channel, 0);
      expect(state.tracks[1].channel, 1);
      expect(state.tracks[1].state, TrackState.overdubbing);
      expect(state.tracks[1].muted, isTrue);
      expect(state.hasContent, isTrue);
    });

    test('maps a per-lane snapshot into Track.lanes', () {
      engine
        ..nextSnapshot = const EngineSnapshot(
          isRunning: true,
          sampleRate: 48000,
          bufferFrames: 128,
          framesProcessed: 0,
          xrunCount: 0,
          inputRms: 0,
          inputPeak: 0,
          outputRms: 0,
          latencyState: le.LatencyState.idle,
          measuredLatencyMs: -1,
          masterLengthFrames: 48000,
          tracks: [
            TrackSnapshot(
              state: le.TrackState.playing,
              volume: 1,
              muted: false,
              lengthFrames: 48000,
              undoDepth: 0,
              rms: 0,
              peak: 0,
              lanes: [
                LaneSnapshot(
                  inputChannel: 0,
                  outputMask: 0x1,
                  volume: 0.8,
                  muted: false,
                  lengthFrames: 48000,
                  rms: 0.2,
                  peak: 0.4,
                ),
                LaneSnapshot(
                  inputChannel: 1,
                  outputMask: 0x2,
                  volume: 0.5,
                  muted: true,
                  lengthFrames: 48000,
                  rms: 0,
                  peak: 0,
                ),
              ],
            ),
          ],
        )
        // Remembered lane-1 effects are attached to the projected lane.
        ..startResult = le.EngineResult.ok;
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          channel: 0,
          lane: 1,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        );

      final track = repo.state.tracks[0];
      expect(track.lanes, hasLength(2));
      expect(track.lanes[0].inputChannel, 0);
      expect(track.lanes[0].outputMask, 0x1);
      expect(track.lanes[0].volume, closeTo(1, 1e-6));
      expect(track.lanes[0].effects, isEmpty);
      expect(track.lanes[1].inputChannel, 1);
      expect(track.lanes[1].muted, isTrue);
      expect(
        (track.lanes[1].effects.single as BuiltInEffect).type,
        TrackEffectType.drive,
      );
    });

    test('projects a track loop multiple', () {
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        masterLengthFrames: 48000,
        tracks: [
          TrackSnapshot(
            state: le.TrackState.playing,
            volume: 1,
            muted: false,
            lengthFrames: 96000,
            undoDepth: 0,
            rms: 0,
            peak: 0,
            multiple: 2,
          ),
        ],
      );
      final track = buildRepo().state.tracks.first;
      expect(track.multiple, 2);
      expect(track.isMultiple, isTrue);
      expect(track.lengthFrames, 96000);
      expect(track.syncDivisor, 0);
    });

    test('projects a Sync division from the snapshot (#1168)', () {
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        masterLengthFrames: 48000,
        tracks: [
          TrackSnapshot(
            state: le.TrackState.playing,
            volume: 1,
            muted: false,
            lengthFrames: 12000,
            undoDepth: 1,
            rms: 0,
            peak: 0,
            syncDivisor: 4,
          ),
        ],
      );
      final track = buildRepo().state.tracks.first;
      expect(track.syncDivisor, 4);
      expect(track.multiple, 1);
    });

    test('initial snapshot projects an empty looper', () {
      final repo = buildRepo();
      final state = repo.state;
      expect(state.track.state, TrackState.empty);
      expect(state.track.hasContent, isFalse);
      expect(state.transport.hasLoop, isFalse);
    });

    test('projects the excluded input mask onto EngineStatus', () {
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        inputChannels: 2,
        outputChannels: 2,
        excludedInputMask: 0x2,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
      );
      expect(buildRepo().state.status.excludedInputMask, 0x2);
    });

    test('projects the clip mask onto EngineStatus', () {
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        inputChannels: 4,
        outputChannels: 2,
        inputClipMask: 0x5,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
      );
      final status = buildRepo().state.status;
      expect(status.inputClipMask, 0x5);
      expect(status.isInputHot(0), isTrue);
      expect(status.isInputHot(1), isFalse);
      expect(status.isInputHot(2), isTrue);
      expect(status.isInputHot(-1), isFalse);
    });

    test('projects fx added latency onto EngineStatus (frames + ms)', () {
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: true,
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
        fxAddedLatencyFrames: 1024,
      );
      final status = buildRepo().state.status;
      expect(status.fxAddedLatencyFrames, 1024);
      expect(status.fxAddedLatencyMs, closeTo(1024 * 1000 / 48000, 1e-9));
    });

    test('exposes the callback telemetry as a pull, not on the state', () {
      // A 64-frame period at 96 kHz — the appliance's real configuration, and
      // the one #722's clicks were characterised on. The armed window is worse
      // than the session as a whole: exactly the reading this is here to make
      // legible.
      engine.nextCallbackTelemetry = const CallbackTelemetry(
        budgetUs: 666,
        session: le.CallbackWindowStats(
          calls: 360000,
          periods: 90000,
          latePeriods: 12,
          gapEvents: 4,
          maxUs: 1900,
          meanUs: 140,
          maxGapUs: 4100,
          buckets: [80000, 9000, 800, 100, 50, 30, 8, 12],
          xruns: [4, 1, 0, 0],
        ),
        armed: le.CallbackWindowStats(
          calls: 120000,
          periods: 30000,
          latePeriods: 11,
          gapEvents: 4,
          maxUs: 1900,
          meanUs: 210,
          maxGapUs: 4100,
          buckets: [20000, 8000, 900, 50, 20, 10, 9, 11],
          xruns: [4, 1, 0, 0],
        ),
      );
      final telemetry = buildRepo().readCallbackTelemetry();

      // The session window, every dropout kind added up.
      expect(
        telemetry,
        const CallbackWindowStats(latePeriods: 12, gapEvents: 4, xrunTotal: 5),
      );
    });

    test('telemetry never reaches LooperState, so the dedupe still holds', () {
      // The regression this guards: these counters tick on every audio
      // callback, so if they rode EngineStatus no two projections could ever
      // compare equal — `looperState`'s `next == _last` gate would be
      // permanently defeated and an IDLE rig would re-broadcast its whole
      // state (every track, lane and effect) on every poll tick. That is CPU
      // pressure invented by the instrument that exists to find CPU pressure.
      //
      // Mutating the fake's telemetry and asserting `repo.state` is unchanged
      // cannot fail — the projection never reads that field, precisely because
      // the defence is STRUCTURAL. So this is a golden over the field set of
      // `EngineStatus`, the only carrier of engine health inside `LooperState`:
      // it fails loudly the day a field is added, and whoever adds one has to
      // say in the diff whether it moves at callback rate.
      const expectedFields = <String>{
        'deviceName',
        'sampleRate',
        'bufferFrames',
        'inputChannels',
        'outputChannels',
        'latencyState',
        'measuredLatencyMs',
        'xrunCount',
        'isConnected',
        'devicePresent',
        'excludedInputMask',
        'inputClipMask',
        'recordOffsetFrames',
        'fxAddedLatencyFrames',
        // Set once per reconnect, cleared by the next deliberate start: it
        // moves at human pace, like a dropout count, never per callback.
        'reopen',
        // Set by a warm start or a reconnect and cleared by the switch to the
        // player's config (#1533): once or twice per start, never per callback.
        'warmingUp',
        // Set when an open owes its record offset and cleared when the audio
        // setup sets it (#1541): once per start or apply.
        'recordOffsetOwed',
      };

      final actual = _declaredFinalFields(
        'lib/src/models/engine_status.dart',
        'EngineStatus extends Equatable',
      );
      expect(
        actual,
        expectedFields,
        reason:
            'EngineStatus gained or lost a field. Anything that moves at '
            'audio-callback rate must stay off it — read it through '
            'LooperRepository.readCallbackTelemetry() instead, which is a '
            'method precisely so it does not read like cheap state. If the '
            'new field moves at human pace (like xrunCount), add it above.',
      );
      expect(
        actual.where(
          (f) =>
              f.contains('latePeriod') ||
              f.contains('gapEvent') ||
              f.contains('telemetry') ||
              f.contains('Telemetry'),
        ),
        isEmpty,
      );

      // And the pull still reports the fresh numbers the state does not carry.
      final repo = buildRepo();
      engine.nextCallbackTelemetry = const CallbackTelemetry(
        budgetUs: 666,
        session: le.CallbackWindowStats(periods: 1000000, latePeriods: 99),
        armed: le.CallbackWindowStats(periods: 999, latePeriods: 42),
      );
      expect(repo.readCallbackTelemetry().latePeriods, 99);
    });

    test('telemetry defaults to nothing measured', () {
      expect(buildRepo().readCallbackTelemetry(), const CallbackWindowStats());
    });

    test('reads the frames processed fresh from the engine', () {
      final repo = buildRepo();
      engine.nextSnapshot = engine.nextSnapshot.copyWith(framesProcessed: 480);
      expect(repo.readFramesProcessed(), 480);
      engine.nextSnapshot = engine.nextSnapshot.copyWith(framesProcessed: 960);
      expect(repo.readFramesProcessed(), 960);
    });
  });

  group('looperState stream', () {
    test('a state published as a listener subscribes reaches it', () async {
      // The listener kept the state it was handed until the next change, so
      // the pedals saw an empty rig and Clear all refused (SEG-294).
      engine.nextSnapshot = _playingTracksSnapshot(0);
      final repo = buildRepo();
      addTearDown(repo.dispose);
      final first = repo.looperState.listen((_) {});
      addTearDown(first.cancel);
      await Future<void>.delayed(Duration.zero);

      final states = <LooperState>[];
      final late = repo.looperState.listen(states.add);
      addTearDown(late.cancel);
      engine.nextSnapshot = _playingTracksSnapshot(3);
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      expect(
        [
          for (final state in states)
            state.tracks.where((track) => track.hasContent).length,
        ],
        [0, 3],
      );
    });

    test(
      'a level-only poll moves the meters and leaves the state alone',
      () async {
        // Levels change on every poll while any signal flows; inside
        // LooperState they rebuilt every surface at idle (#1301).
        engine.nextSnapshot = _playingAt(24000, peak: 0.1);
        final repo = buildRepo();
        addTearDown(repo.dispose);
        final states = <LooperState>[];
        final levels = <MeterLevels>[];
        // The levels first: the state's first listener starts the poll.
        final levelSub = repo.meterLevels.listen(levels.add);
        final stateSub = repo.looperState.listen(states.add);
        addTearDown(stateSub.cancel);
        addTearDown(levelSub.cancel);
        await Future<void>.delayed(Duration.zero);

        engine.nextSnapshot = _playingAt(24000, peak: 0.9);
        ticker.add(null);
        await Future<void>.delayed(Duration.zero);

        // An unchanged following poll publishes nothing on either stream.
        ticker.add(null);
        await Future<void>.delayed(Duration.zero);

        expect(states, hasLength(1));
        expect(levels.map((l) => l.track(0).peak), [0.1, 0.9]);
        expect(repo.meters.track(0).peak, 0.9);
      },
    );

    test('a playhead-only poll moves the playhead and leaves the state '
        'alone', () async {
      // A playing track's position changes on every poll; inside LooperState
      // it re-ran every listener of the state while a loop played (#1563).
      engine.nextSnapshot = _playingAt(24000);
      final repo = buildRepo();
      addTearDown(repo.dispose);
      final states = <LooperState>[];
      final playheads = <Playhead>[];
      // The playheads first: the state's first listener starts the poll.
      final playheadSub = repo.playheads.listen(playheads.add);
      final stateSub = repo.looperState.listen(states.add);
      addTearDown(stateSub.cancel);
      addTearDown(playheadSub.cancel);
      await Future<void>.delayed(Duration.zero);

      engine.nextSnapshot = _playingAt(48000);
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      // An unchanged following poll publishes nothing on either stream.
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      expect(states, hasLength(1));
      expect(playheads.map((p) => p.track(0)), [0.25, 0.5]);
      expect(playheads.map((p) => p.loop), [0.25, 0.5]);
      expect(repo.playhead.track(0), 0.5);
      expect(repo.playhead.track(99), 0, reason: 'no such track');
    });

    test('a poll that moves the state and the playhead publishes the state '
        'first', () async {
      engine.nextSnapshot = _playingAt(
        4800,
        state: le.TrackState.recording,
        lengthFrames: 4800,
      );
      final repo = buildRepo();
      addTearDown(repo.dispose);
      final order = <String>[];
      final stateSub = repo.looperState.listen((_) => order.add('state'));
      final playheadSub = repo.playheads.listen((_) => order.add('playhead'));
      addTearDown(stateSub.cancel);
      addTearDown(playheadSub.cancel);
      await Future<void>.delayed(Duration.zero);
      order.clear();

      // The take closes and plays on: new track facts and a moving playhead.
      engine.nextSnapshot = _playingAt(24000);
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      expect(order, ['state', 'playhead']);
    });

    test(
      'a state published between polls brings its playhead with it',
      () async {
        engine.nextSnapshot = _playingAt(24000);
        final repo = buildRepo();
        addTearDown(repo.dispose);
        final sub = repo.looperState.listen((_) {});
        addTearDown(sub.cancel);
        await Future<void>.delayed(Duration.zero);

        // A take toward a target has begun when an edit republishes the state.
        engine.nextSnapshot = _playingAt(
          2000,
          state: le.TrackState.recording,
          lengthFrames: 2000,
          captureFrames: 2000,
          captureTargetFrames: 8000,
          masterLengthFrames: 0,
        );
        repo.setTimeSignature(3, 4);

        expect(repo.lastState.tracks.first.state, TrackState.recording);
        expect(
          repo.playhead.capture(0),
          const TakeCapture(frames: 2000, targetFrames: 8000),
        );
      },
    );

    test('the playhead reads 0 for a first take with no target and an '
        'empty track', () async {
      // While the first take records, the engine reports the growing write
      // head as both position and length, and there is no master yet.
      engine.nextSnapshot = _playingAt(
        4800,
        state: le.TrackState.recording,
        lengthFrames: 4800,
        masterLengthFrames: 0,
      );
      final repo = buildRepo();
      addTearDown(repo.dispose);
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero);

      expect(repo.playhead.track(0), 0);
      expect(repo.playhead.track(1), 0);
      expect(repo.playhead.capture(0), TakeCapture.none);
    });

    test('a recording take toward a target reports its share of it, and '
        'its capture (#1936)', () async {
      engine.nextSnapshot = _playingAt(
        4800,
        state: le.TrackState.recording,
        lengthFrames: 4800,
        captureFrames: 2000,
        captureTargetFrames: 8000,
        masterLengthFrames: 0,
      );
      final repo = buildRepo();
      addTearDown(repo.dispose);
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero);

      expect(repo.playhead.track(0), 0.25);
      expect(
        repo.playhead.capture(0),
        const TakeCapture(frames: 2000, targetFrames: 8000),
      );
      expect(repo.playhead.capture(1), TakeCapture.none);

      // The take closes: the capture goes, the playhead is the play position.
      engine.nextSnapshot = _playingAt(24000);
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      expect(repo.playhead.capture(0), TakeCapture.none);
      expect(repo.playhead.track(0), 0.25);
    });

    test('a take over a running master reads the loop position, not its '
        'share from the press', () async {
      // Track 2 pressed at half way through a 96000-frame master: the
      // engine's write head starts at the master position and adds a whole
      // loop each lap.
      engine.nextSnapshot = _playingAt(
        48000 + 24000,
        state: le.TrackState.recording,
        lengthFrames: 72000,
        captureFrames: 24000,
        captureTargetFrames: 96000,
      );
      final repo = buildRepo();
      addTearDown(repo.dispose);
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero);

      expect(repo.playhead.track(0), 0.75);
      expect(
        repo.playhead.capture(0),
        const TakeCapture(
          frames: 24000,
          targetFrames: 96000,
          loopFrames: 96000,
          placeFrames: 72000,
        ),
      );

      // Toward a target the take wraps at it.
      engine.nextSnapshot = _playingAt(
        96000 + 12000,
        state: le.TrackState.recording,
        lengthFrames: 108000,
        captureFrames: 60000,
        captureTargetFrames: 96000,
      );
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      expect(repo.playhead.track(0), 0.125);

      // A take with no target (Sync) spans two loops past the loop top, as
      // its waveform does.
      engine.nextSnapshot = _playingAt(
        96000 + 12000,
        state: le.TrackState.recording,
        lengthFrames: 108000,
        captureFrames: 60000,
      );
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      expect(repo.playhead.track(0), 0.5625);
    });

    group("a recording take's shape (#1936)", () {
      Future<LooperRepository> recording({required int target}) async {
        engine
          ..visual = Float32List.fromList(List.filled(512, 0.5))
          ..nextSnapshot = _playingAt(
            4800,
            state: le.TrackState.recording,
            lengthFrames: 4800,
            captureFrames: 4800,
            captureTargetFrames: target,
            captureVizPoints: 19,
          );
        final repo = buildRepo();
        addTearDown(repo.dispose);
        final sub = repo.looperState.listen((_) {});
        addTearDown(sub.cancel);
        await Future<void>.delayed(Duration.zero);
        return repo;
      }

      test('is every bucket toward a target', () async {
        final repo = await recording(target: 8000);
        expect(repo.readTrackWaveform(0), hasLength(512));
      });

      test('is the drawn buckets without one', () async {
        final repo = await recording(target: 0);
        expect(repo.readTrackWaveform(0), hasLength(19));
      });
    });

    test('meters carry the master, input, monitor and output levels', () async {
      engine.nextSnapshot = _playingSnapshot.copyWith(
        outputPeak: 0.5,
        inputPeaks: [0.25, 0.125],
        monitorPeaks: [0, 0.2],
        outputPeaks: [0.5, 0.4, 0, 0],
      );
      final repo = buildRepo();
      addTearDown(repo.dispose);
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero);

      final meters = repo.meters;
      expect(meters.outputPeak, 0.5);
      expect(meters.inputPeak(1), 0.125);
      expect(meters.monitorPeak(1), 0.2);
      expect(meters.monitorPeak(5), 0);
      expect(meters.outputChannelPeak(1), 0.4);
      // Out of range reads as silence rather than throwing.
      expect(meters.inputPeak(7), 0);
      expect(meters.track(99), TrackLevels.silent);
    });

    test("a track's input level is its lanes' input after the trim "
        '(#1936)', () async {
      engine.nextSnapshot = _laneSnapshot.copyWith(inputPeaks: [0.5, 0.9]);
      final repo = buildRepo();
      addTearDown(repo.dispose);
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero);

      // The lane records input 0; input 1 is louder and not its own.
      expect(repo.meters.track(0).input, 0.5);
      // A track with no lane input reads silence.
      expect(repo.meters.track(1).input, 0);

      repo.setInputTrimDb(input: 0, db: -6);
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      expect(
        repo.meters.track(0).input,
        closeTo(0.5 * inputTrimGainOfDb(-6), 1e-6),
      );
    });

    test('emits a projected state on each tick, distinctly', () async {
      final repo = buildRepo();
      final emitted = <LooperState>[];
      final sub = repo.looperState.listen(emitted.add);
      addTearDown(sub.cancel);

      // onListen polls once (initial/empty).
      await Future<void>.delayed(Duration.zero);

      engine.nextSnapshot = _playingSnapshot;
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      // A tick with no change does not emit again.
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      expect(emitted, hasLength(2));
      expect(emitted.first.track.state, TrackState.empty);
      expect(emitted.last.track.state, TrackState.playing);
    });

    test('a late subscriber immediately receives the current state', () async {
      final repo = buildRepo();

      // A first listener drives the engine to a steady playing state.
      engine.nextSnapshot = _playingSnapshot;
      final first = repo.looperState.listen((_) {});
      addTearDown(first.cancel);
      await Future<void>.delayed(Duration.zero);

      // A second listener that subscribes afterwards must get the current
      // state right away, without waiting for the next change.
      LooperState? lateState;
      final second = repo.looperState.listen((s) => lateState = s);
      addTearDown(second.cancel);
      await Future<void>.delayed(Duration.zero);

      expect(lateState, isNotNull);
      expect(lateState!.track.state, TrackState.playing);
    });

    test('a lane fx param change re-emits the projected state', () async {
      // Regression: setLaneEffectParam mutated the stored chain list in place,
      // but _project hands that same list to the emitted state by reference —
      // so the last-emitted state was retroactively mutated and the poll's
      // next == _last diff suppressed the update (UI never refreshed).
      const snapshot = EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        masterLengthFrames: 48000,
        tracks: [
          TrackSnapshot(
            state: le.TrackState.playing,
            volume: 1,
            muted: false,
            lengthFrames: 48000,
            undoDepth: 0,
            rms: 0,
            peak: 0,
            lanes: [
              LaneSnapshot(
                inputChannel: 0,
                outputMask: 0x1,
                volume: 1,
                muted: false,
                lengthFrames: 48000,
                rms: 0,
                peak: 0,
              ),
            ],
          ),
        ],
      );
      // Explicit params (length >= 3) so the index-2 tweak below is valid
      // regardless of any effect's default-param count.
      final repo = buildRepo()
        ..setLaneEffects(
          channel: 0,
          lane: 0,
          effects: [
            BuiltInEffect(
              type: TrackEffectType.delay,
              params: const [0.3, 0.4, 0.5, 0],
            ),
          ],
        );
      engine.nextSnapshot = snapshot;

      final emitted = <LooperState>[];
      final sub = repo.looperState.listen(emitted.add);
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero); // initial poll
      ticker.add(null); // steady — must not re-emit
      await Future<void>.delayed(Duration.zero);
      final settled = emitted.length;

      // A live param tweak (index 2): no structural edit. It must re-emit
      // immediately — without waiting for the next poll tick — so a dragged
      // knob doesn't lag a frame behind the gesture.
      repo.setLaneEffectParam(
        channel: 0,
        lane: 0,
        index: 0,
        param: 2,
        value: 0.9,
      );
      await Future<void>.delayed(Duration.zero);

      expect(emitted.length, settled + 1, reason: 'param change must re-emit');
      expect(
        (emitted.last.tracks[0].lanes[0].effects.single as BuiltInEffect)
            .params[2],
        closeTo(0.9, 1e-9),
      );
    });

    test('polling restarts cleanly across subscribe/cancel cycles', () async {
      // The default ticker is single-subscription; a subscribe → cancel →
      // subscribe cycle (hot restart, a bloc rebuild) must not throw
      // "Stream has already been listened to".
      final repo = LooperRepository(engine: engine);
      addTearDown(repo.dispose);

      final sub1 = repo.looperState.listen((_) {});
      await Future<void>.delayed(Duration.zero);
      await sub1.cancel();

      final sub2 = repo.looperState.listen((_) {});
      await Future<void>.delayed(Duration.zero);
      await sub2.cancel();
    });
  });

  group('recovery refusals', () {
    test('undo preserves the clear snapshot when the native guard refuses '
        'after preflight', () async {
      engine
        ..nextSnapshot = _playingTracksSnapshot(1)
        ..undoRestoresClearChannels = {0};
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          channel: 0,
          lane: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        )
        ..clear();
      final notices = <RecoveryRefusal>[];
      final sub = repo.recoveryRefusals.listen(notices.add);
      addTearDown(sub.cancel);
      engine.nextUndoResult = le.EngineResult.modeMismatch;
      expect(repo.undo(), EngineResult.modeMismatch);
      await Future<void>.delayed(Duration.zero);
      expect(notices.single.action, RecoveryAction.undo);
      expect(repo.laneEffects(0, 0), isEmpty);
      engine.nextUndoResult = le.EngineResult.ok;
      expect(repo.undo(), EngineResult.ok);
      expect(repo.laneEffects(0, 0), hasLength(1));
    });

    test('redo refusal preserves a mute on an empty track for restart', () {
      engine.nextSnapshot = _playingTracksSnapshot(1, emptyRedoOnly: {0});
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneMute(channel: 0, lane: 0, muted: true);
      engine.nextRedoResult = le.EngineResult.modeMismatch;
      expect(repo.redo(), EngineResult.modeMismatch);
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.laneMute[(0, 0)], isTrue);
      engine.nextRedoResult = le.EngineResult.ok;
      repo.redo();
      engine.laneMute.clear();
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.laneMute[(0, 0)] ?? false, isFalse);
    });

    test(
      'not-ready redo is reported once and a later retry succeeds',
      () async {
        final repo = buildRepo();
        final notices = <RecoveryRefusal>[];
        final sub = repo.recoveryRefusals.listen(notices.add);
        addTearDown(sub.cancel);
        engine.nextHistoryModeGate = le.EngineResult.notReady;
        expect(repo.redo(), EngineResult.notReady);
        await Future<void>.delayed(Duration.zero);
        expect(notices.single.action, RecoveryAction.redo);
        expect(notices.single.result, EngineResult.notReady);
        expect(engine.calls, isNot(contains('redo')));
        engine.nextHistoryModeGate = le.EngineResult.ok;
        expect(repo.redo(), EngineResult.ok);
        expect(engine.calls, contains('redo'));
      },
    );

    test(
      'invalid channel masks do not alias other tracks or emit a notice',
      () async {
        final repo = buildRepo();
        final notices = <RecoveryRefusal>[];
        final sub = repo.recoveryRefusals.listen(notices.add);
        addTearDown(sub.cancel);
        for (final channel in [-1, 32, 100]) {
          expect(repo.undo(channel: channel), EngineResult.invalid);
          expect(repo.redo(channel: channel), EngineResult.invalid);
        }
        await Future<void>.delayed(Duration.zero);
        expect(engine.historyModeGateCalls, isEmpty);
        expect(notices, isEmpty);
      },
    );
  });

  group('commands forward to the engine', () {
    test('each command calls the matching engine method', () {
      engine.nextSnapshot = _pendingSnapshot(pending: false, trigger: -1);
      buildRepo()
        ..startEngine(const EngineConfig(sampleRate: 48000))
        ..record()
        ..spareTail(following: 2)
        ..stopRecordPark(channel: 0, following: 1)
        ..stopTrack()
        ..play()
        ..undo()
        ..redo()
        ..clear()
        ..stopEngine()
        ..setVolume(0.5)
        ..setMute(muted: true);

      expect(
        engine.calls,
        containsAllInOrder(<String>[
          'start',
          'record',
          'spareTail',
          'stopRecordPark',
          'stopTrack',
          'play',
          // undo asks what the tap would do before making it, so it knows
          // whether to put a cleared take's FX chains back.
          'undoRestoresClear',
          'undo',
          'redo',
          // The user's clear leaves a way back; only session load erases
          // outright (via the engine's plain `clear`).
          'clearUndoable',
          'stop',
        ]),
      );
      expect(engine.lastConfig?.sampleRate, 48000);
      // The stopped engine keeps the fader intent for its next start.
      expect(engine.lastVolume, isNull);
      expect(engine.lastMuted, isNull);
    });

    test('spareTail before the engine starts sends nothing (#1773)', () {
      expect(buildRepo().spareTail(), EngineResult.ok);
      expect(engine.calls, isNot(contains('spareTail')));
    });

    test('stopRecordPark before the engine starts sends nothing (#1782)', () {
      expect(buildRepo().stopRecordPark(channel: 0), EngineResult.ok);
      expect(engine.calls, isNot(contains('stopRecordPark')));
    });

    test('startEngine stores the last successful config', () {
      const config = EngineConfig(sampleRate: 96000, bufferFrames: 64);
      final repo = buildRepo();

      expect(repo.lastEngineConfig, isNull);
      expect(repo.startEngine(config), EngineResult.ok);
      expect(repo.lastEngineConfig, config);
    });

    test('startEngine does not store config when start fails', () {
      engine.startResult = le.EngineResult.device;
      const config = EngineConfig(sampleRate: 96000);
      final repo = buildRepo();

      expect(repo.startEngine(config), EngineResult.device);
      expect(repo.lastEngineConfig, isNull);
    });

    test('mix recovery blocks every start path before lifecycle changes', () {
      final repo = buildRepo();
      final generation = repo.mixGeneration;
      repo.blockStartForMixRecovery();

      expect(repo.startEngine(const EngineConfig()), EngineResult.notReady);
      expect(repo.mixGeneration, generation);
      expect(repo.lastEngineConfig, isNull);
      expect(engine.calls, isNot(contains('start')));

      repo.clearMixRecoveryStartBlock();
      expect(repo.startEngine(const EngineConfig()), EngineResult.ok);
      expect(repo.mixGeneration, generation + 1);
      expect(engine.calls, contains('start'));
    });

    test('Record timing is deferred until running, then applied', () {
      // Not running yet: the value is remembered but not pushed to the engine.
      final repo = buildRepo()..setRecordTiming(RecordTiming.loopStart);
      expect(engine.lastQuantize, isNull);

      // A start re-applies the remembered quantize state.
      repo.startEngine(const EngineConfig());
      expect(engine.lastQuantize, isTrue);
    });

    test('Record timing confirms the callback while running', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      // The start re-applied the default (off).
      expect(engine.lastQuantize, isFalse);

      repo.setRecordTiming(RecordTiming.loopStart);
      expect(engine.lastQuantize, isTrue);
    });

    test('cancelArm reaches the engine while running, and is a no-op when '
        'stopped (an arm cannot outlive the engine that held it)', () {
      final repo = buildRepo()..cancelArm(channel: 3);
      expect(engine.cancelledArms, isEmpty); // not running yet

      repo
        ..startEngine(const EngineConfig())
        ..cancelArm(channel: 3);
      expect(engine.cancelledArms, [3]);
    });

    test('finalizeTake reaches the engine while running, is a no-op when '
        'stopped (a live take cannot outlive the engine capturing it), and '
        'surfaces the engine refusal untranslated — the caller reads it as '
        '"the capture survives" (#405)', () {
      final repo = buildRepo();
      expect(repo.finalizeTake(channel: 3), EngineResult.ok);
      expect(engine.finalizedTakes, isEmpty); // not running yet

      repo.startEngine(const EngineConfig());
      expect(repo.finalizeTake(channel: 3), EngineResult.ok);
      expect(engine.finalizedTakes, [3]);

      // The defining-take refusal is a contract, not an error to swallow.
      engine.finalizeTakeResult = le.EngineResult.invalid;
      expect(repo.finalizeTake(channel: 3), EngineResult.invalid);
      expect(engine.finalizedTakes, [3, 3]);
    });

    test('per-track record timing overrides are deferred then re-applied as '
        'the engine gate and division', () {
      final repo = buildRepo()
        ..setTrackRecordTiming(channel: 1, timing: RecordTiming.quarter)
        ..setTrackRecordTiming(channel: 2, timing: RecordTiming.immediately)
        ..setTrackRecordTiming(channel: 3, timing: RecordTiming.loopStart);
      expect(engine.trackQuantize, isEmpty); // not running yet

      repo.startEngine(const EngineConfig());
      expect(engine.trackQuantize[1], isTrue);
      expect(engine.trackQuantizeDiv[1], le.GridDivision.quarter);
      expect(engine.trackQuantize[2], isFalse);
      expect(engine.trackQuantizeDiv[2], le.GridDivision.off);
      expect(engine.trackQuantize[3], isTrue);
      expect(engine.trackQuantizeDiv[3], le.GridDivision.off);
    });

    test(
      'clearing a per-track record timing (null) follows the default again',
      () {
        final repo = buildRepo()
          ..startEngine(const EngineConfig())
          ..setTrackRecordTiming(channel: 1, timing: RecordTiming.bar);
        expect(engine.trackQuantize[1], isTrue);
        expect(engine.trackQuantizeDiv[1], le.GridDivision.bar);

        repo.setTrackRecordTiming(channel: 1, timing: null);
        expect(engine.trackQuantize[1], isNull);
        expect(engine.trackQuantizeDiv[1], isNull);

        // A later full restart vector explicitly retains inheritance.
        engine.trackQuantize.clear();
        repo.startEngine(const EngineConfig());
        expect(engine.trackQuantize[1], isNull);
        expect(engine.trackQuantizeDiv[1], isNull);
      },
    );

    test('the default record timing sets the gate and division together, '
        'division first, and is projected', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      engine.calls.clear();
      expect(repo.setRecordTiming(RecordTiming.eighth), EngineResult.ok);
      expect(engine.lastQuantizeDiv, le.GridDivision.eighth);
      expect(engine.lastQuantize, isTrue);
      expect(
        engine.calls.where((c) => c == 'setRecordTimingSettings'),
        hasLength(1),
      );
      expect(repo.state.transport.quantize, isTrue);
      expect(repo.state.transport.recordTiming, RecordTiming.eighth);

      repo.setRecordTiming(RecordTiming.immediately);
      expect(engine.lastQuantize, isFalse);
      expect(repo.state.transport.recordTiming, RecordTiming.immediately);

      // Re-applied on a restart.
      repo
        ..setRecordTiming(RecordTiming.loopStart)
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.lastQuantize, isTrue);
      expect(engine.lastQuantizeDiv, le.GridDivision.off);
    });

    test('overdub decay reaches the engine as feedback, per track and by '
        'default, and is re-applied', () {
      engine.nextSnapshot = _playingTracksSnapshot(3);
      final repo = buildRepo()
        ..setOverdubDecay(25)
        ..setTrackOverdubDecay(channel: 1, percent: 100)
        ..setTrackOverdubDecay(channel: 2, percent: 0);
      expect(engine.lastOverdubFeedback, isNull); // not running yet
      repo.startEngine(const EngineConfig());
      expect(engine.lastOverdubFeedback, closeTo(0.75, 1e-9));
      expect(engine.trackOverdubFeedback[1], closeTo(0, 1e-9));
      expect(engine.trackOverdubFeedback[2], closeTo(1, 1e-9));
      expect(repo.state.transport.overdubDecay, 25);
      expect(repo.state.tracks[1].overdubDecayOverride, 100);
      expect(repo.state.tracks[0].overdubDecayOverride, isNull);

      repo.setTrackOverdubDecay(channel: 1, percent: null);
      expect(engine.trackOverdubFeedback[1], isNull);
      expect(repo.state.tracks[1].overdubDecayOverride, isNull);

      // Out-of-range values clamp.
      repo.setOverdubDecay(140);
      expect(engine.lastOverdubFeedback, closeTo(0, 1e-9));
      expect(repo.state.transport.overdubDecay, 100);
      expect(LooperRepository.feedbackOfDecay(25), closeTo(0.75, 1e-9));
    });

    test('count-in and Sound start exclude each other in the remembered '
        'settings, as they do in the engine', () {
      final repo = buildRepo()
        ..setRecordStartSettings(
          countInBars: 0,
          soundStart: true,
          editKind: RecordStartEditKind.sound,
        )
        ..setRecordStartSettings(
          countInBars: 2,
          soundStart: false,
          editKind: RecordStartEditKind.countIn,
        )
        ..startEngine(const EngineConfig());
      expect(engine.lastAutoRecord, isFalse); // the count-in won
      expect(engine.lastCountIn, 2);

      repo
        ..setRecordStartSettings(
          countInBars: 0,
          soundStart: true,
          editKind: RecordStartEditKind.sound,
        )
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.lastAutoRecord, isTrue);
      expect(engine.lastCountIn, 0); // and Sound start won this time
    });

    test('a per-track override is projected onto the track it names', () async {
      // The engine takes the override and never reports it back, so the
      // repository's own map is the only thing that knows it — and a surface
      // that draws the override has to be told when it changes, including on
      // the session load that writes them with no user gesture at all.
      engine.nextSnapshot = EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        // All eight fixed slots, as the engine publishes them.
        tracks: [
          for (var i = 0; i < 8; i++)
            const TrackSnapshot(
              state: le.TrackState.empty,
              volume: 1,
              muted: false,
              lengthFrames: 0,
              undoDepth: 0,
              rms: 0,
              peak: 0,
            ),
        ],
      );
      final repo = buildRepo()..startEngine(const EngineConfig());
      expect(repo.state.tracks.first.recordTimingOverride, isNull);

      final emitted = repo.looperState.firstWhere(
        (state) => state.tracks.first.recordTimingOverride != null,
      );
      repo.setTrackRecordTiming(channel: 0, timing: RecordTiming.immediately);

      expect(
        (await emitted).tracks.first.recordTimingOverride,
        RecordTiming.immediately,
      );
      expect(repo.state.tracks.first.quantizeOverride, isFalse);

      repo.setTrackRecordTiming(channel: 0, timing: RecordTiming.half);
      expect(repo.state.tracks.first.recordTimingOverride, RecordTiming.half);
      expect(repo.state.tracks.first.quantizeOverride, isTrue);

      repo.setTrackRecordTiming(channel: 0, timing: null);
      expect(repo.state.tracks.first.recordTimingOverride, isNull);
    });

    test('rec/dub is projected, and lands on the next frame', () async {
      final repo = buildRepo();
      addTearDown(repo.dispose);
      final seen = <bool>[];
      final sub = repo.looperState.listen(
        (state) => seen.add(state.transport.recDub),
      );
      addTearDown(sub.cancel);
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(seen, [false]);

      // No tick in between: the setting re-projects on its own.
      repo.setRecDub(enabled: true);
      expect(repo.state.transport.recDub, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(seen, [false, true]);
    });

    test('rec/dub and auto-record re-apply on start', () {
      final repo = buildRepo()
        ..setRecDub(enabled: true)
        ..setRecordStartSettings(
          countInBars: 0,
          soundStart: true,
          editKind: RecordStartEditKind.sound,
        );
      expect(engine.lastRecDub, isNull); // not running yet

      repo.startEngine(const EngineConfig());
      expect(engine.lastRecDub, isTrue);
      expect(engine.lastAutoRecord, isTrue);
    });

    test('the take snap is remembered and re-applied on start', () {
      final repo = buildRepo();
      expect(repo.setTakeSnap(enabled: true), EngineResult.ok);
      expect(engine.lastTakeSnap, isNull); // not running yet

      repo.startEngine(const EngineConfig());
      expect(engine.lastTakeSnap, isTrue);
      expect(repo.setTakeSnap(enabled: false), EngineResult.ok);
      expect(engine.lastTakeSnap, isFalse);
    });

    test('setMasterGain is deferred until running, then re-applied', () {
      // Not running yet: the value is remembered but not pushed to the engine,
      // and the call still reports success.
      final repo = buildRepo();
      expect(repo.setMasterGain(0.5), EngineResult.ok);
      expect(engine.lastMasterGain, isNull);

      // A start re-applies the remembered gain so it survives device changes.
      repo.startEngine(const EngineConfig());
      expect(engine.lastMasterGain, 0.5);
    });

    test('setMasterGain re-applies on every restart (device change)', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMasterGain(0.4);
      expect(engine.lastMasterGain, 0.4);

      // A restart (e.g. a reconnect or device switch) resets the engine, so the
      // remembered gain must be pushed again — this is why it is stored.
      engine.lastMasterGain = null;
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.lastMasterGain, 0.4);
    });

    test('setMasterGain applies immediately while running', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      // The start re-applied the default (unity).
      expect(engine.lastMasterGain, 1.0);

      repo.setMasterGain(0.25);
      expect(engine.lastMasterGain, 0.25);
    });

    test('setMasterGain clamps to 0..1 before reaching the engine', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMasterGain(2);
      expect(engine.lastMasterGain, 1.0);
      repo.setMasterGain(-1);
      expect(engine.lastMasterGain, 0.0);
    });

    test('limiter getters expose the cached state the engine cannot read', () {
      // The engine's limiter surface is write-only, so these getters are the
      // only truth a caller (a performance-capture arm) can read.
      final repo = buildRepo();
      expect(repo.limiterEnabled, isTrue);
      expect(repo.limiterCeiling, 0.99);
    });

    test('the limiter cache is what start pushes, on every restart', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      expect(engine.lastLimiterEnabled, isTrue);
      expect(engine.lastLimiterCeiling, 0.99);

      // A restart resets the engine's limiter to off, so the cached state must
      // be pushed again — the getters keep reporting what the engine is
      // actually driven with.
      engine
        ..lastLimiterEnabled = null
        ..lastLimiterCeiling = null;
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.lastLimiterEnabled, repo.limiterEnabled);
      expect(engine.lastLimiterCeiling, repo.limiterCeiling);
    });

    test('setRecordOffset is deferred until running, then re-applied', () {
      final repo = buildRepo();
      expect(repo.setRecordOffset(240), EngineResult.ok);
      expect(engine.lastRecordOffset, isNull); // not pushed while stopped

      repo.startEngine(const EngineConfig());
      expect(engine.lastRecordOffset, 240); // re-applied on start
    });

    test('setRecordOffset re-applies on every restart (device change)', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setRecordOffset(240);
      expect(engine.lastRecordOffset, 240);

      // A restart (reconnect / device switch) resets the engine's offset to 0,
      // so the remembered compensation must be pushed again.
      engine.lastRecordOffset = null;
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.lastRecordOffset, 240);
    });

    test('setTunerInput re-arms on restart while armed, and stays disarmed '
        'once the face has left', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setTunerInput(input: 2);
      expect(engine.tunerInput, 2);

      // A reconnect under an open Tuner face: the engine comes back disarmed,
      // and the face armed once on the way in and will not do so again.
      engine.tunerInput = -1;
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.tunerInput, 2);

      // Once the face disarms, a restart leaves it disarmed — nothing resumes
      // analysing behind a face nobody is looking at.
      repo.setTunerInput(input: -1);
      engine.tunerInput = 0;
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.tunerInput, 0);
    });

    test('setTunerMute silences a pair only while armed and rides the arm '
        'across a restart', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      // Disarmed: refused, nothing sent.
      expect(repo.setTunerMute({0}), EngineResult.invalid);
      expect(engine.calls, isNot(contains('setTunerMute')));

      repo.setTunerInput(input: 2);
      expect(repo.setTunerMute({2, 3}), EngineResult.ok);
      expect(engine.tunerMuteMask, 0xC);
      expect(repo.setTunerMute({32}), EngineResult.invalid);
      expect(repo.setTunerMute({-1}), EngineResult.invalid);
      expect(engine.tunerMuteMask, 0xC);

      // A restart under the open face re-arms, then re-sends the mute after
      // it (the arm clears it natively).
      engine.calls.clear();
      engine
        ..tunerInput = -1
        ..tunerMuteMask = 0;
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.tunerInput, 2);
      expect(engine.tunerMuteMask, 0xC);
      expect(
        engine.calls.indexOf('setTunerInput'),
        lessThan(engine.calls.indexOf('setTunerMute')),
      );

      // Moving the tuner drops the remembered mute: a restart re-arms the new
      // input without silencing the old pair.
      repo.setTunerInput(input: 1);
      engine
        ..calls.clear()
        ..tunerMuteMask = 0;
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.tunerInput, 1);
      expect(engine.calls, isNot(contains('setTunerMute')));

      // An empty set ends the mute.
      expect(repo.setTunerMute({1}), EngineResult.ok);
      expect(repo.setTunerMute({}), EngineResult.ok);
      expect(engine.tunerMuteMask, 0);
    });

    test(
      'a mute issued while stopped lands after the arm on the next start',
      () {
        final repo = buildRepo()..setTunerInput(input: 1);
        expect(repo.setTunerMute({1}), EngineResult.ok);
        expect(engine.tunerMuteMask, 0);

        repo.startEngine(const EngineConfig());
        expect(engine.tunerInput, 1);
        expect(engine.tunerMuteMask, 0x2);
      },
    );

    test('the tuner reading carries the engine mute mask', () async {
      final repo = buildRepo()..startEngine(const EngineConfig());
      engine.nextSnapshot = engine.nextSnapshot.copyWith(
        tunerInput: 2,
        tunerMuteMask: 0xC,
      );
      final next = repo.looperState.firstWhere((s) => s.tuner.input == 2);
      expect((await next).tuner.muteMask, 0xC);
    });

    test('an arm issued while stopped lands on the next start', () {
      final repo = buildRepo()..setTunerInput(input: 1);
      expect(engine.tunerInput, -1);

      repo.startEngine(const EngineConfig());
      expect(engine.tunerInput, 1);
    });

    test('setRecordOffset clamps a negative to zero', () {
      buildRepo()
        ..startEngine(const EngineConfig())
        ..setRecordOffset(-5);
      expect(engine.lastRecordOffset, 0);
    });

    test('an engine-measured offset is captured from the poll and re-applied '
        'on restart', () async {
      final repo = buildRepo()..startEngine(const EngineConfig());
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);

      // A measurement that completes sets the engine's offset itself (not via
      // setRecordOffset); the poll must mirror it into the remembered value.
      final measured = repo.measureLatency(output: 0, input: 0);
      engine.nextSnapshot = EngineSnapshot(
        isRunning: true,
        devicePresent: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.done,
        latencyRequest: engine.lastLatencyPath!.request,
        measuredLatencyMs: 5,
        recordOffsetFrames: 240,
      );
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);
      expect((await measured).outcome, LatencyOutcome.done);

      // A restart re-applies the CAPTURED offset, not a stale zero.
      engine.lastRecordOffset = null;
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.lastRecordOffset, 240);
    });

    test('a per-lane effects chain is deferred then re-applied on start', () {
      final repo = buildRepo()
        ..setLaneEffects(
          lane: 0,
          channel: 1,
          effects: [
            BuiltInEffect(
              type: TrackEffectType.delay,
              params: const [0.3, 0.4, 0.5],
            ),
          ],
        );
      expect(engine.recipes, isEmpty); // not running yet

      repo.startEngine(const EngineConfig());
      final recipe = engine.recipes[(FxOwner.lane, 1, 0)]!;
      expect(recipe.slots.single.type.code, TrackEffectType.delay.code);
      expect(recipe.slots.single.params[1], 0.4);
      expect(recipe.slots, hasLength(1));
    });

    test('a live param tweak updates the entry without resetting it', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        );
      engine.calls.clear();

      repo.setLaneEffectParam(
        lane: 0,
        channel: 0,
        index: 0,
        param: 0,
        value: 0.9,
      );
      expect(engine.laneFxParam[(0, 0, 0, 0)], 0.9);
      // No complete recipe replacement (which would reset DSP).
      expect(engine.calls, isNot(contains('setFxRecipe')));
      expect(engine.calls, contains('setLaneFxParam'));

      // The tweak is remembered and re-applied on restart.
      repo.startEngine(const EngineConfig());
      expect(engine.recipes[(FxOwner.lane, 0, 0)]!.slots.single.params[0], 0.9);
    });

    test(
      'a plugin entry is one prepared slot inside the admitted lane recipe',
      () {
        // Preparation supplies one handle, while the callback receives all
        // three slots in one ordered recipe, including the trailing built-in.
        buildRepo()
          ..startEngine(const EngineConfig())
          ..setLaneEffects(
            lane: 0,
            channel: 0,
            effects: [
              BuiltInEffect(type: TrackEffectType.drive),
              // index 1 is a plugin between two built-ins.
              const PluginEffect(
                ref: PluginRef(format: PluginFormat.clap, id: 'p'),
              ),
              BuiltInEffect(type: TrackEffectType.reverb),
            ],
          );

        final slots = engine.recipes[(FxOwner.lane, 0, 0)]!.slots;
        expect(slots, hasLength(3));
        expect(slots[0].type.code, TrackEffectType.drive.code);
        expect(slots[1].plugin, isNotNull);
        expect(slots[2].type.code, TrackEffectType.reverb.code);
        expect(engine.calls, contains('preparePlugin'));
        expect(engine.calls, contains('setFxRecipe'));
      },
    );

    test('a plugin entry enumerates its params into the projected chain', () {
      engine.nextParamInfos = const [
        le.PluginParamInfo(
          id: 100,
          name: 'Mix',
          unit: '',
          min: 0,
          max: 1,
          def: 0.5,
          stepCount: 0,
          flags: 0x01,
        ),
      ];
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        );

      final fx = repo.laneEffects(0, 0).single as PluginEffect;
      expect(fx.params, hasLength(1));
      expect(fx.params.single.id, 100);
      expect(fx.params.single.name, 'Mix');
    });

    test('a discrete param is enriched with its per-step labels', () {
      // A 3-state enum (stepCount 2 over [0, 2]) -> step values 0/1/2.
      engine.nextParamInfos = const [
        le.PluginParamInfo(
          id: 100,
          name: 'Filter Type',
          unit: '',
          min: 0,
          max: 2,
          def: 0,
          stepCount: 2,
          flags: 0x01 | 0x10, // automatable + stepped
        ),
      ];
      engine.paramValueTexts.addAll({
        (100, 0.0): 'Lowpass',
        (100, 1.0): 'Highpass',
        (100, 2.0): 'Bandpass',
      });
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        );

      final fx = repo.laneEffects(0, 0).single as PluginEffect;
      final param = fx.params.single;
      expect(param.valueTexts, ['Lowpass', 'Highpass', 'Bandpass']);
      expect(param.isEnum, isTrue);
    });

    test('a discrete param with incomplete labels stays a bare knob', () {
      engine.nextParamInfos = const [
        le.PluginParamInfo(
          id: 100,
          name: 'Filter Type',
          unit: '',
          min: 0,
          max: 2,
          def: 0,
          stepCount: 2,
          flags: 0x01 | 0x10,
        ),
      ];
      // Only two of the three steps resolve to text -> no dropdown.
      engine.paramValueTexts.addAll({
        (100, 0.0): 'Lowpass',
        (100, 2.0): 'Bandpass',
      });
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        );

      final fx = repo.laneEffects(0, 0).single as PluginEffect;
      final param = fx.params.single;
      expect(param.valueTexts, isEmpty);
      expect(param.isEnum, isFalse);
    });

    test('lanePluginParamText forwards to the loaded slot', () {
      engine.nextParamInfos = const [
        le.PluginParamInfo(
          id: 100,
          name: 'Gain',
          unit: 'dB',
          min: 0,
          max: 1,
          def: 0.5,
          stepCount: 0,
          flags: 0x01,
        ),
      ];
      engine.paramValueTexts[(100, 0.5)] = '-6.0 dB';
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        );

      expect(
        repo.lanePluginParamText(
          channel: 0,
          lane: 0,
          index: 0,
          paramId: 100,
          value: 0.5,
        ),
        '-6.0 dB',
      );
      // No plugin at that index -> null, not a throw.
      expect(
        repo.lanePluginParamText(
          channel: 0,
          lane: 0,
          index: 5,
          paramId: 100,
          value: 0.5,
        ),
        isNull,
      );
    });

    test('monitorPluginParamText forwards to the loaded monitor slot', () {
      engine.nextParamInfos = const [
        le.PluginParamInfo(
          id: 100,
          name: 'Gain',
          unit: 'dB',
          min: 0,
          max: 1,
          def: 0.5,
          stepCount: 0,
          flags: 0x01,
        ),
      ];
      engine.paramValueTexts[(100, 0.5)] = '-6.0 dB';
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        );

      expect(
        repo.monitorPluginParamText(
          input: 0,
          index: 0,
          paramId: 100,
          value: 0.5,
        ),
        '-6.0 dB',
      );
      expect(
        repo.monitorPluginParamText(
          input: 9,
          index: 0,
          paramId: 100,
          value: 0.5,
        ),
        isNull,
      );
    });

    test(
      'persisted plugin paramValues are prepared before recipe admission',
      () {
        buildRepo()
          ..startEngine(const EngineConfig())
          ..setLaneEffects(
            lane: 0,
            channel: 0,
            effects: const [
              PluginEffect(
                ref: PluginRef(format: PluginFormat.clap, id: 'p'),
                paramValues: {100: 0.25},
              ),
            ],
          );
        expect(engine.preparedPluginParams, hasLength(1));
        expect(engine.preparedPluginParams.single.paramId, 100);
        expect(engine.preparedPluginParams.single.value, 0.25);
        expect(
          engine.recipes[(FxOwner.lane, 0, 0)]?.slots.single.plugin,
          isNotNull,
        );
      },
    );

    test('setLanePluginParam routes to the loaded slot and remembers it', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        );

      expect(
        repo.setLanePluginParam(
          channel: 0,
          lane: 0,
          index: 0,
          paramId: 200,
          value: 0.8,
        ),
        EngineResult.ok,
      );
      // The set reached the plugin via the RT queue...
      expect(engine.pluginParamSets.last.paramId, 200);
      expect(engine.pluginParamSets.last.value, 0.8);
      // ...and is remembered on the entry so it survives a reload / persists.
      final fx = repo.laneEffects(0, 0).single as PluginEffect;
      expect(fx.paramValues[200], 0.8);
    });

    test('setLanePluginParam on a non-plugin entry is invalid', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        );
      expect(
        repo.setLanePluginParam(
          channel: 0,
          lane: 0,
          index: 0,
          paramId: 100,
          value: 0.5,
        ),
        EngineResult.invalid,
      );
    });

    test('setMonitorPluginParam on a non-plugin entry is invalid', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 1,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        );
      expect(
        repo.setMonitorPluginParam(
          input: 1,
          index: 0,
          paramId: 100,
          value: 0.5,
        ),
        EngineResult.invalid,
      );
    });

    test('setMonitorPluginParam routes to the loaded monitor slot', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 2,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.vst3, id: 'm'),
            ),
          ],
        );
      expect(
        engine.recipes[(FxOwner.monitor, 2, 0)]?.slots.single.plugin,
        isNotNull,
      );

      expect(
        repo.setMonitorPluginParam(
          input: 2,
          index: 0,
          paramId: 300,
          value: 0.4,
        ),
        EngineResult.ok,
      );
      expect(engine.pluginParamSets.last.paramId, 300);
      expect(engine.pluginParamSets.last.value, 0.4);
      expect(
        (repo.monitorEffects(2).single as PluginEffect).paramValues[300],
        0.4,
      );
    });

    test('a plugin param set with no loaded slot is invalid', () {
      // A recalled unavailable entry is retained dry with no hosted slot.
      engine.nextSlotHandle = null;
      final repo = buildRepo()
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        )
        ..startEngine(const EngineConfig());
      expect(engine.recipes[(FxOwner.lane, 0, 0)]?.slots.single.plugin, isNull);
      expect(
        repo.setLanePluginParam(
          channel: 0,
          lane: 0,
          index: 0,
          paramId: 100,
          value: 0.5,
        ),
        EngineResult.invalid,
      );
    });

    test('openLanePluginEditor opens the loaded slot editor', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        );
      expect(
        repo.openLanePluginEditor(channel: 0, lane: 0, index: 0),
        EngineResult.ok,
      );
      expect(engine.openEditors, hasLength(1));
      expect(
        repo.isLanePluginEditorOpen(channel: 0, lane: 0, index: 0),
        isTrue,
      );
    });

    test('openLanePluginEditor without a loaded plugin is invalid', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      expect(
        repo.openLanePluginEditor(channel: 0, lane: 0, index: 0),
        EngineResult.invalid,
      );
    });

    test('refreshLanePluginParams mirrors editor-driven values (D-SYNC)', () {
      engine.nextParamInfos = const [
        le.PluginParamInfo(
          id: 100,
          name: 'Mix',
          unit: '',
          min: 0,
          max: 1,
          def: 0.5,
          stepCount: 0,
          flags: 0x01,
        ),
      ];
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        );
      // The editor moves param 100 to 0.7; the next read-back mirrors it.
      engine.nextParamValues[100] = 0.7;
      expect(
        repo.refreshLanePluginParams(channel: 0, lane: 0, index: 0),
        isTrue,
      );
      expect(
        (repo.laneEffects(0, 0).single as PluginEffect).paramValues[100],
        0.7,
      );
      // A second read-back with no change reports nothing moved.
      expect(
        repo.refreshLanePluginParams(channel: 0, lane: 0, index: 0),
        isFalse,
      );
    });

    test('a parameter that is shown but not automatable is read back too', () {
      engine.nextParamInfos = const [
        le.PluginParamInfo(
          id: 100,
          name: 'Gain Reduction',
          unit: 'dB',
          min: -60,
          max: 0,
          def: 0,
          stepCount: 0,
          // Visible and READ-ONLY, and not automatable — a meter. The console
          // draws these, so a read-back that skips them leaves the drawn
          // value frozen at the plugin's default for good: a live-looking
          // number guaranteed to be wrong, including right after the user
          // moved it in the plugin's own window.
          flags: 0x02,
        ),
        le.PluginParamInfo(
          id: 101,
          name: 'Secret',
          unit: '',
          min: 0,
          max: 1,
          def: 0,
          stepCount: 0,
          // Hidden: not drawn anywhere, so not read either.
          flags: 0x08,
        ),
      ];
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        );

      engine.nextParamValues[100] = -12;
      engine.nextParamValues[101] = 0.9;
      expect(
        repo.refreshLanePluginParams(channel: 0, lane: 0, index: 0),
        isTrue,
      );
      final values =
          (repo.laneEffects(0, 0).single as PluginEffect).paramValues;
      expect(values[100], -12);
      expect(values.containsKey(101), isFalse);
    });

    test('what the plugin will not let the host set is never set', () {
      engine.nextParamInfos = const [
        le.PluginParamInfo(
          id: 100,
          name: 'Gain Reduction',
          unit: 'dB',
          min: -60,
          max: 0,
          def: 0,
          stepCount: 0,
          // Read-only, and not automatable: the console draws it, so the
          // read-back puts it in `paramValues` — but the host does not own
          // it. Replaying it writes a stale meter reading into the plugin's
          // own storage, and overrides with a captured value whatever the
          // restored state blob had just put there.
          flags: 0x02,
        ),
        le.PluginParamInfo(
          id: 101,
          name: 'Mix',
          unit: '',
          min: 0,
          max: 1,
          def: 0.5,
          stepCount: 0,
          flags: 0x01,
        ),
        le.PluginParamInfo(
          id: 102,
          name: 'Output Level',
          unit: 'dB',
          min: -60,
          max: 0,
          def: 0,
          stepCount: 0,
          // Automatable AND read-only — a meter the host may watch but not
          // move. Either flag alone is enough to refuse the write.
          flags: 0x01 | 0x02,
        ),
      ];
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        );
      engine.nextParamValues[100] = -12;
      engine.nextParamValues[101] = 0.7;
      engine.nextParamValues[102] = -3;
      expect(
        repo.refreshLanePluginParams(channel: 0, lane: 0, index: 0),
        isTrue,
      );

      // A restart prepares a new detached host from the remembered values.
      engine.preparedPluginParams.clear();
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());

      // The exact set, not `everyElement` — which is true of an empty list,
      // and an empty list is the failure where the replay is dropped
      // altogether.
      expect(engine.preparedPluginParams.map((s) => s.paramId).toSet(), {101});
    });

    test('what the console will draw is read back at load', () {
      engine.nextParamInfos = const [
        le.PluginParamInfo(
          id: 10,
          name: 'Mode',
          unit: '',
          min: 0,
          max: 2,
          def: 0,
          stepCount: 2,
          // Visible and NOT automatable — a setting the console draws
          // read-only. Nothing replays it, and the refresh polls only run
          // while the plugin's own window is open, which on the appliance is
          // never. Unread at load, the console would draw whatever was last
          // persisted rather than what the plugin is at once its state blob
          // has been restored on top.
          flags: 0x10,
        ),
      ];
      engine.nextParamValues[10] = 2;
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
              paramValues: {10: 0},
            ),
          ],
        );

      expect(
        (repo.laneEffects(0, 0).single as PluginEffect).paramValues[10],
        2,
      );
    });

    test('a saved value is not clobbered by the read it was written past', () {
      engine.nextParamInfos = const [
        le.PluginParamInfo(
          id: 100,
          name: 'Gain',
          unit: 'dB',
          min: -60,
          max: 0,
          def: 0,
          stepCount: 0,
          flags: 0x01,
        ),
      ];
      // The plugin is still at its default: a param set is RT-queued and
      // drained at the next process block, while a get is immediate. Reading
      // one back at bind time therefore answers with the PRE-replay value.
      engine.nextParamValues[100] = 0;
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
              paramValues: {100: -12},
            ),
          ],
        );

      // Capturing that would overwrite the user's setting with the plugin's
      // default — on every structural edit, engine restart and relink, and
      // permanently on VST3, whose controller is never told what the host
      // set. What was just written is not read back.
      expect(
        (repo.laneEffects(0, 0).single as PluginEffect).paramValues[100],
        -12,
      );
    });

    test('a meter reading -inf never reaches the chain', () {
      engine.nextParamInfos = const [
        le.PluginParamInfo(
          id: 10,
          name: 'Mode',
          unit: '',
          min: 0,
          max: 2,
          def: 0,
          stepCount: 2,
          flags: 0x10,
        ),
      ];
      // What a dB meter reads at silence. The hosts pass it through
      // unclamped, and `jsonEncode` throws on it — from inside the bloc's own
      // push, so the failure is not the value: it is every later edit of this
      // chain going unsaved.
      engine.nextParamValues[10] = double.negativeInfinity;
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
              paramValues: {10: 1},
            ),
          ],
        );

      final chain = repo.laneEffects(0, 0);
      expect((chain.single as PluginEffect).paramValues[10], 1);
      // The repository's own encoder, which is what the bloc and the monitor
      // cubit call on every push.
      expect(() => encodeTrackEffects(chain), returnsNormally);
    });

    test(
      "relinking to a DIFFERENT plugin does not carry the old one's values",
      () {
        engine.nextParamInfos = const [
          le.PluginParamInfo(
            id: 100,
            name: 'Gain Reduction',
            unit: 'dB',
            min: -60,
            max: 0,
            def: 0,
            stepCount: 0,
            flags: 0x01 | 0x02,
          ),
        ];
        engine.nextParamValues[100] = -40;
        final repo = buildRepo()
          ..startEngine(const EngineConfig())
          ..setLaneEffects(
            lane: 0,
            channel: 0,
            effects: const [
              PluginEffect(
                ref: PluginRef(format: PluginFormat.clap, id: 'A'),
                state: 'AAAA',
                rack: FxRack(id: 'rack', name: 'My rack'),
                module: 'Hosted module',
              ),
            ],
          );

        // Param 100 on the NEW plugin is an ordinary 0..1 mix.
        engine
          ..nextParamInfos = const [
            le.PluginParamInfo(
              id: 100,
              name: 'Mix',
              unit: '',
              min: 0,
              max: 1,
              def: 0.5,
              stepCount: 0,
              flags: 0x01,
            ),
          ]
          ..nextParamValues.clear()
          ..pluginParamSets.clear();
        repo.relinkLanePlugin(
          channel: 0,
          lane: 0,
          index: 0,
          ref: const PluginRef(format: PluginFormat.clap, id: 'B'),
        );

        // Parameter ids mean whatever the new plugin says they mean. Carrying
        // the old one's capture across sets an unrelated parameter to a number
        // from another plugin's range — here a 0..1 mix to −40 — and hands it a
        // state blob that is not even its format. Reachable from the console,
        // whose relink browses every installed plugin.
        final fx = repo.laneEffects(0, 0).single as PluginEffect;
        expect(fx.paramValues, isEmpty);
        expect(engine.preparedPluginParams, isEmpty);
        // A different plugin must not receive another plugin's opaque blob.
        expect(fx.state, isEmpty);
        expect(fx.rack, const FxRack(id: 'rack', name: 'My rack'));
        expect(fx.module, 'Hosted module');
      },
    );

    test('relinking to the SAME plugin keeps its state and tweaks', () {
      engine.nextParamInfos = const [
        le.PluginParamInfo(
          id: 100,
          name: 'Mix',
          unit: '',
          min: 0,
          max: 1,
          def: 0.5,
          stepCount: 0,
          flags: 0x01,
        ),
      ];
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'A'),
              state: 'AAAA',
              paramValues: {100: 0.25},
            ),
          ],
        )
        ..relinkLanePlugin(
          channel: 0,
          lane: 0,
          index: 0,
          // Same plugin, new version — the file moved, or the installed one
          // drifted. This is what the capture exists for.
          ref: const PluginRef(format: PluginFormat.clap, id: 'A', version: 2),
        );

      final fx = repo.laneEffects(0, 0).single as PluginEffect;
      expect(fx.paramValues[100], 0.25);
      expect(fx.state, 'AAAA');
    });

    test('a refresh drops a -inf reading too', () {
      engine.nextParamInfos = const [
        le.PluginParamInfo(
          id: 100,
          name: 'Gain Reduction',
          unit: 'dB',
          min: -60,
          max: 0,
          def: 0,
          stepCount: 0,
          flags: 0x01 | 0x02,
        ),
      ];
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        );

      // The editor-sync poll reaches this on every tick while a plugin window
      // is open, and once more on close. A `-inf` taken here cannot be
      // encoded, and the throw comes out of the cubit's own push — so the
      // damage is every later edit of the chain going unsaved.
      engine.nextParamValues[100] = double.negativeInfinity;
      repo.refreshLanePluginParams(channel: 0, lane: 0, index: 0);

      // Left at what the bind-time read saw, rather than taking the -inf.
      final chain = repo.laneEffects(0, 0);
      expect((chain.single as PluginEffect).paramValues[100], 0);
      expect(() => encodeTrackEffects(chain), returnsNormally);
    });

    test('a plugin that enumerates nothing still gets its saved values', () {
      // A VST3 whose edit controller failed to instantiate, a CLAP with no
      // params extension: the plugin loads and reports no parameters. A
      // keep-list built from those flags is empty, and would discard every
      // saved value on each engine start.
      engine.nextParamInfos = const [];
      buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
              paramValues: {42: 0.75},
            ),
          ],
        );

      expect(
        engine.preparedPluginParams.map((s) => (s.paramId, s.value)),
        contains((42, 0.75)),
      );
    });

    test('closeLanePluginEditor closes the slot and reads params back', () {
      engine.nextParamInfos = const [
        le.PluginParamInfo(
          id: 100,
          name: 'Mix',
          unit: '',
          min: 0,
          max: 1,
          def: 0.5,
          stepCount: 0,
          flags: 0x01,
        ),
      ];
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        )
        ..openLanePluginEditor(channel: 0, lane: 0, index: 0);
      engine.nextParamValues[100] = 0.9; // the editor's final state

      expect(
        repo.closeLanePluginEditor(channel: 0, lane: 0, index: 0),
        EngineResult.ok,
      );
      expect(engine.openEditors, isEmpty);
      // The close re-read landed the editor's final value in the model.
      expect(
        (repo.laneEffects(0, 0).single as PluginEffect).paramValues[100],
        0.9,
      );
    });

    test('a monitor plugin editor opens, reads back, and closes', () {
      engine.nextParamInfos = const [
        le.PluginParamInfo(
          id: 200,
          name: 'Tone',
          unit: '',
          min: 0,
          max: 1,
          def: 0.5,
          stepCount: 0,
          flags: 0x01,
        ),
      ];
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 1,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.vst3, id: 'm'),
            ),
          ],
        );
      expect(repo.openMonitorPluginEditor(input: 1, index: 0), EngineResult.ok);
      expect(repo.isMonitorPluginEditorOpen(input: 1, index: 0), isTrue);

      engine.nextParamValues[200] = 0.4;
      expect(repo.refreshMonitorPluginParams(input: 1, index: 0), isTrue);
      expect(
        (repo.monitorEffects(1).single as PluginEffect).paramValues[200],
        0.4,
      );

      expect(
        repo.closeMonitorPluginEditor(input: 1, index: 0),
        EngineResult.ok,
      );
      expect(repo.isMonitorPluginEditorOpen(input: 1, index: 0), isFalse);
    });

    test(
      'a plugin that fails to load is flagged unavailable (D-MISS)',
      () async {
        engine.nextSlotHandle = null; // load fails (uninstalled / moved)
        final repo = buildRepo()
          ..startEngine(const EngineConfig())
          ..setLaneEffects(
            lane: 0,
            channel: 0,
            effects: const [
              PluginEffect(
                ref: PluginRef(format: PluginFormat.clap, id: 'gone'),
              ),
            ],
            allowUnavailable: true,
          );
        // Cold-start recovery kicks a scan; let it complete (it finds nothing)]
        // so the entry settles from the transient loading state to the genuine
        // unavailable placeholder.
        await repo.pluginCatalog.scan();
        await Future<void>.delayed(Duration.zero);
        final fx = repo.laneEffects(0, 0).single as PluginEffect;
        // Preserved as a placeholder, never dropped to `none`.
        expect(fx.unavailable, isTrue);
        expect(fx.ref.id, 'gone');
        // Not in the scan catalog -> missing, not an unsupported topology.
        expect(fx.unsupported, isFalse);
      },
    );

    test(
      'a failed plugin keeps its persisted name in the placeholder',
      () async {
        engine.nextSlotHandle = null; // not loadable (catalog has no match)
        final repo = buildRepo()
          ..startEngine(const EngineConfig())
          ..setLaneEffects(
            lane: 0,
            channel: 0,
            effects: const [
              PluginEffect(
                ref: PluginRef(format: PluginFormat.clap, id: 'gone'),
                name: 'Saved Reverb',
              ),
            ],
            allowUnavailable: true,
          );
        await repo.pluginCatalog.scan(); // settle recovery -> unavailable
        await Future<void>.delayed(Duration.zero);
        final fx = repo.laneEffects(0, 0).single as PluginEffect;
        // The persisted name survives the bind + recovery, so the placeholder
        // reads as the plugin's name rather than a cryptic id.
        expect(fx.unavailable, isTrue);
        expect(fx.name, 'Saved Reverb');
      },
    );

    test(
      'a restored plugin recovers itself once the cold-start scan lands',
      () async {
        // A cold restart: the chain is restored (through setTrackEffects) after
        // the engine started, so its first apply hits the still-empty scan
        // cache and the plugin fails to load. The recovery flips it to
        // "loading…" (F5) and kicks a catalog scan; when that lands the entry
        // re-applies itself, resolving availability + the descriptor name —
        // without the user relinking by hand.
        engine
          ..pluginScanResults = const [
            le.PluginDescriptor(
              id: 'p',
              name: 'Catalog Reverb',
              vendor: 'Acme',
              path: '/Library/Audio/Plug-Ins/CLAP/reverb.clap',
              format: le.PluginFormat.clap,
              version: 0,
            ),
          ]
          // Cold start: the scan cache is empty, so the first load fails.
          ..nextSlotHandle = null;
        final repo = buildRepo()
          ..startEngine(const EngineConfig())
          ..setLaneEffects(
            lane: 0,
            channel: 0,
            effects: const [
              PluginEffect(
                ref: PluginRef(format: PluginFormat.clap, id: 'p'),
              ),
            ],
            allowUnavailable: true,
          );
        // First apply against the empty cache fails; recovery flips it to
        // loading (not a premature "unavailable") and its scan is now in
        // flight.
        final mid = repo.laneEffects(0, 0).single as PluginEffect;
        expect(mid.loading, isTrue);
        expect(mid.unavailable, isFalse);

        // The plugin is loadable once scanned; joining the in-flight recovery
        // scan drives the re-apply.
        engine.nextSlotHandle = MockPluginSlotHandle('p');
        await repo.pluginCatalog.scan();
        await Future<void>.delayed(Duration.zero);

        final fx = repo.laneEffects(0, 0).single as PluginEffect;
        expect(fx.loading, isFalse);
        expect(fx.unavailable, isFalse);
        expect(fx.name, 'Catalog Reverb');
      },
    );

    test('a failed load whose id is in the catalog is flagged '
        'unsupported', () async {
      // The plugin IS installed (the scan found it) but the engine refused to
      // load it — an instrument / multi-bus topology (D-BUS), not a missing
      // file. The card must say "unsupported", not "missing".
      engine.pluginScanResults = const [
        le.PluginDescriptor(
          id: 'synth',
          name: 'Big Synth',
          vendor: 'Acme',
          path: '/Library/Audio/Plug-Ins/CLAP/synth.clap',
          format: le.PluginFormat.clap,
          version: 0,
        ),
      ];
      final repo = buildRepo()..startEngine(const EngineConfig());
      await repo.pluginCatalog.scan();

      engine.nextSlotHandle = null; // engine rejects the load (topology)
      repo.setLaneEffects(
        lane: 0,
        channel: 0,
        effects: const [
          PluginEffect(
            ref: PluginRef(format: PluginFormat.clap, id: 'synth'),
          ),
        ],
        allowUnavailable: true,
      );

      final fx = repo.laneEffects(0, 0).single as PluginEffect;
      expect(fx.unavailable, isTrue);
      expect(fx.unsupported, isTrue);
    });

    test(
      'a bus-stage plugin is named from the catalog, not left a TUID',
      () async {
        engine.pluginScanResults = const [
          le.PluginDescriptor(
            id: 'aab1cc2200000000',
            name: 'Valhalla Vintage Verb',
            vendor: 'Valhalla DSP',
            path: '/Library/Audio/Plug-Ins/VST3/verb.vst3',
            format: le.PluginFormat.vst3,
            version: 0,
          ),
          le.PluginDescriptor(
            id: 'ddee4455ffff0000',
            name: 'TAL Reverb 4',
            vendor: 'TAL',
            path: '/Library/Audio/Plug-Ins/VST3/tal.vst3',
            format: le.PluginFormat.vst3,
            version: 0,
          ),
        ];
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);
        await repo.pluginCatalog.scan();

        // What the browse sheet builds: an identity, no name. On a lane the
        // load resolves it; a bus entry never loads, so nothing else would.
        repo.setOutputEffects(
          bus: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.vst3, id: 'aab1cc2200000000'),
            ),
          ],
        );
        expect(
          (repo.outputEffects(0).single as PluginEffect).name,
          'Valhalla Vintage Verb',
        );

        // And a relink onto a DIFFERENT plugin re-reads it: the surface keeps
        // the entry's own name across the edit, which would leave the card
        // naming the plugin that was replaced.
        repo.setOutputEffects(
          bus: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.vst3, id: 'ddee4455ffff0000'),
              name: 'Valhalla Vintage Verb',
            ),
          ],
        );
        expect(
          (repo.outputEffects(0).single as PluginEffect).name,
          'TAL Reverb 4',
        );
      },
    );

    test(
      'a bus chain restored before any scan is named when the scan lands',
      () async {
        engine.pluginScanResults = const [
          le.PluginDescriptor(
            id: 'aab1cc2200000000',
            name: 'Valhalla Vintage Verb',
            vendor: 'Valhalla DSP',
            path: '/Library/Audio/Plug-Ins/VST3/verb.vst3',
            format: le.PluginFormat.vst3,
            version: 0,
          ),
        ];
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);

        // Boot order: the saved chains are restored BEFORE anything scans, and
        // every chain saved by a build that did not name bus entries has no
        // name to fall back on. Nothing loads a bus plugin, so without the
        // recovery this entry reads as a 32-character TUID for the whole
        // session — and the next write persists the empty name again.
        repo.setTrackEffects(
          channel: 1,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.vst3, id: 'aab1cc2200000000'),
            ),
          ],
        );
        expect((repo.trackEffects(1).single as PluginEffect).name, isEmpty);

        // The master is restored after it, out of its own field — and after
        // the track's kick has already registered its continuation, so this
        // chain is named only if the master write kicks the recovery too.
        repo.setOutputEffects(
          bus: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.vst3, id: 'aab1cc2200000000'),
            ),
          ],
        );
        expect((repo.outputEffects(0).single as PluginEffect).name, isEmpty);

        // On the STREAM, not just the getters: the cards read the projected
        // state, so a recovery that names the cache without emitting leaves
        // every one of them showing the id it was meant to replace.
        final named = expectLater(
          repo.looperState,
          emitsThrough(
            predicate<LooperState>(
              (s) =>
                  (s.outputEffects(0).singleOrNull as PluginEffect?)?.name ==
                  'Valhalla Vintage Verb',
              'the master chain named',
            ),
          ),
        );
        await repo.pluginCatalog.scan();
        await Future<void>.delayed(Duration.zero);
        await named;

        expect(
          (repo.outputEffects(0).single as PluginEffect).name,
          'Valhalla Vintage Verb',
        );
        expect(
          (repo.trackEffects(1).single as PluginEffect).name,
          'Valhalla Vintage Verb',
        );
      },
    );

    test('a repository disposed mid-scan does not project into a closed '
        'stream', () async {
      engine.pluginScanResults = const [
        le.PluginDescriptor(
          id: 'aab1cc2200000000',
          name: 'Valhalla Vintage Verb',
          vendor: 'Valhalla DSP',
          path: '/Library/Audio/Plug-Ins/VST3/verb.vst3',
          format: le.PluginFormat.vst3,
          version: 0,
        ),
      ];
      // The scan outlives the repository: the recovery's continuation runs
      // after the dispose below, and projecting into a closed controller
      // throws an uncaught async error — in whichever test happens to be
      // running when it lands, since the isolate is shared.
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setOutputEffects(
          bus: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.vst3, id: 'aab1cc2200000000'),
            ),
          ],
        );
      await repo.dispose();
      await repo.pluginCatalog.scan();
      await Future<void>.delayed(Duration.zero);
    });

    test('a bus write does not disturb an unavailable LANE plugin', () async {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      engine.nextSlotHandle = null; // nothing loads: the lane entry is D-MISS
      repo.setLaneEffects(
        channel: 0,
        lane: 0,
        effects: const [
          PluginEffect(
            ref: PluginRef(format: PluginFormat.vst3, id: 'gone'),
          ),
        ],
        allowUnavailable: true,
      );
      await repo.pluginCatalog.scan(); // settle the lane's own recovery
      await Future<void>.delayed(Duration.zero);
      final revision = engine.recipeRevisions[(FxOwner.lane, 0, 0)];
      final preparations = engine.calls
          .where((c) => c == 'preparePlugin')
          .length;
      expect((repo.laneEffects(0, 0).single as PluginEffect).loading, isFalse);

      // A knob on a bus chain, fired at drag rate. The lane recovery must not
      // ride along: it flips every unavailable lane entry to "loading…" and
      // re-applies the chain, so the card would strobe between a spinner and
      // its relink offer for the length of the drag.
      for (var i = 0; i < 3; i++) {
        repo.setOutputEffects(
          bus: 0,
          effects: [
            BuiltInEffect(type: TrackEffectType.drive, params: [i / 3]),
          ],
        );
      }

      final fx = repo.laneEffects(0, 0).single as PluginEffect;
      expect(fx.loading, isFalse);
      expect(fx.unavailable, isTrue);
      expect(engine.recipeRevisions[(FxOwner.lane, 0, 0)], revision);
      expect(
        engine.calls.where((c) => c == 'preparePlugin').length,
        preparations,
      );
    });

    test('a TRACK bus chain alone is named when the scan lands', () async {
      engine.pluginScanResults = const [
        le.PluginDescriptor(
          id: 'aab1cc2200000000',
          name: 'Valhalla Vintage Verb',
          vendor: 'Valhalla DSP',
          path: '/Library/Audio/Plug-Ins/VST3/verb.vst3',
          format: le.PluginFormat.vst3,
          version: 0,
        ),
      ];
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      // No master chain: a rig whose only plugin is on a track bus has to be
      // named by that setter's own kick, and nothing else will do it for it.
      repo.setTrackEffects(
        channel: 1,
        effects: const [
          PluginEffect(
            ref: PluginRef(format: PluginFormat.vst3, id: 'aab1cc2200000000'),
          ),
        ],
      );
      expect((repo.trackEffects(1).single as PluginEffect).name, isEmpty);

      await repo.pluginCatalog.scan();
      await Future<void>.delayed(Duration.zero);

      expect(
        (repo.trackEffects(1).single as PluginEffect).name,
        'Valhalla Vintage Verb',
      );
    });

    test('a bus plugin whose id decoded to nothing is not named after a '
        'failed scan entry', () async {
      engine.pluginScanResults = const [
        // What a bundle that could not be scanned looks like: no id, and the
        // offending FILE's name where a plugin's would be.
        le.PluginDescriptor(
          id: '',
          name: 'broken.vst3',
          vendor: '',
          path: '/Library/Audio/Plug-Ins/VST3/broken.vst3',
          format: le.PluginFormat.vst3,
          version: 0,
        ),
      ];
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      await repo.pluginCatalog.scan();

      repo.setOutputEffects(
        bus: 0,
        effects: const [
          PluginEffect(
            ref: PluginRef(format: PluginFormat.vst3, id: ''),
          ),
        ],
      );

      expect((repo.outputEffects(0).single as PluginEffect).name, isEmpty);
    });

    test(
      'a bus-stage plugin the catalog has never seen keeps its own name',
      () {
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);

        // Uninstalled, or scanned on another machine: the saved name is all
        // there is, and it is what tells the player which plugin to relink to.
        repo.setTrackEffects(
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.vst3, id: 'gone'),
              name: 'Ancient Chorus',
            ),
          ],
        );

        expect(
          (repo.trackEffects(0).single as PluginEffect).name,
          'Ancient Chorus',
        );
      },
    );

    test('a bus-stage plugin keeps no parameters to draw', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setTrackEffects(
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
              state: 'AAAA',
              paramValues: {1: 0.25},
              // A chain copied from somewhere it DID load — a rack, or a
              // lane-to-bus paste — arrives carrying the enumerated params of
              // that instance.
              params: [
                PluginParamInfo(
                  id: 1,
                  name: 'Mix',
                  unit: '',
                  min: 0,
                  max: 1,
                  def: 0.5,
                  stepCount: 0,
                  flags: 0x01,
                ),
              ],
            ),
          ],
        );

      // The params describe a LOADED instance and there is none: the engine
      // hosts no plugins at this stage. Kept, they draw a row per parameter
      // in the editor — working-looking faders over a plugin that is not
      // running — and the placeholder saying so never appears, because a
      // chain with rows to draw is not empty.
      final fx = repo.trackEffects(0).single as PluginEffect;
      expect(fx.unsupported, isTrue);
      expect(fx.params, isEmpty);
      // And keeps everything it would need to become hostable later, which
      // is the whole argument for keeping the entry at all.
      expect(fx.paramValues, {1: 0.25});
      expect(fx.state, 'AAAA');
      expect(fx.slotId, isNotNull);
    });

    test('a loaded plugin whose installed version drifts is flagged', () async {
      // Same id, different installed version than the saved ref -> the plugin
      // still loads, but the card notes the drift (D-MISS).
      engine.pluginScanResults = const [
        le.PluginDescriptor(
          id: 'p',
          name: 'Reverb',
          vendor: 'Acme',
          path: '/Library/Audio/Plug-Ins/CLAP/reverb.clap',
          format: le.PluginFormat.clap,
          version: 0x00020000, // 2.0.0 installed
        ),
      ];
      final repo = buildRepo()..startEngine(const EngineConfig());
      await repo.pluginCatalog.scan();

      engine.nextSlotHandle = MockPluginSlotHandle('p');
      repo.setLaneEffects(
        lane: 0,
        channel: 0,
        effects: const [
          PluginEffect(
            ref: PluginRef(
              format: PluginFormat.clap,
              id: 'p',
              version: 0x00010000, // 1.0.0 saved
            ),
          ),
        ],
      );

      final fx = repo.laneEffects(0, 0).single as PluginEffect;
      expect(fx.unavailable, isFalse);
      expect(fx.versionChanged, isTrue);
    });

    test('a restored plugin reads as loading while the boot scan is pending, '
        'then unavailable once it lands still missing (F5)', () async {
      // Cold boot: the plugin can't load (empty native cache) and a scan will
      // run. While the scan is pending the entry must render "loading", not a
      // premature "unavailable" — then flip to unavailable if it stays missing.
      engine
        ..nextSlotHandle =
            null // load fails (cold cache)
        ..scanProgressOverride = const le.PluginScanProgress(
          done: false, // the boot scan does not complete yet
          found: 0,
          scanned: 0,
          total: 1,
        );
      final repo = buildRepo()
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        )
        ..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      // The startup scan is kicked and pending -> loading, not unavailable.
      var fx = repo.laneEffects(0, 0).single as PluginEffect;
      expect(fx.loading, isTrue);
      expect(fx.unavailable, isFalse);

      // Let the scan complete with the plugin still absent -> unavailable.
      engine.scanProgressOverride = const le.PluginScanProgress(
        done: true,
        found: 0,
        scanned: 1,
        total: 1,
      );
      await repo.pluginCatalog.scan(); // joins + drains the in-flight scan
      await Future<void>.delayed(Duration.zero);

      fx = repo.laneEffects(0, 0).single as PluginEffect;
      expect(fx.loading, isFalse);
      expect(fx.unavailable, isTrue);
    });

    test('a restored MONITOR plugin also reads as loading during the boot '
        'scan (F5, monitor apply path)', () async {
      // The cold-start recovery flips unavailable entries to loading on both
      // the lane and monitor apply paths — cover the monitor call site too so a
      // monitor-only regression is caught.
      engine
        ..nextSlotHandle = null
        ..scanProgressOverride = const le.PluginScanProgress(
          done: false,
          found: 0,
          scanned: 0,
          total: 1,
        );
      final repo = buildRepo()
        ..setMonitorEffects(
          input: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        )
        ..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      final fx = repo.monitorEffects(0).single as PluginEffect;
      expect(fx.loading, isTrue);
      expect(fx.unavailable, isFalse);
    });

    test('a loaded plugin the catalog has not seen is not flagged drifted', () {
      // No scan has run, so there is no descriptor to compare against: drift is
      // undetectable and must stay false (never a false "versions match").
      engine.nextSlotHandle = MockPluginSlotHandle('p');
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(
                format: PluginFormat.clap,
                id: 'p',
                version: 0x00010000,
              ),
            ),
          ],
        );
      final fx = repo.laneEffects(0, 0).single as PluginEffect;
      expect(fx.unavailable, isFalse);
      expect(fx.versionChanged, isFalse);
    });

    test(
      'relinkLanePlugin swaps the ref without replaying foreign state',
      () async {
        engine.nextSlotHandle = null; // initial load fails -> unavailable
        final repo = buildRepo()
          ..startEngine(const EngineConfig())
          ..setLaneEffects(
            lane: 0,
            channel: 0,
            effects: [
              PluginEffect(
                ref: const PluginRef(format: PluginFormat.clap, id: 'gone'),
                state: base64Encode([1, 2, 3]),
              ),
            ],
            allowUnavailable: true,
          );
        await repo.pluginCatalog.scan(); // settle recovery -> unavailable
        await Future<void>.delayed(Duration.zero);
        expect(
          (repo.laneEffects(0, 0).single as PluginEffect).unavailable,
          isTrue,
        );

        // A working plugin is now available; relink to it.
        engine.nextSlotHandle = MockPluginSlotHandle('new');
        expect(
          repo.relinkLanePlugin(
            channel: 0,
            lane: 0,
            index: 0,
            ref: const PluginRef(format: PluginFormat.vst3, id: 'new'),
          ),
          EngineResult.ok,
        );
        final fx = repo.laneEffects(0, 0).single as PluginEffect;
        expect(fx.ref.id, 'new');
        expect(fx.unavailable, isFalse);
        expect(fx.state, isEmpty);
        expect(engine.stateSets, isEmpty);
      },
    );

    test('an empty chain drops the lane and zeroes the count on restart', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        );
      expect(
        engine.recipes[(FxOwner.lane, 0, 0)]!.slots.single.type.code,
        TrackEffectType.drive.code,
      );

      repo.setLaneEffects(lane: 0, channel: 0, effects: const []);
      expect(engine.recipes[(FxOwner.lane, 0, 0)]!.slots, isEmpty);

      repo.startEngine(const EngineConfig());
      expect(engine.recipes.containsKey((FxOwner.lane, 0, 0)), isFalse);
    });

    test('a monitor chain is deferred then re-applied on start', () {
      final repo = buildRepo()
        ..setMonitorEffects(
          input: 0,
          effects: [
            BuiltInEffect(
              type: TrackEffectType.delay,
              params: const [0.3, 0.4, 0.5],
            ),
          ],
        );
      expect(engine.recipes, isEmpty); // not running yet

      repo.startEngine(const EngineConfig());
      final recipe = engine.recipes[(FxOwner.monitor, 0, 0)]!;
      expect(recipe.slots.single.type.code, TrackEffectType.delay.code);
      expect(recipe.slots.single.params[1], 0.4);
      expect(recipe.slots, hasLength(1));
    });

    test('a monitor param tweak updates the entry without resetting it', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        );
      engine.calls.clear();

      repo.setMonitorEffectParam(input: 0, index: 0, param: 0, value: 0.9);
      expect(engine.monitorFxParam[(0, 0, 0)], 0.9);
      // No complete recipe replacement (which would reset DSP).
      expect(engine.calls, isNot(contains('setFxRecipe')));
      expect(engine.calls, contains('setMonitorInputFxParam'));

      // The tweak is remembered and re-applied on restart.
      repo.startEngine(const EngineConfig());
      expect(
        engine.recipes[(FxOwner.monitor, 0, 0)]!.slots.single.params[0],
        0.9,
      );
    });

    test('setMonitorOutput routes the chain and reapplies on restart', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorOutput(input: 0, mask: 0x2);
      expect(engine.monitorOutput[0], 0x2);

      engine.monitorOutput.clear();
      repo.startEngine(const EngineConfig());
      expect(engine.monitorOutput[0], 0x2);
    });

    test('setMonitorOutput is remembered before the engine starts', () {
      final repo = buildRepo()..setMonitorOutput(input: 1, mask: 0x1);
      expect(engine.monitorOutput, isEmpty); // not running yet
      repo.startEngine(const EngineConfig());
      expect(engine.monitorOutput[1], 0x1);
    });

    test('setMonitorVolume applies the gain and reapplies on restart', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorVolume(input: 0, volume: 0.5);
      expect(engine.monitorVolume[0], 0.5);

      engine.monitorVolume.clear();
      repo.startEngine(const EngineConfig());
      expect(engine.monitorVolume[0], 0.5);
    });

    test(
      'refused monitor mute does not publish intent; accepted retry does',
      () async {
        final refusing = _RefusingMonitorMuteEngine();
        engine = refusing;
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);
        final changes = <int>[];
        final watch = repo.monitorChanges.listen(changes.add);
        addTearDown(watch.cancel);
        refusing.refuseMute = true;
        expect(
          repo.setMonitorMute(input: 0, muted: true),
          EngineResult.invalid,
        );
        await pumpEventQueue();
        expect(repo.monitorMuted(0), isFalse);
        expect(repo.allMonitors(), isEmpty);
        expect(engine.monitorMute, isEmpty);
        expect(changes, isEmpty);
        refusing.refuseMute = false;
        expect(repo.setMonitorMute(input: 0, muted: true), EngineResult.ok);
        await pumpEventQueue();
        expect(repo.monitorMuted(0), isTrue);
        expect(engine.monitorMute[0], isTrue);
        expect(changes, [0]);
      },
    );

    test(
      'invalid monitor mute identity never enters native or remembered rig',
      () {
        final counting = _RefusingMonitorMuteEngine();
        engine = counting;
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);
        for (final input in [-1, kMaxMonitoredInputs]) {
          expect(
            repo.setMonitorMute(input: input, muted: true),
            EngineResult.invalid,
          );
        }
        expect(counting.muteCalls, 0);
        expect(repo.allMonitors(), isEmpty);
      },
    );

    test(
      'failed startup mute replay stops engine and preserves offline intent',
      () {
        final refusing = _RefusingMonitorMuteEngine()..refuseMute = true;
        engine = refusing;
        final repo = buildRepo();
        addTearDown(repo.dispose);
        expect(repo.setMonitorMute(input: 0, muted: true), EngineResult.ok);
        repo.setMonitorInputMode(input: 0, mode: MonitorMode.on);
        expect(refusing.muteCalls, 0);
        expect(repo.startEngine(const EngineConfig()), EngineResult.invalid);
        expect(engine.calls, contains('stop'));
        expect(engine.monitorInputEnabled, isEmpty);
        expect(repo.monitorMuted(0), isTrue);
        refusing.refuseMute = false;
        expect(repo.startEngine(const EngineConfig()), EngineResult.ok);
        expect(engine.monitorMute[0], isTrue);
        expect(engine.monitorInputEnabled[0], isTrue);
      },
    );

    for (final defined in [false, true]) {
      test(
        'session ${defined ? 'application' : 'reset'} reports mute refusal',
        () async {
          final refusing = _RefusingMonitorMuteEngine();
          engine = refusing;
          final repo = buildRepo()..startEngine(const EngineConfig());
          addTearDown(repo.dispose);
          if (!defined) repo.setMonitorMute(input: 0, muted: true);
          refusing.refuseMute = true;
          await expectLater(
            repo.applySession(
              SessionRig(
                monitors: [
                  if (defined)
                    const SessionRigMonitor(
                      input: 0,
                      mode: MonitorMode.on,
                      outputMask: 3,
                      volume: 1,
                      muted: true,
                      effects: [],
                    ),
                ],
              ),
              clearPollInterval: Duration.zero,
            ),
            throwsStateError,
          );
          expect(repo.monitorMuted(0), !defined);
          if (defined) expect(engine.monitorInputEnabled, isEmpty);
        },
      );
    }

    for (final mode in [MonitorMode.off, MonitorMode.on]) {
      test(
        'session ${mode.name} unmutes only after mode and replacement route',
        () async {
          final traced = _RefusingMonitorMuteEngine();
          engine = traced;
          final repo = buildRepo()
            ..startEngine(const EngineConfig())
            ..setMonitorInputMode(input: 0, mode: MonitorMode.on)
            ..setMonitorOutput(input: 0, mask: 1)
            ..setMonitorMute(input: 0, muted: true);
          addTearDown(repo.dispose);
          traced.monitorSteps.clear();
          await repo.applySession(
            SessionRig(
              monitors: [
                SessionRigMonitor(
                  input: 0,
                  mode: mode,
                  outputMask: 2,
                  volume: 1,
                  muted: false,
                  effects: const [],
                ),
              ],
            ),
            clearPollInterval: Duration.zero,
          );
          expect(traced.monitorSteps, isNotEmpty);
          for (final step in traced.monitorSteps) {
            if (step.enabled && !step.muted) {
              expect(mode, MonitorMode.on);
              expect(step.output, 2);
            }
          }
          expect(traced.monitorSteps.last, (
            enabled: mode == MonitorMode.on,
            muted: false,
            output: 2,
          ));
          expect(repo.monitorMuted(0), isFalse);
        },
      );
    }

    test('lane mute validates identity before native or remembered intent', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      for (final key in [(-1, 0), (8, 0), (0, -1), (0, kMaxLanes)]) {
        expect(
          repo.setLaneMute(channel: key.$1, lane: key.$2, muted: true),
          EngineResult.invalid,
        );
        expect(repo.laneMuted(key.$1, key.$2), isFalse);
      }
      expect(engine.laneMute, isEmpty);
    });

    test('lane mute offline intent retries after refused startup replay', () {
      final refusing = _RefusingLaneMuteEngine()..refuseMute = true;
      engine = refusing;
      final repo = buildRepo();
      addTearDown(repo.dispose);
      expect(
        repo.setLaneMute(channel: 0, lane: 0, muted: true),
        EngineResult.ok,
      );
      expect(engine.laneMute, isEmpty);
      expect(repo.startEngine(const EngineConfig()), EngineResult.invalid);
      expect(repo.laneMuted(0, 0), isTrue);
      expect(engine.calls, contains('stop'));
      refusing.refuseMute = false;
      expect(repo.startEngine(const EngineConfig()), EngineResult.ok);
      expect(engine.laneMute[(0, 0)], isTrue);
    });

    test('setMonitorMute mutes the chain and reapplies on restart', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorMute(input: 0, muted: true);
      expect(engine.monitorMute[0], isTrue);

      engine.monitorMute.clear();
      repo.startEngine(const EngineConfig());
      expect(engine.monitorMute[0], isTrue);
    });

    test('an empty monitor chain (clean path) zeroes the count', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        );
      expect(
        engine.recipes[(FxOwner.monitor, 0, 0)]!.slots.single.type.code,
        TrackEffectType.drive.code,
      );

      repo.setMonitorEffects(input: 0, effects: const []);
      expect(engine.recipes[(FxOwner.monitor, 0, 0)]!.slots, isEmpty);
    });

    test('setOutputEnabled applies the gate and reapplies on restart', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setOutputEnabled(output: 1, enabled: false);
      expect(engine.outputEnabled[1], isFalse);
      expect(repo.outputEnabled(1), isFalse);
      expect(repo.outputEnabled(0), isTrue); // default-on

      // Only the off entry is remembered and re-asserted on restart.
      engine.outputEnabled.clear();
      repo.startEngine(const EngineConfig());
      expect(engine.outputEnabled[1], isFalse);

      // Re-enabling drops the stored off entry (default-on); not re-pushed.
      repo.setOutputEnabled(output: 1, enabled: true);
      engine.outputEnabled.clear();
      repo.startEngine(const EngineConfig());
      expect(engine.outputEnabled.containsKey(1), isFalse);
    });

    test('_project surfaces the output gate from the re-apply cache', () {
      // The engine claims every output is on — which is what a STOPPED engine
      // always claims, since the gate is only re-applied at start. The mask the
      // app reads has to be the repository's own intent, or a session loaded
      // with an output gated reads as audible until the device opens.
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: false,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
      );
      final repo = buildRepo()..setOutputEnabled(output: 1, enabled: false);
      final state = repo.state;
      expect(state.isOutputEnabled(0), isTrue);
      expect(state.isOutputEnabled(1), isFalse);

      // And re-enabling puts the bit back.
      repo.setOutputEnabled(output: 1, enabled: true);
      expect(repo.state.isOutputEnabled(1), isTrue);
    });

    test('setOutputEnabled re-projects so a stopped rig reports it', () async {
      // No user gesture on the face that draws this: a session load gates the
      // output, and without the re-projection nothing on the stream would say
      // so. Mirrors the track timing case.
      final repo = buildRepo();
      final states = <LooperState>[];
      final sub = repo.looperState.listen(states.add);
      addTearDown(() => unawaited(sub.cancel()));

      repo.setOutputEnabled(output: 2, enabled: false);
      await Future<void>.delayed(Duration.zero);
      expect(states, isNotEmpty);
      expect(states.last.isOutputEnabled(2), isFalse);
    });

    test('record snapshots the input monitor chain onto the lane (G3/AC3)', () {
      // Track 0 is EMPTY (so a record is a fresh capture). Lane 0 records input
      // 0 by default.
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        tracks: _nativeEmptySlots,
      );
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        )
        ..record(); // track 0 EMPTY -> snapshot copies the input chain

      // The lane now holds a copy of the input chain.
      expect(
        (repo.laneEffects(0, 0).single as BuiltInEffect).type,
        TrackEffectType.delay,
      );

      // Editing the input chain afterwards does NOT alter the recorded lane
      // (copy-on-record, not a live reference — D3).
      repo.setMonitorEffects(
        input: 0,
        effects: [BuiltInEffect(type: TrackEffectType.drive)],
      );
      expect(
        (repo.laneEffects(0, 0).single as BuiltInEffect).type,
        TrackEffectType.delay,
      );
    });

    test('the record snapshot fires onLaneChainChanged for each copied lane '
        '(F3)', () {
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        tracks: _nativeEmptySlots,
      );
      final changed = <(int, int)>[];
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..onLaneChainChanged = (channel, lane) {
          changed.add((channel, lane));
        }
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        )
        ..record();
      addTearDown(repo.dispose);

      // The notification fired for the take's lane, and the reported chain is
      // the post-take (snapshot-copied) one.
      expect(changed, [(0, 0)]);
      expect(
        (repo.laneEffects(0, 0).single as BuiltInEffect).type,
        TrackEffectType.delay,
      );
    });

    test('a dry monitor does not fire onLaneChainChanged (nothing copied)', () {
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        tracks: _nativeEmptySlots,
      );
      final changed = <(int, int)>[];
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..onLaneChainChanged = (channel, lane) {
          changed.add((channel, lane));
        }
        ..record(); // clean input chain -> no snapshot copy
      addTearDown(repo.dispose);

      expect(changed, isEmpty);
    });

    test('record keeps a staged lane chain when the input monitor chain is '
        'empty (dry monitor never wipes lane FX)', () {
      // Track 0 is EMPTY, so record is a fresh capture; input 0's monitor
      // chain is clean. The lane's own (staged / persistence-restored) chain
      // must survive the snapshot instead of being cleared.
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        tracks: _nativeEmptySlots,
      );
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          channel: 0,
          lane: 0,
          effects: [BuiltInEffect(type: TrackEffectType.reverb)],
        )
        ..record();

      expect(
        (repo.laneEffects(0, 0).single as BuiltInEffect).type,
        TrackEffectType.reverb,
      );
    });

    test('clear drops the take FX chain so a dry re-record does not inherit it '
        '(leftover-from-previous-config fix)', () {
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        tracks: _nativeEmptySlots,
      );
      final persisted = <(int, int)>[];
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..onLaneChainChanged = (channel, lane) {
          persisted.add((channel, lane));
        }
        // Config A: monitor [reverb, delay], record onto the lane.
        ..setMonitorEffects(
          input: 0,
          effects: [
            BuiltInEffect(type: TrackEffectType.reverb),
            BuiltInEffect(type: TrackEffectType.delay),
          ],
        )
        ..record();
      addTearDown(repo.dispose);
      expect(repo.laneEffects(0, 0), hasLength(2));

      // Erase the take and go dry (a config change), then re-record.
      repo
        ..clear()
        ..setMonitorEffects(input: 0, effects: const [])
        ..record();

      // The fresh dry take is dry — A's chain did not survive the clear — and
      // the emptied chain was persisted (so a restart can't replay it).
      expect(repo.laneEffects(0, 0), isEmpty);
      expect(persisted, contains((0, 0)));
    });

    test('the user clear takes the undoable engine path', () {
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        tracks: _nativeEmptySlots,
      );
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      engine.calls.clear();

      repo.clear();

      expect(engine.calls, contains('clearUndoable'));
      expect(engine.calls, isNot(contains('clear')));
    });

    test('undoing a clear puts the take FX chain back and re-persists it', () {
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        tracks: _nativeEmptySlots,
      );
      final persisted = <(int, int)>[];
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..onLaneChainChanged = (channel, lane) {
          persisted.add((channel, lane));
        }
        ..setMonitorEffects(
          input: 0,
          effects: [
            BuiltInEffect(type: TrackEffectType.reverb),
            BuiltInEffect(type: TrackEffectType.delay),
          ],
        )
        ..record();
      addTearDown(repo.dispose);
      expect(repo.laneEffects(0, 0), hasLength(2));

      repo.clear();
      expect(repo.laneEffects(0, 0), isEmpty);

      // The engine says this undo restores the cleared take, so the chain the
      // clear erased comes back with it.
      engine.undoRestoresClearResult = true;
      persisted.clear();
      repo.undo();

      expect(repo.laneEffects(0, 0), hasLength(2));
      expect(repo.laneEffects(0, 0).map((e) => (e as BuiltInEffect).type), [
        TrackEffectType.reverb,
        TrackEffectType.delay,
      ]);
      // Re-persisted, or a restart would replay the clear's emptied chain over
      // the restored take (F3).
      expect(persisted, contains((0, 0)));
    });

    test('an undo that peels a layer leaves the FX chain alone', () {
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        tracks: _nativeEmptySlots,
      );
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.reverb)],
        )
        ..record();
      addTearDown(repo.dispose);

      repo.clear();
      // The engine reports no restore point (a fresh recording retired it),
      // so the stale snapshot must stay inert rather than resurrect a chain
      // onto a take that no longer exists.
      engine.undoRestoresClearResult = false;
      repo.undo();

      expect(repo.laneEffects(0, 0), isEmpty);
    });

    test(
      'applySession clears destructively — a loaded session is not undoable',
      () async {
        engine.nextSnapshot = const EngineSnapshot(
          isRunning: true,
          sampleRate: 48000,
          bufferFrames: 128,
          framesProcessed: 0,
          xrunCount: 0,
          inputRms: 0,
          inputPeak: 0,
          outputRms: 0,
          latencyState: le.LatencyState.idle,
          measuredLatencyMs: -1,
          tracks: _nativeEmptySlots,
        );
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);
        engine.calls.clear();

        await repo.applySession(const SessionRig());

        expect(engine.calls, contains('clear'));
        expect(engine.calls, isNot(contains('clearUndoable')));
      },
    );

    test('record captures the monitor plugin state onto the lane (D-P1)', () {
      engine
        ..nextState = Uint8List.fromList([1, 2, 3, 4])
        ..nextSnapshot = const EngineSnapshot(
          isRunning: true,
          sampleRate: 48000,
          bufferFrames: 128,
          framesProcessed: 0,
          xrunCount: 0,
          inputRms: 0,
          inputPeak: 0,
          outputRms: 0,
          latencyState: le.LatencyState.idle,
          measuredLatencyMs: -1,
          tracks: _nativeEmptySlots,
        );
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        )
        ..record();

      // The lane's frozen copy carries the captured opaque state blob.
      final fx = repo.laneEffects(0, 0).single as PluginEffect;
      expect(fx.state, base64Encode([1, 2, 3, 4]));
    });

    test('a monitor plugin whose capture fails is dropped (bypassed) on the '
        'lane (D-P1)', () {
      engine
        ..nextState =
            Uint8List(0) // capture failure -> bypass
        ..nextSnapshot = const EngineSnapshot(
          isRunning: true,
          sampleRate: 48000,
          bufferFrames: 128,
          framesProcessed: 0,
          xrunCount: 0,
          inputRms: 0,
          inputPeak: 0,
          outputRms: 0,
          latencyState: le.LatencyState.idle,
          measuredLatencyMs: -1,
          tracks: _nativeEmptySlots,
        );
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        )
        ..record();

      expect(repo.laneEffects(0, 0), isEmpty);
    });

    test('a mid-chain capture failure drops only that entry, keeping order '
        '(D-P1)', () {
      engine
        ..nextState =
            Uint8List(0) // every plugin capture fails -> bypass
        ..nextSnapshot = const EngineSnapshot(
          isRunning: true,
          sampleRate: 48000,
          bufferFrames: 128,
          framesProcessed: 0,
          xrunCount: 0,
          inputRms: 0,
          inputPeak: 0,
          outputRms: 0,
          latencyState: le.LatencyState.idle,
          measuredLatencyMs: -1,
          tracks: _nativeEmptySlots,
        );
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [
            BuiltInEffect(type: TrackEffectType.drive),
            const PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
            BuiltInEffect(type: TrackEffectType.reverb),
          ],
        )
        ..record();

      // The plugin (index 1) is dropped; the surrounding built-ins keep order.
      final lane = repo.laneEffects(0, 0);
      expect(lane, hasLength(2));
      expect((lane[0] as BuiltInEffect).type, TrackEffectType.drive);
      expect((lane[1] as BuiltInEffect).type, TrackEffectType.reverb);
    });

    test('record PUSHES the snapshotted chain to the engine, not just the '
        'cache (one-authority sink)', () {
      // The repository is the sole record-time snapshot authority: after a
      // record-from-EMPTY it must push the copied lane chain to the engine (the
      // engine no longer self-snapshots), so the engine holds exactly what the
      // repo cached.
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        tracks: _nativeEmptySlots,
      );
      buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [
            BuiltInEffect(type: TrackEffectType.delay),
            BuiltInEffect(type: TrackEffectType.reverb),
          ],
        )
        ..record();

      // One arm owns both recipes. A refusal cannot leave a lane chain changed
      // while the track stays empty, and acceptance publishes at capture start.
      final image = engine.lastRecordImage!;
      expect(image.laneFx[0]!.slots.map((s) => s.type.name), [
        'delay',
        'reverb',
      ]);
      expect(engine.recipes[(FxOwner.lane, 0, 0)]!.slots.length, 2);
      expect(engine.calls, isNot(contains('setLaneFxCount')));
    });

    test('record pushes the captured plugin WITH its frozen state to the '
        'engine (not a placeholder — D-P1)', () {
      engine
        ..nextState = Uint8List.fromList([1, 2, 3, 4])
        ..nextSnapshot = const EngineSnapshot(
          isRunning: true,
          sampleRate: 48000,
          bufferFrames: 128,
          framesProcessed: 0,
          xrunCount: 0,
          inputRms: 0,
          inputPeak: 0,
          outputRms: 0,
          latencyState: le.LatencyState.idle,
          measuredLatencyMs: -1,
          tracks: _nativeEmptySlots,
        );
      buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        )
        ..record();

      // The lane plugin was loaded on the engine and seeded with the exact
      // opaque state captured from the monitor slot — the frozen instance, not
      // a stateless placeholder (the C-side clobber the fix removes).
      expect(
        engine.lastRecordImage!.laneFx[0]!.slots.single.plugin,
        same(engine.nextSlotHandle),
      );
      expect(engine.stateSets, isNotEmpty);
      expect(engine.stateSets.last, Uint8List.fromList([1, 2, 3, 4]));
    });

    test('a dry monitor pushes NO lane FX edit on record (non-clobber)', () {
      // Track 0 EMPTY, input 0 monitor clean, lane 0 holds a staged chain. The
      // record must not touch the engine's lane FX (never a count=0 push), so a
      // deliberately staged / restored engine chain survives untouched.
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        tracks: _nativeEmptySlots,
      );
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          channel: 0,
          lane: 0,
          effects: [BuiltInEffect(type: TrackEffectType.reverb)],
        );
      engine.calls.clear();
      repo.record();

      // No lane-FX command rode the ring for this dry take.
      expect(engine.calls.where((c) => c.startsWith('setLaneFx')), isEmpty);
    });

    test('an overdub (non-EMPTY track) neither snapshots nor pushes lane '
        'FX', () {
      // Track 0 is PLAYING — a record press is an overdub, not a fresh capture,
      // so the monitor chain must NOT be snapshot-copied or pushed (the gate
      // the fix preserves).
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        tracks: [
          TrackSnapshot(
            state: le.TrackState.playing,
            volume: 1,
            muted: false,
            lengthFrames: 96000,
            undoDepth: 1,
            rms: 0,
            peak: 0,
          ),
        ],
      );
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        );
      engine.calls.clear();
      repo.record();

      expect(engine.calls.where((c) => c.startsWith('setLaneFx')), isEmpty);
      expect(repo.laneEffects(0, 0), isEmpty);
    });

    test('a non-empty monitor whose every plugin capture fails overwrites a '
        'staged lane to empty on cache AND engine (D2 + one-authority)', () {
      // The all-captures-fail edge: input 0 monitors a single plugin whose
      // state capture fails (bypassed), while lane 0 holds a staged chain. The
      // monitored chain still overwrites the lane (D2) — reducing it to empty —
      // and, crucially, that empty is PUSHED so a stale staged engine chain
      // can't outlive the take (cache == engine). This is NOT the dry-monitor
      // path (which keeps the lane); the monitor here is non-empty.
      engine
        ..nextState =
            Uint8List(0) // capture failure -> the entry is dropped
        ..nextSnapshot = const EngineSnapshot(
          isRunning: true,
          sampleRate: 48000,
          bufferFrames: 128,
          framesProcessed: 0,
          xrunCount: 0,
          inputRms: 0,
          inputPeak: 0,
          outputRms: 0,
          latencyState: le.LatencyState.idle,
          measuredLatencyMs: -1,
          tracks: _nativeEmptySlots,
        );
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          channel: 0,
          lane: 0,
          effects: [BuiltInEffect(type: TrackEffectType.reverb)],
        )
        ..setMonitorEffects(
          input: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        );
      engine.calls.clear();
      repo.record();

      // Cache is emptied AND the engine was pushed the empty recipe —
      // the staged reverb no longer sounds anywhere.
      expect(repo.laneEffects(0, 0), isEmpty);
      expect(engine.recipes[(FxOwner.lane, 0, 0)]?.slots, isEmpty);
    });

    test('a later take captures the CURRENT monitor chain, leaving an earlier '
        "take's snapshot intact (D3)", () {
      // Two temporally-separate takes on two empty tracks: track 0 records
      // input 0 monitoring [delay]; the monitor is then retuned to [drive] and
      // track 1 (lane 0 records input 1) records. Each take froze the chain
      // that was live at ITS record — neither take mutates the other.
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        tracks: _nativeEmptySlots,
      );
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneInput(channel: 1, lane: 0, inputChannel: 1)
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        )
        ..record() // track 0 freezes [delay]
        ..setMonitorEffects(
          input: 1,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        )
        ..record(channel: 1); // track 1 freezes [drive]

      expect(
        (repo.laneEffects(0, 0).single as BuiltInEffect).type,
        TrackEffectType.delay,
      );
      expect(
        (repo.laneEffects(1, 0).single as BuiltInEffect).type,
        TrackEffectType.drive,
      );
    });

    test('a corrupt state blob is ignored; the plugin still loads', () {
      engine.nextParamInfos = const [
        le.PluginParamInfo(
          id: 100,
          name: 'Mix',
          unit: '',
          min: 0,
          max: 1,
          def: 0.5,
          stepCount: 0,
          flags: 0x01,
        ),
      ];
      // A garbage (non-base64) blob must not crash the restore.
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
              state: 'not-valid-base64!!!',
            ),
          ],
        );
      final fx = repo.laneEffects(0, 0).single as PluginEffect;
      expect(fx.unavailable, isFalse); // loaded fine, just at default state
      expect(fx.params, hasLength(1));
    });

    test('restoring a lane plugin replays its state blob (D-P1 frozen)', () {
      buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          lane: 0,
          channel: 0,
          effects: [
            PluginEffect(
              ref: const PluginRef(format: PluginFormat.clap, id: 'p'),
              state: base64Encode([9, 8, 7]),
            ),
          ],
        );
      // The lane loaded its own instance and pushed the saved blob to it.
      expect(engine.stateSets, isNotEmpty);
      expect(engine.stateSets.last, [9, 8, 7]);
    });

    test(
      'a per-input monitor enable is deferred until running, then applied',
      () {
        final repo = buildRepo()
          ..setMonitorInputMode(input: 1, mode: MonitorMode.on);
        expect(engine.monitorInputEnabled, isEmpty); // not running yet

        repo.startEngine(const EngineConfig());
        expect(engine.monitorInputEnabled[1], isTrue);
      },
    );

    test('per-input monitors are independent and survive a restart', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorInputMode(input: 0, mode: MonitorMode.on)
        ..setMonitorOutput(input: 0, mask: 0x1)
        ..setMonitorInputMode(input: 1, mode: MonitorMode.on)
        ..setMonitorOutput(input: 1, mask: 0x2);
      expect(engine.monitorInputEnabled[0], isTrue);
      expect(engine.monitorOutput[0], 0x1);
      expect(engine.monitorOutput[1], 0x2);

      // Disabling one input leaves the other untouched.
      repo.setMonitorInputMode(input: 0, mode: MonitorMode.off);
      expect(engine.monitorInputEnabled[0], isFalse);
      expect(engine.monitorInputEnabled[1], isTrue);

      // Both are re-applied on restart.
      engine.monitorInputEnabled.clear();
      engine.monitorOutput.clear();
      repo.startEngine(const EngineConfig());
      expect(engine.monitorInputEnabled[0], isFalse);
      expect(engine.monitorInputEnabled[1], isTrue);
      expect(engine.monitorOutput[0], 0x1);
      expect(engine.monitorOutput[1], 0x2);
    });

    test('engineVersion is forwarded', () {
      final repo = buildRepo();
      expect(repo.engineVersion, 'fake-engine');
    });

    test('setRecordOffset forwards to the engine while running', () {
      // Now a cached setter (deferred until running, re-applied on restart), so
      // it forwards while the engine is up — the deferred/restart paths are
      // covered in the audio-config group.
      buildRepo()
        ..startEngine(const EngineConfig())
        ..setRecordOffset(480);
      expect(engine.calls, contains('setRecordOffset'));
      expect(engine.lastRecordOffset, 480);
    });

    test('setInputMask maps the lowest selected input onto lane 0', () {
      engine.nextSnapshot = _playingTracksSnapshot(3);
      // 0x6 selects inputs 1 and 2; the lowest (1) records into lane 0.
      buildRepo()
        ..startEngine(const EngineConfig())
        ..setInputMask(channel: 2, mask: 0x6);
      expect(engine.calls, contains('setMix'));
      expect(engine.laneInput[(2, 0)], 1);
    });

    test('setOutputMask forwards the mask onto lane 0', () {
      engine.nextSnapshot = _playingTracksSnapshot(3);
      buildRepo()
        ..startEngine(const EngineConfig())
        ..setOutputMask(channel: 1, mask: 0x5);
      expect(engine.calls, contains('setMix'));
      expect(engine.laneOutput[(1, 0)], 0x5);
    });

    test('setLaneCount remembers, defers, and re-applies on start', () {
      engine.nextSnapshot = _playingTracksSnapshot(3);
      final repo = buildRepo()..setLaneCount(channel: 2, count: 3);
      // Not running yet: remembered but not pushed to the engine.
      expect(engine.laneCount, isEmpty);
      expect(repo.laneCount(2), 3);

      repo.startEngine(const EngineConfig());
      expect(engine.laneCount[2], 3);

      // The canonical count is explicit, including the default on replay.
      repo.setLaneCount(channel: 2, count: 1);
      expect(repo.laneCount(2), 1);
      engine.laneCount.clear();
      repo.startEngine(const EngineConfig());
      expect(engine.laneCount[2], 1);
    });

    test('setMute on a multi-lane track mutes EVERY lane, not just lane 0', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneCount(channel: 2, count: 3);
      addTearDown(repo.dispose);

      repo.setMute(muted: true, channel: 2);
      expect(engine.laneMute[(2, 0)], isTrue);
      expect(engine.laneMute[(2, 1)], isTrue);
      expect(engine.laneMute[(2, 2)], isTrue);

      // Unmute spans the whole track too.
      repo.setMute(muted: false, channel: 2);
      expect(engine.laneMute[(2, 0)], isFalse);
      expect(engine.laneMute[(2, 1)], isFalse);
      expect(engine.laneMute[(2, 2)], isFalse);
    });

    test(
      'trackMuted reads the remembered whole-track intent synchronously',
      () {
        // The synchronous reader toggles resolve from — the polled snapshot is
        // ~16 ms stale, and a toggle resolved from it can double-apply inside
        // the echo window (segno #704 review).
        final repo = buildRepo()
          ..startEngine(const EngineConfig())
          ..setLaneCount(channel: 2, count: 2);
        addTearDown(repo.dispose);

        expect(repo.trackMuted(2), isFalse);
        repo.setMute(muted: true, channel: 2);
        expect(repo.trackMuted(2), isTrue);

        // A partially-muted track is not "muted": trackMuted mirrors setMute's
        // whole-track reading, every lane of it.
        repo.setLaneMute(muted: false, channel: 2, lane: 1);
        expect(repo.trackMuted(2), isFalse);

        repo.setMute(muted: false, channel: 2);
        expect(repo.trackMuted(2), isFalse);
      },
    );

    test('setVolume changes track gain without overwriting part levels', () {
      engine.nextSnapshot = _playingTracksSnapshot(3);
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneCount(channel: 2, count: 3);
      addTearDown(repo.dispose);

      repo.setLaneVolume(0.7, channel: 2, lane: 1);
      expect(repo.setVolume(0.4, channel: 2), EngineResult.ok);
      expect(engine.trackLevels[2], 0.4);
      expect(repo.state.tracks[2].volume, 0.4);
      expect(engine.laneVol[(2, 1)], 0.7);
      expect(engine.laneVol[(2, 0)] ?? 1, 1);
      expect(engine.laneVol[(2, 2)] ?? 1, 1);
    });

    test('clearing a muted multi-lane track unmutes every lane (so a later '
        'record/overdub is audible)', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneCount(channel: 1, count: 2)
        ..setMute(muted: true, channel: 1);
      addTearDown(repo.dispose);
      expect(engine.laneMute[(1, 0)], isTrue);
      expect(engine.laneMute[(1, 1)], isTrue);

      // The clear path (engine clear + track-level unmute, as the bloc/cubit do).
      repo
        ..clear(channel: 1)
        ..setMute(muted: false, channel: 1);

      // Regression: lane 1 must not stay muted (only lane 0 got it before).
      expect(engine.laneMute[(1, 0)], isFalse);
      expect(engine.laneMute[(1, 1)], isFalse);
    });

    test('recording onto a PLAYING track (overdub) unmutes every lane, like a '
        'fresh take does', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneCount(channel: 0, count: 2)
        ..setMute(muted: true);
      addTearDown(repo.dispose);
      expect(engine.laneMute[(0, 0)], isTrue);
      expect(engine.laneMute[(0, 1)], isTrue);

      // Track 0 is playing -> this record() starts an overdub.
      engine.nextSnapshot = _playingSnapshot;
      repo.record();

      expect(engine.laneMute[(0, 0)], isFalse);
      expect(engine.laneMute[(0, 1)], isFalse);
      expect(engine.calls, contains('record'));
    });

    test('detectLoopback forwards the engine result', () {
      engine.loopback = const le.LoopbackInfo(
        available: true,
        kind: le.LoopbackKind.monitor,
        deviceName: 'Monitor of Built-in',
      );
      final repo = buildRepo();
      final info = repo.detectLoopback();
      expect(info.available, isTrue);
      expect(info.kind, LoopbackKind.monitor);
      expect(engine.calls, contains('detectLoopback'));
    });
  });

  group('tempo grid + click + count-in (A4b)', () {
    test('setTempo is deferred until running, then re-applied', () {
      final repo = buildRepo()..setTempo(140);
      expect(engine.lastTempoBpm, isNull); // not running yet

      repo.startEngine(const EngineConfig());
      expect(engine.tempoRestores, [
        (bpm: 140.0, source: le.TempoSource.manual),
      ]);
    });

    test('setTempo applies immediately while running', () {
      buildRepo()
        ..startEngine(const EngineConfig())
        ..setTempo(90);
      expect(engine.lastTempoBpm, 90);
    });

    test(
      'an unset tempo is never pushed on start (0 would clamp up to 30)',
      () {
        buildRepo().startEngine(const EngineConfig());
        expect(engine.lastTempoBpm, isNull);
      },
    );

    test('setTempo re-applies on every restart (device change)', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setTempo(128);
      expect(engine.lastTempoBpm, 128);

      // A restart (reconnect / device switch) resets the engine's tempo grid
      // to the tempo-free defaults, so the remembered tempo must be pushed
      // again.
      engine.lastTempoBpm = null;
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.tempoRestores, [
        (bpm: 128.0, source: le.TempoSource.manual),
      ]);
    });

    test('scaleLoopBars reaches the running engine (#1936)', () {
      final repo = buildRepo();
      expect(repo.scaleLoopBars(double: true), EngineResult.notRunning);
      expect(engine.scaledLoopBars, isEmpty);
      repo.startEngine(const EngineConfig());
      expect(repo.scaleLoopBars(double: true), EngineResult.ok);
      expect(repo.scaleLoopBars(double: false), EngineResult.ok);
      expect(engine.scaledLoopBars, [true, false]);
    });

    test('the transport says when the tempo is settling, and the playheads '
        "carry the take's estimate (#1936)", () async {
      engine.nextSnapshot = _playingSnapshot.copyWith(
        tempoSettling: true,
        tempoBpm: 140,
        tempoSource: le.TempoSource.derived,
        loopBars: 4,
        loopBeats: 16,
        tempoEstimateBpm: 92.5,
        tempoConfidence: 0.8,
      );
      final repo = buildRepo();
      addTearDown(repo.dispose);
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero);

      expect(repo.lastState.transport.tempoSettling, isTrue);
      // The provisional reading is not shown while it settles.
      expect(repo.lastState.transport.tempoBpm, 0);
      expect(repo.lastState.transport.tempoSource, TempoSource.none);
      expect(repo.lastState.transport.loopBars, 0);
      expect(repo.lastState.transport.loopBeats, 0);
      expect(repo.playhead.tempoEstimateBpm, 92.5);
      expect(repo.playhead.tempoConfidence, closeTo(0.8, 1e-6));
    });

    test('clearTempo needs the running engine', () {
      final repo = buildRepo()..setTempo(140);
      expect(repo.clearTempo(), EngineResult.notRunning);
      expect(engine.calls, isNot(contains('clearTempo')));
      repo.startEngine(const EngineConfig());
      expect(engine.tempoRestores, [
        (bpm: 140.0, source: le.TempoSource.manual),
      ]);
    });

    test('a cleared tempo is not pushed again on restart', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setTempo(128);
      expect(repo.clearTempo(), EngineResult.ok);
      expect(engine.calls, contains('clearTempo'));
      expect(repo.sessionTransport.tempoBpm, 0);
      expect(repo.sessionTransport.tempoSource, TempoSource.none);
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.tempoRestores, isEmpty);
    });

    test('a refused clear keeps the tempo for restart', () {
      engine.clearTempoResult = le.EngineResult.notReady;
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setTempo(128);
      expect(repo.clearTempo(), EngineResult.notReady);
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.tempoRestores, [
        (bpm: 128.0, source: le.TempoSource.manual),
      ]);
    });

    test('setTimeSignature is deferred until running, then re-applied', () {
      final repo = buildRepo()..setTimeSignature(3, 4);
      expect(engine.lastTimeSignature, isNull); // not running yet

      repo.startEngine(const EngineConfig());
      expect(engine.lastTimeSignature, (3, 4));
    });

    test('setTimeSignature applies immediately while running', () {
      buildRepo()
        ..startEngine(const EngineConfig())
        ..setTimeSignature(5, 8);
      expect(engine.lastTimeSignature, (5, 8));
    });

    test('tapTempo forwards to the engine and is never remembered', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..tapTempo();
      expect(engine.calls, contains('tapTempo'));

      // A momentary action, not remembered state: a restart never replays it.
      engine.calls.clear();
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.calls, isNot(contains('tapTempo')));
    });

    test('setSyncTempo is deferred until running, then re-applied', () {
      final repo = buildRepo()..setSyncTempo(on: false);
      expect(engine.lastSyncTempo, isNull); // not running yet

      repo.startEngine(const EngineConfig());
      expect(engine.lastSyncTempo, isFalse);
    });

    test(
      'The full timing tuple is deferred until running, then re-applied',
      () {
        final repo = buildRepo()
          ..setRecordTimingSettings(
            defaultTiming: RecordTiming.immediately,
            rememberedDivision: GridDivision.eighth,
            trackOverrides: {},
          );
        expect(engine.lastQuantizeDiv, isNull); // not running yet

        repo.startEngine(const EngineConfig());
        expect(engine.lastQuantizeDiv, le.GridDivision.eighth);
      },
    );

    test('setClickMode is deferred until running, then re-applied', () {
      final repo = buildRepo()..setClickMode(ClickMode.playRec);
      expect(engine.lastClickMode, isNull); // not running yet

      repo.startEngine(const EngineConfig());
      expect(engine.lastClickMode, le.ClickMode.playRec);
    });

    test('setClickOutput is deferred until running, then re-applied', () {
      final repo = buildRepo()..setClickOutput(0x3);
      expect(engine.lastClickOutput, isNull); // not running yet

      repo.startEngine(const EngineConfig());
      expect(engine.lastClickOutput, 0x3);
    });

    test('setClickVolume is deferred until running, then re-applied', () {
      final repo = buildRepo()..setClickVolume(0.5);
      expect(engine.lastClickVolume, isNull); // not running yet

      repo.startEngine(const EngineConfig());
      expect(engine.lastClickVolume, 0.5);
    });

    test('setClickVolume applies immediately while running', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      // The start re-applied the default (unity).
      expect(engine.lastClickVolume, 1.0);

      repo.setClickVolume(0.25);
      expect(engine.lastClickVolume, 0.25);
    });

    test('record-start count is deferred until running, then re-applied', () {
      final repo = buildRepo()
        ..setRecordStartSettings(
          countInBars: 2,
          soundStart: false,
          editKind: RecordStartEditKind.countIn,
        );
      expect(engine.lastCountIn, isNull); // not running yet

      repo.startEngine(const EngineConfig());
      expect(engine.lastCountIn, 2);
    });

    test('record-start count rejects a negative without changing the pair', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      expect(
        repo.setRecordStartSettings(
          countInBars: -3,
          soundStart: false,
          editKind: RecordStartEditKind.countIn,
        ),
        EngineResult.invalid,
      );
      expect(engine.lastCountIn, 0);
      expect(engine.lastAutoRecord, isFalse);
      expect(repo.recordStartSettings, (countInBars: 0, soundStart: false));
    });

    test('setLooperMode is deferred until running, then re-applied', () {
      final repo = buildRepo()..setLooperMode(LooperMode.sync);
      expect(engine.lastLooperMode, isNull); // not running yet

      repo.startEngine(const EngineConfig());
      expect(engine.lastLooperMode, le.LooperMode.sync);
    });

    test('setLooperMode applies immediately while running', () {
      buildRepo()
        ..startEngine(const EngineConfig())
        ..setLooperMode(LooperMode.band);
      expect(engine.lastLooperMode, le.LooperMode.band);
    });

    test('the grid-off defaults (signature 4/4, sync on, quantize div/click/ '
        'count-in off, looper mode multi) still re-apply on a plain start', () {
      buildRepo().startEngine(const EngineConfig());
      expect(engine.lastTimeSignature, (4, 4));
      expect(engine.lastSyncTempo, isTrue);
      expect(engine.lastQuantizeDiv, le.GridDivision.off);
      expect(engine.lastClickMode, le.ClickMode.off);
      expect(engine.lastClickOutput, 0);
      expect(engine.lastClickVolume, 1.0);
      expect(engine.lastCountIn, 0);
      expect(engine.lastLooperMode, le.LooperMode.multi);
    });

    test('signature, sync, quantize div, click mode/output/volume, count-in, '
        'and looper mode re-apply on every restart (device change)', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setTimeSignature(3, 4)
        ..setSyncTempo(on: false)
        ..setRecordTimingSettings(
          defaultTiming: RecordTiming.immediately,
          rememberedDivision: GridDivision.bar,
          trackOverrides: {},
        )
        ..setClickMode(ClickMode.rec)
        ..setClickOutput(0x1)
        ..setClickVolume(0.7)
        ..setRecordStartSettings(
          countInBars: 4,
          soundStart: false,
          editKind: RecordStartEditKind.countIn,
        )
        ..setLooperMode(LooperMode.free);

      engine
        ..lastTimeSignature = null
        ..lastSyncTempo = null
        ..lastQuantizeDiv = null
        ..lastClickMode = null
        ..lastClickOutput = null
        ..lastClickVolume = null
        ..lastCountIn = null
        ..lastLooperMode = null;
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());

      expect(engine.lastTimeSignature, (3, 4));
      expect(engine.lastSyncTempo, isFalse);
      expect(engine.lastQuantizeDiv, le.GridDivision.bar);
      expect(engine.lastClickMode, le.ClickMode.rec);
      expect(engine.lastClickOutput, 0x1);
      expect(engine.lastClickVolume, 0.7);
      expect(engine.lastCountIn, 4);
      expect(engine.lastLooperMode, le.LooperMode.free);
    });

    test('setTrackLengthPreset is deferred until running, then re-applied', () {
      engine.nextSnapshot = _playingTracksSnapshot(3);
      final repo = buildRepo()
        ..setLooperMode(LooperMode.free)
        ..setTrackLengthPreset(channel: 1, bars: 4);
      expect(engine.trackLengthPreset, isEmpty); // not running yet

      repo.startEngine(const EngineConfig());
      expect(engine.trackLengthPreset[1], 4);
    });

    test('setTrackLengthPreset applies immediately while running', () {
      engine.nextSnapshot = _playingTracksSnapshot(3);
      buildRepo()
        ..setLooperMode(LooperMode.free)
        ..startEngine(const EngineConfig())
        ..setTrackLengthPreset(channel: 2, bars: 8);
      expect(engine.trackLengthPreset[2], 8);
    });

    test('null length override resumes the default across restart', () {
      engine.nextSnapshot = _playingTracksSnapshot(3);
      final repo = buildRepo()
        ..setLooperMode(LooperMode.free)
        ..startEngine(const EngineConfig())
        ..setTrackLengthPreset(channel: 1, bars: 4);
      expect(engine.trackLengthPreset[1], 4);

      repo.setTrackLengthPreset(channel: 1, bars: null);
      expect(engine.trackLengthPreset[1], 0);

      // A restart no longer replays the cleared preset.
      engine.trackLengthPreset.clear();
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.trackLengthPreset[1], 0);
      expect(repo.trackLengthPresetOverrides, isEmpty);
    });

    test(
      'per-track length presets re-apply on every restart (device change)',
      () {
        engine.nextSnapshot = _playingTracksSnapshot(3);
        final repo = buildRepo()
          ..setLooperMode(LooperMode.free)
          ..startEngine(const EngineConfig())
          ..setTrackLengthPreset(channel: 1, bars: 3);
        expect(engine.trackLengthPreset[1], 3);

        engine.trackLengthPreset.clear();
        repo
          ..stopEngine()
          ..startEngine(const EngineConfig());
        expect(engine.trackLengthPreset[1], 3);
      },
    );

    test('crownPrimary is deferred until running, then re-applied', () {
      final repo = buildRepo()..crownPrimary(channel: 2);
      expect(engine.lastCrownedChannel, isNull); // not running yet

      repo.startEngine(const EngineConfig());
      expect(engine.lastCrownedChannel, 2);
    });

    test('timingTrackGate is the engine answer, and open while stopped', () {
      final repo = buildRepo();
      engine.timingTrackGates[1] = le.LooperModeGate.spans;
      expect(repo.timingTrackGate(channel: 1), LooperModeGate.open);
      repo.startEngine(const EngineConfig());
      expect(repo.timingTrackGate(channel: 0), LooperModeGate.open);
      expect(repo.timingTrackGate(channel: 1), LooperModeGate.spans);
    });

    test('crownPrimary applies immediately while running', () {
      buildRepo()
        ..startEngine(const EngineConfig())
        ..crownPrimary(channel: 5);
      expect(engine.lastCrownedChannel, 5);
    });

    test('a crown is pushed once and never re-applied on restart — the engine '
        'owns it, and a restarted rig is empty, so it has no crown', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..crownPrimary(channel: 4);
      expect(engine.lastCrownedChannel, 4);

      engine.lastCrownedChannel = null;
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.lastCrownedChannel, isNull);
    });

    test('a crown requested while stopped lands on the next start, once', () {
      final repo = buildRepo()
        ..crownPrimary(channel: 3)
        ..startEngine(const EngineConfig());
      expect(engine.lastCrownedChannel, 3);

      engine.lastCrownedChannel = null;
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.lastCrownedChannel, isNull);
    });

    test('a never-crowned track does not push crownPrimary on start', () {
      buildRepo().startEngine(const EngineConfig());
      expect(engine.lastCrownedChannel, isNull);
    });

    test('setRhythmTracks reaches the engine, the state and every later start '
        '(SEG-203)', () {
      final repo = buildRepo();
      expect(repo.state.transport.rhythmTracks, {0});
      expect(repo.setRhythmTracks({0, 2}), EngineResult.ok);
      expect(engine.lastRhythmMask, 0x5);

      engine.lastRhythmMask = null;
      repo.startEngine(const EngineConfig());
      expect(engine.lastRhythmMask, 0x5);
      expect(repo.state.transport.rhythmTracks, {0, 2});

      expect(repo.setRhythmTracks({8}), EngineResult.invalid);
      expect(engine.lastRhythmMask, 0x5);
      expect(repo.setRhythmTracks({}), EngineResult.ok);
      expect(engine.lastRhythmMask, 0);
    });

    test('setOneShot is deferred until running, then re-applied', () {
      final repo = buildRepo()..setOneShot(channel: 1, oneShot: true);
      expect(engine.trackOneShot, isEmpty); // not running yet

      repo.startEngine(const EngineConfig());
      expect(engine.trackOneShot[1], isTrue);
    });

    test('setOneShot applies immediately while running', () {
      buildRepo()
        ..startEngine(const EngineConfig())
        ..setOneShot(channel: 2, oneShot: true);
      expect(engine.trackOneShot[2], isTrue);
    });

    test('setOneShot(false) retains an explicit Loop override', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setOneShot(channel: 1, oneShot: true);
      expect(engine.trackOneShot[1], isTrue);

      repo.setOneShot(channel: 1, oneShot: false);
      expect(engine.trackOneShot[1], isFalse);

      // A restart retains the custom Loop choice.
      engine.trackOneShot.clear();
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.trackOneShot[1], isFalse);
    });

    test(
      'per-track one-shot flags re-apply on every restart (device change)',
      () {
        final repo = buildRepo()
          ..startEngine(const EngineConfig())
          ..setOneShot(channel: 3, oneShot: true);
        expect(engine.trackOneShot[3], isTrue);

        engine.trackOneShot.clear();
        repo
          ..stopEngine()
          ..startEngine(const EngineConfig());
        expect(engine.trackOneShot[3], isTrue);
      },
    );

    test('TransportState projects snapshot fields while Hear click requires '
        'an accepted receipt', () {
      engine.nextSnapshot = const EngineSnapshot(
        isRunning: true,
        sampleRate: 48000,
        bufferFrames: 128,
        framesProcessed: 0,
        xrunCount: 0,
        inputRms: 0,
        inputPeak: 0,
        outputRms: 0,
        latencyState: le.LatencyState.idle,
        measuredLatencyMs: -1,
        tempoBpm: 128,
        tempoSource: le.TempoSource.manual,
        tsNum: 3,
        syncTempo: false,
        quantizeDiv: le.GridDivision.quarter,
        loopBars: 4,
        currentBeat: 2,
        clickMode: le.ClickMode.playRec,
        clickMask: 0x3,
        clickVolume: 0.8,
        countInBars: 2,
        countingIn: true,
        countInBeatsLeft: 3,
        looperMode: le.LooperMode.band,
        primaryTrack: 2,
        songQueuedTrack: 1,
        songQueueProgress: 0.375,
        songLastSection: 2,
        songQueueRecord: true,
        outputPeak: 0.5,
        // The crown only projects onto a track that holds a completed
        // take (see `resolvedPrimaryTrack`), so give the designated
        // channel one.
        tracks: [
          TrackSnapshot.empty(),
          TrackSnapshot.empty(),
          TrackSnapshot(
            state: le.TrackState.playing,
            volume: 1,
            muted: false,
            lengthFrames: 4,
            undoDepth: 0,
            rms: 0,
            peak: 0,
          ),
        ],
      );

      final transport = buildRepo().state.transport;
      expect(transport.tempoBpm, 128);
      expect(transport.tempoSource, TempoSource.manual);
      expect(transport.tsNum, 3);
      expect(transport.tsDen, 4);
      expect(transport.syncTempo, isFalse);
      expect(transport.quantizeDiv, GridDivision.quarter);
      expect(transport.loopBars, 4);
      expect(transport.currentBeat, 2);
      // Raw callback progress is not an accepted Hear click command. The
      // repository has not settled any request, so retain its accepted Off.
      // click_mode_receipt_test covers the pending-to-settled transition.
      expect(transport.clickMode, ClickMode.off);
      expect(transport.clickMask, 0x3);
      expect(transport.clickVolume, closeTo(0.8, 1e-9));
      // The count-in is the repository's own held value (slice 2b), not
      // the engine's mirror: nothing was set here, so it reads off even
      // though the snapshot says 2.
      expect(transport.countInBars, 0);
      expect(transport.countingIn, isTrue);
      expect(transport.countInBeatsLeft, 3);
      expect(transport.looperMode, LooperMode.band);
      expect(transport.primaryTrack, 2);
      // The Song queue is the engine's own fact, carried as it is (#1077).
      expect(transport.songQueuedTrack, 1);
      expect(transport.songQueueProgress, 0.375);
      expect(transport.songLastSection, 2);
      expect(transport.songQueueRecord, isTrue);
    });

    group('resolvedPrimaryTrack', () {
      const playing = TrackSnapshot(
        state: le.TrackState.playing,
        volume: 1,
        muted: false,
        lengthFrames: 4,
        undoDepth: 0,
        rms: 0,
        peak: 0,
      );
      const recording = TrackSnapshot(
        state: le.TrackState.recording,
        volume: 1,
        muted: false,
        lengthFrames: 2,
        undoDepth: 0,
        rms: 0,
        peak: 0,
      );
      const empty = TrackSnapshot.empty();

      test('is the designation when that track holds a completed take', () {
        expect(resolvedPrimaryTrack(2, [playing, empty, playing]), 2);
      });

      test('falls onto the lowest recorded track while the designated one is '
          'empty (its clear kept the designation, D18)', () {
        expect(resolvedPrimaryTrack(2, [empty, playing, empty, playing]), 1);
      });

      test('is none for an empty session, or one still on its first take', () {
        expect(resolvedPrimaryTrack(-1, [empty, empty]), -1);
        expect(resolvedPrimaryTrack(0, [recording, empty]), -1);
        expect(resolvedPrimaryTrack(-1, const []), -1);
      });

      test('never trusts an out-of-range designation', () {
        expect(resolvedPrimaryTrack(7, [empty, playing]), 1);
      });

      test('projects onto TransportState.primaryTrack', () {
        engine.nextSnapshot = const EngineSnapshot(
          isRunning: true,
          sampleRate: 48000,
          bufferFrames: 128,
          framesProcessed: 0,
          xrunCount: 0,
          inputRms: 0,
          inputPeak: 0,
          outputRms: 0,
          latencyState: le.LatencyState.idle,
          measuredLatencyMs: -1,
          primaryTrack: 3,
          tracks: [empty, playing, empty, empty],
        );
        final transport = buildRepo().state.transport;
        expect(transport.primaryTrack, 1);
        // The raw designation stays, for the Band section rule (#1323).
        expect(transport.primaryDesignation, 3);
      });
    });

    test('TransportState defaults to the tempo-free grid-off values', () {
      final transport = buildRepo().state.transport;
      expect(transport.tempoBpm, 0);
      expect(transport.tempoSource, TempoSource.none);
      expect(transport.tsNum, 4);
      expect(transport.tsDen, 4);
      expect(transport.syncTempo, isTrue);
      expect(transport.quantizeDiv, GridDivision.off);
      expect(transport.loopBars, 0);
      expect(transport.currentBeat, 0);
      expect(transport.clickMode, ClickMode.off);
      expect(transport.clickMask, 0);
      expect(transport.clickVolume, 1);
      expect(transport.countInBars, 0);
      expect(transport.countingIn, isFalse);
      expect(transport.countInBeatsLeft, 0);
      expect(transport.looperMode, LooperMode.multi);
      expect(transport.primaryTrack, -1);
    });
  });

  group('applySession', () {
    /// A snapshot with eight settled-empty tracks (the post-clear state), so
    /// the apply's settle wait passes immediately.
    EngineSnapshot clearedSnapshot() => EngineSnapshot(
      isRunning: true,
      devicePresent: true,
      sampleRate: 48000,
      bufferFrames: 128,
      framesProcessed: 0,
      xrunCount: 0,
      inputRms: 0,
      inputPeak: 0,
      outputRms: 0,
      latencyState: le.LatencyState.idle,
      measuredLatencyMs: -1,
      tracks: List.generate(8, (_) => const TrackSnapshot.empty()),
    );

    /// A single-lane (lane 0) rig track holding one live layer of [pcm].
    SessionRigTrack rigTrack(
      int channel,
      Float32List pcm, {
      double volume = 1,
      bool muted = false,
      int outputMask = 0x3,
      int inputChannel = 0,
      bool reversed = false,
      int anchorLap = 0,
      int transposeSemitones = 0,
    }) => SessionRigTrack(
      fadeAmount: 1,
      reversed: reversed,
      channel: channel,
      anchorLap: anchorLap,
      transposeSemitones: transposeSemitones,
      lanes: [
        SessionRigLane(
          lane: 0,
          layers: [RecordedSamples(pcm)],
          volume: volume,
          muted: muted,
          outputMask: outputMask,
          inputChannel: inputChannel,
        ),
      ],
    );

    test('Session import fails when its lane mute is refused', () async {
      final refusing = _RefusingLaneMuteEngine()..refuseMute = true;
      engine = refusing..nextSnapshot = clearedSnapshot();
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      await expectLater(
        repo.applySession(
          SessionRig(
            baseLengthFrames: 4,
            tracks: [
              rigTrack(0, Float32List.fromList([1, 1, 1, 1]), muted: true),
            ],
          ),
          clearPollInterval: Duration.zero,
        ),
        throwsStateError,
      );
      expect(repo.laneMuted(0, 0), isFalse);
      expect(engine.laneMute[(0, 0)], isFalse);
    });

    test('each take is imported with the lap it was played on before the '
        'commit (#854)', () async {
      engine.nextSnapshot = clearedSnapshot();
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      await repo.applySession(
        SessionRig(
          baseLengthFrames: 4,
          tracks: [
            rigTrack(0, Float32List.fromList([1, 1, 1, 1])),
            rigTrack(
              1,
              Float32List.fromList([1, 1, 1, 1, 2, 2, 2, 2]),
              anchorLap: 1,
            ),
          ],
        ),
        clearPollInterval: Duration.zero,
      );
      // Lap 0 is what an import leaves, so only track 1 asks for its lap.
      expect(engine.importedAnchors, {1: 1});
      expect(
        engine.calls.indexOf('importAnchor'),
        lessThan(engine.calls.indexOf('commitSession')),
      );
    });

    test('a reversed track recalls reversed, and only after its install '
        'is confirmed', () async {
      engine.nextSnapshot = clearedSnapshot();
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      final pcm = Float32List.fromList([1, 1, 1, 1]);
      await repo.applySession(
        SessionRig(
          baseLengthFrames: 4,
          tracks: [rigTrack(0, pcm, reversed: true), rigTrack(1, pcm)],
        ),
        clearPollInterval: Duration.zero,
      );
      expect(engine.installedReverses, {0: true});
      expect(repo.state.tracks[0].reversed, isTrue);
      expect(repo.state.tracks[1].reversed, isFalse);

      engine.installReverseResult = le.EngineResult.notReady;
      await expectLater(
        repo.applySession(
          SessionRig(
            baseLengthFrames: 4,
            tracks: [rigTrack(0, pcm, reversed: true)],
          ),
          clearPollInterval: Duration.zero,
        ),
        throwsStateError,
      );
      // Only the first load committed: the refused install stopped the second.
      expect(
        engine.calls.where((call) => call == 'commitSession'),
        hasLength(1),
      );
      expect(repo.state.tracks[0].state, TrackState.empty);
      expect(repo.state.tracks[0].reversed, isFalse);
    });

    test('the pitches are installed before the commit and the speed after '
        'it; a refused pitch fails the load before it commits', () async {
      engine.nextSnapshot = clearedSnapshot();
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      final pcm = Float32List.fromList([1, 1, 1, 1]);
      SessionRig rig(SpeedFactor speed) => SessionRig(
        baseLengthFrames: 4,
        speed: speed,
        transposeBypass: true,
        tracks: [rigTrack(0, pcm), rigTrack(1, pcm, transposeSemitones: -7)],
      );
      await repo.applySession(
        rig(SpeedFactor.half),
        clearPollInterval: Duration.zero,
      );
      expect(engine.lastTransposeBypass, isTrue);
      expect(engine.installedTransposes, {1: -7});
      expect(repo.state.tracks[1].transpose.stored, -7);
      expect(engine.lastSpeed, le.SpeedFactor.half);

      engine
        ..lastSpeed = null
        ..lastTransposeBypass = null
        ..transposeResult = le.EngineResult.notReady;
      await expectLater(
        repo.applySession(
          rig(SpeedFactor.twice),
          clearPollInterval: Duration.zero,
        ),
        throwsStateError,
      );
      expect(
        engine.calls.where((call) => call == 'commitSession'),
        hasLength(1),
      );
      expect(engine.lastSpeed, isNull);
      // The bypass comes last, so the failed load asked for none.
      expect(engine.lastTransposeBypass, isNull);
    });

    test('an empty rig starts without the bypass a reopen kept', () {
      engine.nextSnapshot = clearedSnapshot().copyWith(transposeBypass: true);
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      expect(engine.lastTransposeBypass, isFalse);
    });

    test('a rig with a take keeps the bypass a reopen kept', () {
      engine.nextSnapshot = _playingSnapshot.copyWith(transposeBypass: true);
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      expect(engine.lastTransposeBypass, isNull);
    });

    test('the Quantize bypass a reopen kept goes with the last take and '
        'stays with one (SEG-306)', () {
      engine.nextSnapshot = clearedSnapshot().copyWith(
        loopQuantizeBypass: true,
      );
      final empty = buildRepo()..startEngine(const EngineConfig());
      addTearDown(empty.dispose);
      expect(engine.settingCalls, [
        (kind: 'quantizeBypass', channel: null, value: false),
      ]);
      expect(engine.lastTransposeBypass, isNull);

      engine.settingCalls.clear();
      engine.nextSnapshot = _playingSnapshot.copyWith(loopQuantizeBypass: true);
      final playing = buildRepo()..startEngine(const EngineConfig());
      addTearDown(playing.dispose);
      expect(engine.settingCalls, isEmpty);
    });

    test('a pitch past an octave is refused before the rig is cleared', () {
      engine.nextSnapshot = clearedSnapshot();
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      expect(
        repo.applySession(
          SessionRig(
            baseLengthFrames: 4,
            tracks: [
              rigTrack(
                0,
                Float32List.fromList([1, 1, 1, 1]),
                transposeSemitones: 13,
              ),
            ],
          ),
          clearPollInterval: Duration.zero,
        ),
        throwsStateError,
      );
      expect(engine.calls, isNot(contains('clear')));
    });

    test(
      'clears every track, imports stems, commits, and applies mix',
      () async {
        engine.nextSnapshot = clearedSnapshot();
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);

        final pcm = Float32List.fromList([1, 1, 1, 1]);
        await repo.applySession(
          SessionRig(
            baseLengthFrames: 4,
            tracks: [rigTrack(0, pcm, volume: 0.5, muted: true)],
          ),
          clearPollInterval: Duration.zero,
        );

        expect(
          engine.calls,
          containsAllInOrder(<String>[
            'clear',
            'clear',
            'beginLayer',
            'finalizeHistory',
            'commitSession',
            'setLaneMute',
            'setMix',
          ]),
        );
        expect(engine.importedTracks[0], pcm);
        expect(engine.committedBaseFrames, 4);
        expect(engine.committedLoopBeats, 0);
        expect(engine.laneVol[(0, 0)], 0.5);
        expect(engine.laneMute[(0, 0)], isTrue);
      },
    );

    test('commits the grid in beats: whole bars times the signature, or '
        'the saved beats of a sub-bar loop (#1168)', () async {
      final pcm = Float32List.fromList([1, 1, 1, 1]);
      for (final (rig, beats) in [
        (
          SessionRig(
            baseLengthFrames: 4,
            loopBars: 3,
            tsNum: 7,
            tsDen: 8,
            tracks: [rigTrack(0, pcm)],
          ),
          21,
        ),
        (
          SessionRig(
            baseLengthFrames: 4,
            loopBeats: 2,
            tracks: [rigTrack(0, pcm)],
          ),
          2,
        ),
      ]) {
        engine.nextSnapshot = clearedSnapshot();
        final repo = buildRepo()..startEngine(const EngineConfig());
        await repo.applySession(rig, clearPollInterval: Duration.zero);
        expect(engine.committedLoopBeats, beats);
        await repo.dispose();
      }
    });

    test('fires rigReplaced once on a successful apply — the explicit seam '
        '(the cleared window is transient, so the projection alone cannot '
        'announce the replacement)', () async {
      engine.nextSnapshot = clearedSnapshot();
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      final replacements = <void>[];
      final sub = repo.rigReplaced.listen(replacements.add);
      addTearDown(sub.cancel);

      await repo.applySession(
        SessionRig(
          baseLengthFrames: 4,
          tracks: [
            rigTrack(0, Float32List.fromList([1, 1, 1, 1])),
          ],
        ),
        clearPollInterval: Duration.zero,
      );
      // The listen microtask.
      await Future<void>.delayed(Duration.zero);

      expect(replacements, hasLength(1));
    });

    test('does not fire rigReplaced on a failed apply — a failed load leaves '
        'a stably empty rig the projection does announce', () async {
      // Never settles empty, so the apply's clear wait throws.
      engine.nextSnapshot = _playingSnapshot;
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      final replacements = <void>[];
      final sub = repo.rigReplaced.listen(replacements.add);
      addTearDown(sub.cancel);

      await expectLater(
        repo.applySession(
          const SessionRig(),
          clearPollInterval: Duration.zero,
          clearPollAttempts: 1,
        ),
        throwsStateError,
      );
      await Future<void>.delayed(Duration.zero);

      expect(replacements, isEmpty);
    });

    test('frees the loops before it, once the engine is done with them, and '
        'then loads (SEG-288)', () async {
      engine
        ..nextSnapshot = clearedSnapshot()
        ..releaseNotReadyCountdown = 2;
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      final pcm = Float32List.fromList([1, 2, 3, 4]);

      await repo.applySession(
        SessionRig(baseLengthFrames: 4, tracks: [rigTrack(0, pcm)]),
        clearPollInterval: Duration.zero,
      );

      expect(
        engine.calls.where((c) => c == 'releaseLoops' || c == 'beginLayer'),
        ['releaseLoops', 'releaseLoops', 'releaseLoops', 'beginLayer'],
      );
      expect(engine.importedLayers[(0, 0, 0)], pcm);
    });

    test('loads also when the engine never gives the loops back '
        '(SEG-288)', () async {
      engine
        ..nextSnapshot = clearedSnapshot()
        ..releaseNotReadyCountdown = 100;
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      final pcm = Float32List.fromList([1, 2, 3, 4]);

      await repo.applySession(
        SessionRig(baseLengthFrames: 4, tracks: [rigTrack(0, pcm)]),
        clearPollInterval: Duration.zero,
        clearPollAttempts: 3,
      );

      expect(engine.calls.where((c) => c == 'releaseLoops'), hasLength(3));
      expect(engine.importedLayers[(0, 0, 0)], pcm);
    });

    test('says whether the loops fit in memory, without their steps '
        '(SEG-300)', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      final rig = SessionRig(
        baseLengthFrames: 4,
        tracks: [rigTrack(0, Float32List(4)), rigTrack(1, Float32List(4))],
      );
      expect(repo.loopsFit(rig), isTrue); // not known: no limit
      engine.room = 32;
      expect(repo.loopsFit(rig), isTrue);
      engine.room = 31;
      expect(repo.loopsFit(rig), isFalse);
      expect(repo.loopsFit(rig, freed: 1), isTrue);
      engine.loopRoom = 32; // the loops may take part of the reserve
      expect(repo.loopsFit(rig), isTrue);
      engine
        ..loopRoom = null
        ..room = -1; // the reserve is in use
      expect(repo.loopsFit(const SessionRig()), isTrue);
    });

    for (final (:why, :recording, :at) in const [
      (
        why: 'made at another rate',
        recording: _RatedRecording(sampleRate: 96000, lengthFrames: 2),
        at: le.RecordedRate(96000, length: 2),
      ),
      (
        why: 'of the rate of the device that stands for another length',
        recording: _RatedRecording(sampleRate: 48000, lengthFrames: 5),
        at: le.RecordedRate(48000, length: 5),
      ),
      (
        why: 'the device could have made',
        recording: _RatedRecording(sampleRate: 48000, lengthFrames: 4),
        at: null,
      ),
    ]) {
      test('the engine is told the same of a recording $why when it is asked '
          'for the memory and when it loads it (SEG-288)', () async {
        engine
          ..nextSnapshot = clearedSnapshot()
          ..room = 16;
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);
        final rig = SessionRig(
          baseLengthFrames: recording.lengthFrames,
          tracks: [
            SessionRigTrack(
              fadeAmount: 1,
              reversed: false,
              channel: 0,
              lanes: [
                SessionRigLane(
                  lane: 0,
                  layers: [recording],
                  volume: 1,
                  muted: false,
                  outputMask: 0x3,
                  inputChannel: 0,
                ),
              ],
            ),
          ],
        );

        expect(repo.loopsFit(rig), isTrue);
        final asked = (frames: 4, recordedAt: at);
        expect(engine.measuredLayers.toSet(), {asked});

        engine.measuredLayers.clear();
        await repo.applySession(rig, clearPollInterval: Duration.zero);
        expect(engine.measuredLayers.toSet(), {asked});
        expect(engine.begunLayers, [asked]);
      });
    }

    test('asks the engine for its state as often for a long history of '
        'recordings as for a short one (SEG-288)', () async {
      Future<int> reads(int steps) async {
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);
        // Room for the loop and one of its steps.
        engine
          ..nextSnapshot = clearedSnapshot()
          ..room = 32
          ..snapshotCalls = 0;
        final rig = SessionRig(
          baseLengthFrames: 4,
          tracks: [
            SessionRigTrack(
              fadeAmount: 1,
              reversed: false,
              channel: 0,
              lanes: [
                SessionRigLane(
                  lane: 0,
                  layers: [
                    for (var i = 0; i <= steps; i++) const _RatedRecording(),
                  ],
                  volume: 1,
                  muted: false,
                  outputMask: 0x3,
                  inputChannel: 0,
                  history: TrackHistory([
                    for (var i = 0; i < steps; i++)
                      const HistoryEntry(HistoryKind.layer),
                  ], undoCount: steps),
                ),
              ],
            ),
          ],
        );
        expect(repo.loopsFit(rig), isTrue);
        await repo.applySession(rig, clearPollInterval: Duration.zero);
        return engine.snapshotCalls;
      }

      expect(await reads(100), await reads(2));
    });

    test('a recording that ends early fails the load and leaves no track '
        '(SEG-288)', () async {
      engine.nextSnapshot = clearedSnapshot();
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      await expectLater(
        repo.applySession(
          const SessionRig(
            baseLengthFrames: 4,
            tracks: [
              SessionRigTrack(
                fadeAmount: 1,
                reversed: false,
                channel: 0,
                lanes: [
                  SessionRigLane(
                    lane: 0,
                    layers: [_BrokenRecording()],
                    volume: 1,
                    muted: false,
                    outputMask: 0x3,
                    inputChannel: 0,
                  ),
                ],
              ),
            ],
          ),
          clearPollInterval: Duration.zero,
        ),
        throwsFormatException,
      );

      expect(engine.importedLayers, isEmpty);
      expect(engine.calls, isNot(contains('finalizeHistory')));
      expect(engine.calls, isNot(contains('commitSession')));
      expect(
        engine.calls.lastIndexOf('clear'),
        greaterThan(engine.calls.indexOf('beginLayer')),
      );
    });

    test('an empty rig imports nothing and establishes no master', () async {
      engine.nextSnapshot = clearedSnapshot();
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      await repo.applySession(
        const SessionRig(),
        clearPollInterval: Duration.zero,
      );

      expect(engine.calls, isNot(contains('beginLayer')));
      expect(engine.calls, isNot(contains('commitSession')));
      expect(engine.committedBaseFrames, isNull);
    });

    test('a restart after apply replays the LOADED mix, never the pre-load '
        'caches (F2a/F2b)', () async {
      engine.nextSnapshot = clearedSnapshot();
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        // Pre-load rig: remembered volume + mute on track 2.
        ..setLaneVolume(0.9, channel: 2, lane: 0)
        ..setLaneMute(muted: true, channel: 2, lane: 0);
      addTearDown(repo.dispose);

      await repo.applySession(
        SessionRig(
          baseLengthFrames: 4,
          tracks: [
            rigTrack(0, Float32List.fromList([1, 1, 1, 1]), volume: 0.5),
          ],
        ),
        clearPollInterval: Duration.zero,
      );

      // A device restart replays only the loaded session's mix.
      engine.laneVol.clear();
      engine.laneMute.clear();
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());

      expect(engine.laneVol[(0, 0)], 0.5);
      expect(engine.laneVol[(2, 0)], 1);
      expect(engine.laneVol.values.where((gain) => gain != 1), [0.5]);
      expect(engine.laneMute, {(0, 0): false});
    });

    test('resets a stale length preset to AUTO when the loaded session leaves '
        'it undefined (A6)', () async {
      engine.nextSnapshot = clearedSnapshot();
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        // A live/prior session left track 0 at a 4-bar preset.
        ..setLooperMode(LooperMode.free)
        ..setTrackLengthPreset(channel: 0, bars: 4);
      addTearDown(repo.dispose);
      expect(engine.trackLengthPreset[0], 4);

      // The loaded session's track 0 has content but no preset (AUTO),
      // and it says nothing at all about track 1.
      await repo.applySession(
        SessionRig(
          baseLengthFrames: 4,
          tracks: [
            rigTrack(0, Float32List.fromList([1, 1, 1, 1])),
          ],
        ),
        clearPollInterval: Duration.zero,
      );

      expect(engine.trackLengthPreset[0], 0);
      expect(engine.trackLengthPreset[1], 0);

      // A restart replays only the loaded (AUTO) value, not the stale 4.
      engine.trackLengthPreset.clear();
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.trackLengthPreset[0], 0);
    });

    test("applies the loaded session's own nonzero length preset per track "
        '(A6)', () async {
      engine.nextSnapshot = clearedSnapshot();
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      await repo.applySession(
        SessionRig(
          baseLengthFrames: 4,
          looperMode: LooperMode.free,
          trackLengthPresetOverrides: const {0: 8},
          tracks: [
            rigTrack(0, Float32List.fromList([1, 1, 1, 1])),
          ],
        ),
        clearPollInterval: Duration.zero,
      );

      expect(engine.trackLengthPreset[0], 8);
    });

    test(
      'resets a stale one-shot flag when the loaded session leaves it '
      'undefined (B5c) — mirrors the A6 length-preset reset above, since '
      'a_one_shot survives `clear` by the same "setting, not content" rule',
      () async {
        engine.nextSnapshot = clearedSnapshot();
        final repo = buildRepo()
          ..startEngine(const EngineConfig())
          // A live/prior session left track 0 marked One Shot.
          ..setOneShot(channel: 0, oneShot: true);
        addTearDown(repo.dispose);
        expect(engine.trackOneShot[0], isTrue);

        // The loaded session's track 0 has content but is not One Shot, and
        // it says nothing at all about track 1.
        await repo.applySession(
          SessionRig(
            baseLengthFrames: 4,
            tracks: [
              rigTrack(0, Float32List.fromList([1, 1, 1, 1])),
            ],
          ),
          clearPollInterval: Duration.zero,
        );

        expect(engine.trackOneShot[0], isFalse);
        expect(engine.trackOneShot[1], isFalse);

        // A restart explicitly replays Loop for every physical track, not the
        // stale Once value from the previous session.
        engine.trackOneShot.clear();
        repo
          ..stopEngine()
          ..startEngine(const EngineConfig());
        expect(engine.trackOneShot[0], isFalse);
        expect(engine.trackOneShot[1], isFalse);
      },
    );

    test(
      "applies the loaded session's own one-shot flag per track (B5c)",
      () async {
        engine.nextSnapshot = clearedSnapshot();
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);

        await repo.applySession(
          SessionRig(
            baseLengthFrames: 4,
            trackOneShotOverrides: const {0: true},
            tracks: [
              rigTrack(0, Float32List.fromList([1, 1, 1, 1])),
            ],
          ),
          clearPollInterval: Duration.zero,
        );

        expect(engine.trackOneShot[0], isTrue);
      },
    );

    test(
      'restores a One Shot flag pre-armed on a CONTENT-LESS channel via '
      'the override map: channel 1 has no '
      'SessionRigTrack (no content), so only the session-level set can '
      'restore it — a plain per-track restore would silently drop it',
      () async {
        engine.nextSnapshot = clearedSnapshot();
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);

        await repo.applySession(
          SessionRig(
            baseLengthFrames: 4,
            tracks: [
              rigTrack(0, Float32List.fromList([1, 1, 1, 1])),
            ],
            trackOneShotOverrides: const {1: true},
          ),
          clearPollInterval: Duration.zero,
        );

        expect(engine.trackOneShot, {
          for (var channel = 0; channel < 8; channel++) channel: channel == 1,
        });

        // Restored through the remembered cache too, so a restart replays it.
        engine.trackOneShot.clear();
        repo
          ..stopEngine()
          ..startEngine(const EngineConfig());
        expect(engine.trackOneShot, {
          for (var channel = 0; channel < 8; channel++) channel: channel == 1,
        });
      },
    );

    test('rejects an out-of-range playback override without '
        'pushing an invalid ninth channel to the engine', () async {
      engine.nextSnapshot = clearedSnapshot();
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      final priorEngineChoices = Map<int, bool>.of(engine.trackOneShot);
      final priorRememberedChoices = repo.trackOneShotOverrides;

      await expectLater(
        repo.applySession(
          SessionRig(
            baseLengthFrames: 4,
            tracks: [
              rigTrack(0, Float32List.fromList([1, 1, 1, 1])),
            ],
            trackOneShotOverrides: const {8: true},
          ),
          clearPollInterval: Duration.zero,
        ),
        throwsA(isA<StateError>()),
      );

      expect(engine.trackOneShot.containsKey(8), isFalse);
      expect(engine.trackOneShot, priorEngineChoices);
      expect(repo.trackOneShotOverrides, priorRememberedChoices);
    });

    test('ignores an out-of-range rig.primaryTrack rather than pushing an '
        'invalid channel to the engine or poisoning the re-apply cache '
        '(the ninth channel is not in this native rig)', () async {
      engine.nextSnapshot = clearedSnapshot();
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      await repo.applySession(
        SessionRig(
          baseLengthFrames: 4,
          tracks: [
            rigTrack(0, Float32List.fromList([1, 1, 1, 1])),
          ],
          primaryTrack: 8,
        ),
        clearPollInterval: Duration.zero,
      );

      expect(engine.lastCrownedChannel, isNull);
    });

    test("applies the loaded session's looper mode and crown (B5c)", () async {
      engine.nextSnapshot = clearedSnapshot();
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      await repo.applySession(
        SessionRig(
          baseLengthFrames: 4,
          tracks: [
            rigTrack(0, Float32List.fromList([1, 1, 1, 1])),
          ],
          looperMode: LooperMode.band,
          primaryTrack: 1,
          rhythmTracks: const {1, 2, 8},
        ),
        clearPollInterval: Duration.zero,
      );

      expect(engine.lastLooperMode, le.LooperMode.band);
      expect(engine.lastCrownedChannel, 1);
      expect(engine.lastRhythmMask, 0x6);
    });

    test('pushes the looper mode BEFORE any content is imported, so a '
        "content-bearing session's mode is never dropped by the content rules "
        'content lock (B5c)', () async {
      engine.nextSnapshot = clearedSnapshot();
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      // `startEngine`'s own re-apply cascade (independent review of #295)
      // pushes a `setLooperMode` call of its own BEFORE `applySession` ever
      // runs — leaving it in `engine.calls` would let `indexOf` resolve to
      // that pre-existing call instead of `applySession`'s own, making
      // `modeIndex < importIndex` trivially true regardless of where
      // `applySession` actually places its mode push. Clear it first, like
      // every other test in this file that asserts on `engine.calls` after
      // `startEngine` (e.g. the effects test above).
      engine.calls.clear();

      await repo.applySession(
        SessionRig(
          baseLengthFrames: 4,
          tracks: [
            rigTrack(0, Float32List.fromList([1, 1, 1, 1])),
          ],
          looperMode: LooperMode.sync,
        ),
        clearPollInterval: Duration.zero,
      );

      final modeIndex = engine.calls.indexOf('setLooperMode');
      final importIndex = engine.calls.indexOf('beginLayer');
      expect(modeIndex, greaterThanOrEqualTo(0));
      expect(importIndex, greaterThanOrEqualTo(0));
      expect(modeIndex, lessThan(importIndex));
    });

    test('a session load resets the primary-track RE-APPLY CACHE when it '
        'defines no crown, even though the live engine keeps a prior crown '
        '(B5c, D18: no un-crown call exists on the live engine)', () async {
      engine.nextSnapshot = clearedSnapshot();
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        // A live/prior session crowned track 1.
        ..crownPrimary(channel: 1);
      addTearDown(repo.dispose);
      expect(engine.lastCrownedChannel, 1);

      // The loaded session defines no crown at all.
      engine.lastCrownedChannel = null;
      await repo.applySession(
        SessionRig(
          baseLengthFrames: 4,
          tracks: [
            rigTrack(0, Float32List.fromList([1, 1, 1, 1])),
          ],
        ),
        clearPollInterval: Duration.zero,
      );

      // No new crownPrimary call was pushed to the LIVE engine — D18's "no
      // un-crown call" means the prior crown is not (and cannot be) undone
      // here. This is the documented limitation, not a bug.
      expect(engine.lastCrownedChannel, isNull);

      // But the re-apply CACHE was reset: a subsequent restart does not
      // resurrect the stale crown.
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.lastCrownedChannel, isNull);
    });

    test(
      'a loaded take replaces an ineligible stale crown with its own channel',
      () async {
        final repo = buildRepo()
          ..startEngine(const EngineConfig())
          // A live/prior session crowned track 1.
          ..crownPrimary(channel: 1);
        addTearDown(repo.dispose);

        // Keep a stale raw crown to exercise projection's eligibility check.
        // Committed content is real: an unassigned imported rig falls back to
        // its lowest populated track, as the native commit does.
        engine.nextSnapshot = const EngineSnapshot(
          isRunning: true,
          devicePresent: true,
          sampleRate: 48000,
          bufferFrames: 128,
          framesProcessed: 0,
          xrunCount: 0,
          inputRms: 0,
          inputPeak: 0,
          outputRms: 0,
          latencyState: le.LatencyState.idle,
          measuredLatencyMs: -1,
          tracks: _nativeEmptySlots,
          primaryTrack: 1,
        );
        await repo.applySession(
          SessionRig(
            baseLengthFrames: 4,
            tracks: [
              rigTrack(0, Float32List.fromList([1, 1, 1, 1])),
            ],
          ),
          clearPollInterval: Duration.zero,
        );

        // The raw snapshot the UI would otherwise read straight off still
        // says 1 — but the projected state must not leak it.
        expect(engine.nextSnapshot.primaryTrack, 1);
        expect(repo.state.tracks[0].state, TrackState.stopped);
        expect(repo.state.transport.primaryTrack, 0);
      },
    );

    test('resets remembered chains the rig does not define — lane and '
        'monitor (F2c)', () async {
      engine.nextSnapshot = clearedSnapshot();
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(
          channel: 0,
          lane: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        )
        ..setMonitorEffects(
          input: 1,
          effects: [BuiltInEffect(type: TrackEffectType.reverb)],
        );
      addTearDown(repo.dispose);

      await repo.applySession(
        const SessionRig(),
        clearPollInterval: Duration.zero,
      );

      // Complete empty recipes remove both leftover chains atomically.
      expect(engine.recipes[(FxOwner.lane, 0, 0)]?.slots, isEmpty);
      expect(engine.recipes[(FxOwner.monitor, 1, 0)]?.slots, isEmpty);
      expect(repo.laneEffects(0, 0), isEmpty);
      expect(repo.monitorEffects(1), isEmpty);

      // And a restart replays nothing stale.
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.recipes[(FxOwner.lane, 0, 0)], isNull);
      expect(engine.recipes[(FxOwner.monitor, 1, 0)], isNull);
    });

    test('resets remembered TRACK-stage and MASTER chains the rig does not '
        'define, chain flags included (R17, the F2 class extended to the bus '
        'stages)', () async {
      engine.nextSnapshot = clearedSnapshot();
      // Session A: FX on two track buses and on the Master insert, with one
      // bus chain-DISABLED and the Master chain-disabled too.
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setTrackEffects(
          channel: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        )
        ..setTrackChainEnabled(channel: 1, enabled: false)
        ..setOutputEffects(
          bus: 0,
          effects: [BuiltInEffect(type: TrackEffectType.reverb)],
        )
        ..setOutputChainEnabled(bus: 0, enabled: false);
      addTearDown(repo.dispose);
      expect(engine.recipes[(FxOwner.track, 0, 0)]?.slots, hasLength(1));
      expect(engine.recipes[(FxOwner.output, 0, 0)]?.slots, hasLength(1));

      // Session B defines neither bus stage.
      await repo.applySession(
        const SessionRig(),
        clearPollInterval: Duration.zero,
      );

      // Engine chain lengths zeroed and every chain flag back to enabled.
      expect(engine.recipes[(FxOwner.track, 0, 0)]?.slots, isEmpty);
      expect(engine.recipes[(FxOwner.output, 0, 0)]?.slots, isEmpty);
      expect(engine.recipes[(FxOwner.track, 1, 0)]?.enabled, isTrue);
      expect(engine.recipes[(FxOwner.output, 0, 0)]?.enabled, isTrue);
      // Repository caches clean.
      expect(repo.trackEffects(0), isEmpty);
      expect(repo.outputEffects(0), isEmpty);
      expect(repo.trackChainEnabled(0), isTrue);
      expect(repo.trackChainEnabled(1), isTrue);
      expect(repo.outputChainEnabled(0), isTrue);
      expect(repo.allTrackChains(), isEmpty);

      // And a restart replays nothing stale.
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(engine.recipes[(FxOwner.track, 0, 0)], isNull);
      expect(engine.recipes[(FxOwner.output, 0, 0)], isNull);
    });

    test('applies the rig BUS stages, chain flags included (R17)', () async {
      engine.nextSnapshot = clearedSnapshot();
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      await repo.applySession(
        SessionRig(
          trackChains: {
            0: FxChainEnvelope(
              entries: [BuiltInEffect(type: TrackEffectType.delay)],
            ),
            1: const FxChainEnvelope(chainEnabled: false),
          },
          outputChains: {
            0: FxChainEnvelope(
              chainEnabled: false,
              entries: [BuiltInEffect(type: TrackEffectType.filter)],
            ),
          },
        ),
        clearPollInterval: Duration.zero,
      );

      expect(
        engine.recipes[(FxOwner.track, 0, 0)]?.slots.single.type.code,
        TrackEffectType.delay.code,
      );
      expect(engine.recipes[(FxOwner.track, 1, 0)]?.enabled, isFalse);
      expect(
        engine.recipes[(FxOwner.output, 0, 0)]?.slots.single.type.code,
        TrackEffectType.filter.code,
      );
      expect(engine.recipes[(FxOwner.output, 0, 0)]?.enabled, isFalse);
      expect(repo.trackChainEnabled(1), isFalse);
      expect(repo.outputChainEnabled(0), isFalse);

      // The caches are truthful: a restart reproduces the loaded bus chains.
      repo
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(
        engine.recipes[(FxOwner.track, 0, 0)]?.slots.single.type.code,
        TrackEffectType.delay.code,
      );
      expect(
        engine.recipes[(FxOwner.output, 0, 0)]?.slots.single.type.code,
        TrackEffectType.filter.code,
      );
    });

    test('resets a remembered bus chain on a channel this engine cannot own, '
        'even when the rig "defines" it — the bounded apply cannot push it, so '
        'skipping the reset would strand the leftover', () async {
      engine.nextSnapshot = clearedSnapshot();
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      // A chain remembered for a channel beyond this engine's track count —
      // e.g. a cache left by a manifest saved on a build with more tracks.
      repo.setTrackEffects(
        channel: 8,
        effects: [BuiltInEffect(type: TrackEffectType.drive)],
      );
      expect(repo.trackEffects(8), isNotEmpty);

      await repo.applySession(
        SessionRig(
          trackChains: {
            8: FxChainEnvelope(
              entries: [BuiltInEffect(type: TrackEffectType.reverb)],
            ),
          },
        ),
        clearPollInterval: Duration.zero,
      );

      // Not applied (out of range) and therefore reset, not left behind.
      expect(repo.trackEffects(8), isEmpty);
      expect(repo.allTrackChains(), isEmpty);
    });

    test(
      'drops an out-of-range remembered lane chain on session load',
      () async {
        engine.nextSnapshot = clearedSnapshot();
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);
        expect(
          repo.setLaneEffects(
            channel: 8,
            lane: 0,
            effects: [BuiltInEffect(type: TrackEffectType.drive)],
          ),
          EngineResult.ok,
        );
        await repo.applySession(
          SessionRig(
            laneChains: {
              (8, 0): FxChainEnvelope(
                entries: [BuiltInEffect(type: TrackEffectType.reverb)],
              ),
            },
          ),
          clearPollInterval: Duration.zero,
        );
        expect(repo.laneEffects(8, 0), isEmpty);
        expect(repo.allLaneChains(), isEmpty);
      },
    );

    test('restores a lane envelope whole — entries, chain flag, and the '
        'inheritance marker (R13/R15)', () async {
      engine.nextSnapshot = clearedSnapshot();
      // A leftover disabled flag + marker on a DIFFERENT lane must not survive.
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneChainEnabled(channel: 1, lane: 0, enabled: false)
        ..setLaneChainMeta(channel: 1, lane: 0, inheritedFrom: [7]);
      addTearDown(repo.dispose);

      await repo.applySession(
        SessionRig(
          laneChains: {
            (0, 0): FxChainEnvelope(
              chainEnabled: false,
              meta: const FxChainMeta(inheritedFrom: [2, 3]),
              entries: [BuiltInEffect(type: TrackEffectType.drive)],
            ),
          },
          monitors: const [
            SessionRigMonitor(
              input: 0,
              mode: MonitorMode.on,
              outputMask: 0x3,
              volume: 1,
              muted: false,
              effects: [],
              chainEnabled: false,
            ),
          ],
        ),
        clearPollInterval: Duration.zero,
      );

      expect(repo.laneChainEnabled(0, 0), isFalse);
      expect(repo.laneChainInheritedFrom(0, 0), [2, 3]);
      expect(engine.recipes[(FxOwner.lane, 0, 0)]?.enabled, isFalse);
      // The undefined lane's leftover flag/marker are gone.
      expect(repo.laneChainEnabled(1, 0), isTrue);
      expect(repo.laneChainInheritedFrom(1, 0), isEmpty);
      // A monitor's chain flag restores from its own envelope too.
      expect(repo.monitorChainEnabled(0), isFalse);
      expect(engine.recipes[(FxOwner.monitor, 0, 0)]?.enabled, isFalse);
    });

    test(
      "restores the chain a lane's take was recorded through (#1713)",
      () async {
        engine.nextSnapshot = clearedSnapshot();
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);
        // At Pre: the image stands for a chain's Pre run (#1741).
        final printed = [
          BuiltInEffect(
            type: TrackEffectType.reverb,
            slotId: 'p',
            placement: FxPlacement.pre,
          ),
        ];
        final edited = [
          BuiltInEffect(
            type: TrackEffectType.drive,
            slotId: 'e',
            placement: FxPlacement.pre,
          ),
        ];

        await repo.applySession(
          SessionRig(
            laneChains: {
              (0, 0): FxChainEnvelope(
                meta: FxChainMeta(printed: printed),
                entries: edited,
              ),
              (0, 1): FxChainEnvelope(entries: printed),
            },
          ),
          clearPollInterval: Duration.zero,
        );

        // Edited after it was recorded: the save names what it was.
        expect(repo.lanePrintedWhenEdited(0, 0), printed);
        expect(repo.allLaneChains()[(0, 0)]!.meta!.printed, printed);
        // Not named: it was recorded through the chain it has.
        expect(repo.lanePrintedWhenEdited(0, 1), isNull);
        expect(repo.allLaneChains()[(0, 1)]!.meta, isNull);
      },
    );

    test('fully resets a leftover monitor the rig does not define — routing '
        'and mix, not just its chain (F2)', () async {
      engine.nextSnapshot = clearedSnapshot();
      // Session A left input 1 enabled with custom routing / mix.
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorInputMode(input: 1, mode: MonitorMode.on)
        ..setMonitorOutput(input: 1, mask: 0x4)
        ..setMonitorVolume(input: 1, volume: 0.3)
        ..setMonitorMute(input: 1, muted: true);
      addTearDown(repo.dispose);

      // Session B does not define input 1 at all.
      await repo.applySession(
        const SessionRig(),
        clearPollInterval: Duration.zero,
      );

      // The leftover monitor is fully reset to disabled defaults — an enabled
      // monitor from A can never keep sounding under B.
      expect(repo.monitorMode(1), MonitorMode.off);
      expect(repo.monitorOutput(1), 0x3);
      expect(repo.monitorVolume(1), 1);
      expect(repo.monitorMuted(1), isFalse);
      expect(engine.monitorInputEnabled[1], isFalse);
    });

    test("resets a leftover track's lane count/routing the rig omits — the "
        "engine must not keep session A's lanes for a record", () async {
      engine.nextSnapshot = clearedSnapshot();
      // Session A configured track 0 with two lanes recording inputs 3 and 5.
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneCount(channel: 0, count: 2)
        ..setLaneInput(channel: 0, lane: 0, inputChannel: 3)
        ..setLaneInput(channel: 0, lane: 1, inputChannel: 5)
        ..setLaneOutput(channel: 0, lane: 0, mask: 0x4);
      addTearDown(repo.dispose);
      expect(engine.laneCount[0], 2);

      // Session B leaves track 0 empty (defines no track 0). `clear` does not
      // reset the engine's lane_count/routing, so without the countermand a
      // record into track 0 would record 2 lanes on inputs 3+5.
      await repo.applySession(
        const SessionRig(),
        clearPollInterval: Duration.zero,
      );

      // Engine reset to a single fresh lane (lane 0 records input 0 to the
      // first output pair), matching the purged cache — no session-A leftover.
      expect(engine.laneCount[0], 1);
      expect(engine.laneInput[(0, 0)], 0);
      expect(engine.laneOutput[(0, 0)], 0x3);
      expect(repo.laneCount(0), 1);
    });

    test(
      'applies the rig chains and monitors through the cached setters',
      () async {
        engine.nextSnapshot = clearedSnapshot();
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);

        await repo.applySession(
          SessionRig(
            laneChains: {
              (1, 0): FxChainEnvelope(
                entries: [BuiltInEffect(type: TrackEffectType.delay)],
              ),
            },
            monitors: [
              SessionRigMonitor(
                input: 0,
                mode: MonitorMode.on,
                outputMask: 0x1,
                volume: 0.7,
                muted: false,
                effects: [BuiltInEffect(type: TrackEffectType.reverb)],
              ),
            ],
          ),
          clearPollInterval: Duration.zero,
        );

        expect(
          engine.recipes[(FxOwner.lane, 1, 0)]?.slots.single.type.code,
          TrackEffectType.delay.code,
        );
        expect(
          engine.recipes[(FxOwner.monitor, 0, 0)]?.slots.single.type.code,
          TrackEffectType.reverb.code,
        );
        expect(engine.monitorInputEnabled[0], isTrue);
        expect(engine.monitorOutput[0], 0x1);
        expect(engine.monitorVolume[0], 0.7);
        expect(engine.monitorMute[0], isFalse);

        // The caches are truthful: a restart reproduces the loaded chains.
        repo
          ..stopEngine()
          ..startEngine(const EngineConfig());
        expect(
          engine.recipes[(FxOwner.lane, 1, 0)]?.slots.single.type.code,
          TrackEffectType.delay.code,
        );
        expect(
          engine.recipes[(FxOwner.monitor, 0, 0)]?.slots.single.type.code,
          TrackEffectType.reverb.code,
        );
      },
    );

    test(
      'retries an import that races a not-yet-acked clear, then succeeds',
      () async {
        // The engine rejects the first couple of imports (the posted-clear ack
        // race); applySession retries and the import lands rather than failing.
        engine
          ..nextSnapshot = clearedSnapshot()
          ..importFailCountdown = 2;
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);

        final pcm = Float32List.fromList([1, 1, 1, 1]);
        await repo.applySession(
          SessionRig(baseLengthFrames: 4, tracks: [rigTrack(0, pcm)]),
          clearPollInterval: Duration.zero,
        );

        expect(engine.importFailCountdown, 0); // the retries were consumed
        expect(
          engine.importedTracks[0],
          pcm,
        ); // and the import ultimately landed
      },
    );

    test('throws when the engine never settles to cleared', () async {
      engine.nextSnapshot = _playingSnapshot;
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      await expectLater(
        repo.applySession(
          const SessionRig(),
          clearPollInterval: Duration.zero,
          clearPollAttempts: 2,
        ),
        throwsStateError,
      );
    });

    test('throws when a stem import is rejected', () async {
      engine
        ..nextSnapshot = clearedSnapshot()
        ..importResult = le.EngineResult.invalid;
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      await expectLater(
        repo.applySession(
          SessionRig(
            baseLengthFrames: 4,
            tracks: [
              rigTrack(0, Float32List.fromList([1, 1, 1, 1])),
            ],
          ),
          clearPollInterval: Duration.zero,
        ),
        throwsStateError,
      );
    });

    test(
      'imports every lane of a multi-lane track and restores per-lane mix',
      () async {
        engine.nextSnapshot = clearedSnapshot();
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);

        final lane0 = Float32List.fromList([1, 1, 1, 1]);
        final lane1 = Float32List.fromList([2, 2, 2, 2]);
        await repo.applySession(
          SessionRig(
            baseLengthFrames: 4,
            tracks: [
              SessionRigTrack(
                fadeAmount: 1,
                reversed: false,
                channel: 0,
                lanes: [
                  SessionRigLane(
                    lane: 0,
                    layers: [RecordedSamples(lane0)],
                    volume: 0.5,
                    muted: false,
                    outputMask: 0x1,
                    inputChannel: 0,
                  ),
                  SessionRigLane(
                    lane: 1,
                    layers: [RecordedSamples(lane1)],
                    volume: 0.25,
                    muted: true,
                    outputMask: 0x2,
                    inputChannel: 1,
                  ),
                ],
              ),
            ],
          ),
          clearPollInterval: Duration.zero,
        );

        expect(engine.importedLanes[(0, 0)], lane0);
        expect(engine.importedLanes[(0, 1)], lane1);
        expect(engine.laneVol[(0, 0)], 0.5);
        expect(engine.laneVol[(0, 1)], 0.25);
        expect(engine.laneMute[(0, 1)], isTrue);
        // Per-lane routing is restored too, not just the mix.
        expect(engine.laneInput[(0, 0)], 0);
        expect(engine.laneInput[(0, 1)], 1);
        expect(engine.laneOutput[(0, 0)], 0x1);
        expect(engine.laneOutput[(0, 1)], 0x2);
        expect(engine.laneCount[0], 2);
        expect(repo.laneCount(0), 2);
      },
    );

    test(
      'imports every overdub layer in order and finalizes the undo/redo stacks',
      () async {
        engine.nextSnapshot = clearedSnapshot();
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);

        final undo0 = Float32List.fromList([1, 1, 1, 1]);
        final live = Float32List.fromList([2, 2, 2, 2]);
        final redo0 = Float32List.fromList([3, 3, 3, 3]);
        // An overdub beneath the live image; above it a Peel marker (no
        // image) and then an overdub image (#1164).
        const history = TrackHistory([
          HistoryEntry(HistoryKind.layer),
          HistoryEntry(HistoryKind.peel),
          HistoryEntry(HistoryKind.layer),
        ], undoCount: 1);
        await repo.applySession(
          SessionRig(
            baseLengthFrames: 4,
            tracks: [
              SessionRigTrack(
                fadeAmount: 1,
                reversed: false,
                channel: 0,
                lanes: [
                  SessionRigLane(
                    lane: 0,
                    layers: [
                      RecordedSamples(undo0),
                      RecordedSamples(live),
                      RecordedSamples(redo0),
                    ],
                    volume: 1,
                    muted: false,
                    outputMask: 0x3,
                    inputChannel: 0,
                    history: history,
                  ),
                ],
              ),
            ],
          ),
          clearPollInterval: Duration.zero,
        );

        expect(engine.importedLayers[(0, 0, 0)], undo0);
        expect(engine.importedLayers[(0, 0, 1)], live);
        expect(engine.importedLayers[(0, 0, 2)], redo0);
        expect(engine.importedLayers.containsKey((0, 0, 3)), isFalse);
        // The reconstructed stacks are published with their kinds.
        expect(engine.finalizedHistory[0], history.toEngine);
      },
    );

    test(
      'imports each heard image right behind its layer, and none for a layer '
      'without one (#1713)',
      () async {
        engine.nextSnapshot = clearedSnapshot();
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);

        final undo0 = Float32List.fromList([1, 1]);
        final live = Float32List.fromList([2, 2]);
        final heard0 = Float32List.fromList([.5, -.5, .5, -.5]);
        await repo.applySession(
          SessionRig(
            baseLengthFrames: 2,
            tracks: [
              SessionRigTrack(
                fadeAmount: 1,
                reversed: false,
                channel: 0,
                lanes: [
                  SessionRigLane(
                    lane: 0,
                    layers: [RecordedSamples(undo0), RecordedSamples(live)],
                    heard: [RecordedSamples(heard0, channels: 2), null],
                    volume: 1,
                    muted: false,
                    outputMask: 0x3,
                    inputChannel: 0,
                    history: const TrackHistory([
                      HistoryEntry(HistoryKind.layer),
                    ], undoCount: 1),
                  ),
                ],
              ),
            ],
          ),
          clearPollInterval: Duration.zero,
        );

        expect(engine.importedHeard, {(0, 0, 0): heard0});
        final imports = engine.calls
            .where((c) => c == 'beginLayer' || c == 'beginLayerHeard')
            .toList();
        expect(imports, ['beginLayer', 'beginLayerHeard', 'beginLayer']);
      },
    );

    test('retries a heard image the engine is not ready for (#1713)', () async {
      engine
        ..nextSnapshot = clearedSnapshot()
        ..importHeardNotReadyCountdown = 2;
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      final heard = Float32List.fromList([.5, -.5, .5, -.5]);
      await repo.applySession(
        SessionRig(
          baseLengthFrames: 2,
          tracks: [
            SessionRigTrack(
              fadeAmount: 1,
              reversed: false,
              channel: 0,
              lanes: [
                SessionRigLane(
                  lane: 0,
                  layers: [
                    RecordedSamples(Float32List.fromList([1, 1])),
                  ],
                  heard: [RecordedSamples(heard, channels: 2)],
                  volume: 1,
                  muted: false,
                  outputMask: 0x3,
                  inputChannel: 0,
                ),
              ],
            ),
          ],
        ),
        clearPollInterval: Duration.zero,
      );

      expect(engine.importedHeard, {(0, 0, 0): heard});
      expect(engine.calls.where((c) => c == 'beginLayerHeard'), hasLength(3));
    });

    test(
      'finalizes length edits with every image at its own length (#1168)',
      () async {
        engine.nextSnapshot = clearedSnapshot();
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);

        final original = Float32List.fromList([1, 2, 3, 4]);
        final doubled = Float32List.fromList([1, 2, 3, 4, 1, 2, 3, 4]);
        const history = TrackHistory([
          HistoryEntry(HistoryKind.length),
          HistoryEntry(HistoryKind.length, start: 4),
        ], undoCount: 1);
        await repo.applySession(
          SessionRig(
            baseLengthFrames: 4,
            tracks: [
              SessionRigTrack(
                fadeAmount: 1,
                reversed: false,
                channel: 0,
                lanes: [
                  SessionRigLane(
                    lane: 0,
                    layers: [
                      RecordedSamples(original),
                      RecordedSamples(doubled),
                      RecordedSamples(original),
                    ],
                    volume: 1,
                    muted: false,
                    outputMask: 0x3,
                    inputChannel: 0,
                    history: history,
                  ),
                ],
              ),
            ],
          ),
          clearPollInterval: Duration.zero,
        );

        expect(engine.finalizedHistory[0], history.toEngine);
        expect(engine.finalizedLengths[0], [4, 8, 4]);
      },
    );
  });

  group('chain and monitor read accessors', () {
    test('allLaneChains and allMonitors expose the remembered chains', () {
      final repo = buildRepo()
        ..setLaneEffects(
          channel: 1,
          lane: 2,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        )
        ..setMonitorEffects(
          input: 3,
          effects: [BuiltInEffect(type: TrackEffectType.echo)],
        );
      addTearDown(repo.dispose);

      final lanes = repo.allLaneChains();
      expect(lanes.keys, [(1, 2)]);
      expect(
        (lanes[(1, 2)]!.entries.single as BuiltInEffect).type,
        TrackEffectType.drive,
      );
      expect(lanes[(1, 2)]!.chainEnabled, isTrue);
      final monitors = repo.allMonitors();
      expect(monitors.keys, [3]);
      expect(
        (monitors[3]!.effects.single as BuiltInEffect).type,
        TrackEffectType.echo,
      );
    });

    test('allLaneChains enumerates a lane that carries ONLY a disabled chain '
        'flag or an inheritance marker — state a chain-keyed enumeration would '
        'silently drop on save', () {
      final repo = buildRepo()
        ..setLaneChainEnabled(channel: 0, lane: 1, enabled: false)
        ..setLaneChainMeta(channel: 2, lane: 0, inheritedFrom: [3]);
      addTearDown(repo.dispose);

      final lanes = repo.allLaneChains();
      expect(lanes.keys.toSet(), {(0, 1), (2, 0)});
      expect(lanes[(0, 1)]!.chainEnabled, isFalse);
      expect(lanes[(0, 1)]!.entries, isEmpty);
      expect(lanes[(2, 0)]!.meta?.inheritedFrom, [3]);
    });

    test('allTrackChains and masterChainEnvelope expose the remembered bus '
        'stages, flag-only channels included', () {
      final repo = buildRepo()
        ..setTrackEffects(
          channel: 1,
          effects: [BuiltInEffect(type: TrackEffectType.reverb)],
        )
        ..setTrackChainEnabled(channel: 2, enabled: false)
        ..setOutputEffects(
          bus: 0,
          effects: [BuiltInEffect(type: TrackEffectType.filter)],
        )
        ..setOutputChainEnabled(bus: 0, enabled: false);
      addTearDown(repo.dispose);

      final tracks = repo.allTrackChains();
      expect(tracks.keys.toSet(), {1, 2});
      expect(
        (tracks[1]!.entries.single as BuiltInEffect).type,
        TrackEffectType.reverb,
      );
      expect(tracks[1]!.chainEnabled, isTrue);
      expect(tracks[2]!.entries, isEmpty);
      expect(tracks[2]!.chainEnabled, isFalse);

      final master = repo.outputChainEnvelope(0);
      expect(
        (master.entries.single as BuiltInEffect).type,
        TrackEffectType.filter,
      );
      expect(master.chainEnabled, isFalse);
    });

    test('masterChainEnvelope reads as the empty enabled envelope when no '
        'Master chain is configured', () {
      final repo = buildRepo();
      addTearDown(repo.dispose);

      expect(repo.outputChainEnvelope(0), const FxChainEnvelope());
    });

    test('allMonitors captures an enabled DRY monitor (no FX chain)', () {
      // The regression that dropped dry monitors on save: an enabled input with
      // an empty chain must still be enumerated so it round-trips through a
      // session save/load.
      final repo = buildRepo()
        ..setMonitorInputMode(input: 2, mode: MonitorMode.on)
        ..setMonitorOutput(input: 2, mask: 0x2);
      addTearDown(repo.dispose);

      final monitors = repo.allMonitors();
      expect(monitors.keys, [2]);
      expect(monitors[2]!.mode, MonitorMode.on);
      expect(monitors[2]!.outputMask, 0x2);
      expect(monitors[2]!.effects, isEmpty);
    });

    test('allMonitors omits inputs equal to the disabled default', () {
      // Touching a monitor back to the default (or a no-op setter) leaves no
      // meaningful state, so it must not bloat the enumeration / bundle.
      final repo = buildRepo()
        ..setMonitorInputMode(input: 1, mode: MonitorMode.on)
        ..setMonitorInputMode(input: 1, mode: MonitorMode.off)
        ..setMonitorOutput(input: 1, mask: 0x3) // the default mask
        ..setMonitorVolume(input: 1, volume: 1) // unity (default)
        ..setMonitorMute(input: 1, muted: false); // default
      addTearDown(repo.dispose);

      expect(repo.allMonitors(), isEmpty);
    });

    test('allMonitors captures volume / mute / output-varied monitors', () {
      final repo = buildRepo()
        ..setMonitorVolume(input: 0, volume: 0.4)
        ..setMonitorMute(input: 1, muted: true)
        ..setMonitorOutput(input: 2, mask: 0x1);
      addTearDown(repo.dispose);

      final monitors = repo.allMonitors();
      expect(monitors.keys.toSet(), {0, 1, 2});
      expect(monitors[0]!.volume, closeTo(0.4, 1e-6));
      expect(monitors[1]!.muted, isTrue);
      expect(monitors[2]!.outputMask, 0x1);
    });

    test(
      'monitor config getters read the remembered intent (with defaults)',
      () {
        final repo = buildRepo();
        addTearDown(repo.dispose);

        expect(repo.monitorMode(0), MonitorMode.off);
        expect(repo.monitorOutput(0), 0x3);
        expect(repo.monitorVolume(0), 1);
        expect(repo.monitorMuted(0), isFalse);

        repo
          ..setMonitorInputMode(input: 0, mode: MonitorMode.on)
          ..setMonitorOutput(input: 0, mask: 0x1)
          ..setMonitorVolume(input: 0, volume: 0.4)
          ..setMonitorMute(input: 0, muted: true);

        expect(repo.monitorMode(0), MonitorMode.on);
        expect(repo.monitorOutput(0), 0x1);
        expect(repo.monitorVolume(0), 0.4);
        expect(repo.monitorMuted(0), isTrue);
      },
    );
  });

  group('reconnect supervisor', () {
    late StreamController<void> reconnectTicker;

    setUp(() => reconnectTicker = StreamController<void>.broadcast());
    tearDown(() => reconnectTicker.close());

    LooperRepository buildSupervised() => LooperRepository(
      engine: engine,
      ticker: ticker.stream,
      reconnectTicker: reconnectTicker.stream,
    );

    EngineSnapshot runningSnapshot({
      required bool devicePresent,
      int trackCount = 0,
    }) => EngineSnapshot(
      isRunning: true,
      devicePresent: devicePresent,
      sampleRate: 48000,
      bufferFrames: 128,
      framesProcessed: 0,
      xrunCount: 0,
      inputRms: 0,
      inputPeak: 0,
      outputRms: 0,
      latencyState: le.LatencyState.idle,
      measuredLatencyMs: -1,
      tracks: _nativeSlots([
        for (var channel = 0; channel < trackCount; channel++)
          const TrackSnapshot.empty(),
      ]),
    );

    const pinned = le.AudioDevice(
      id: 'out-1',
      name: 'Scarlett 2i2',
      isDefault: false,
      isInput: false,
    );
    const captureDevice = le.AudioDevice(
      id: 'in-1',
      name: 'Built-in Mic',
      isDefault: false,
      isInput: true,
    );
    const otherDevice = le.AudioDevice(
      id: 'out-2',
      name: 'Headphones',
      isDefault: false,
      isInput: false,
    );

    int startCount() => engine.calls.where((c) => c == 'start').length;
    int stopCount() => engine.calls.where((c) => c == 'stop').length;
    int reopenCount() => engine.calls.where((c) => c == 'reopen').length;

    for (final modeRequest in [false, true]) {
      test('reconnect cancels pending settings and replays confirmed rig '
          'modeRequest=$modeRequest', () async {
        engine.nextSnapshot = runningSnapshot(
          devicePresent: true,
          trackCount: 3,
        );
        final repo = buildSupervised()
          ..setLooperMode(LooperMode.free)
          ..setLengthSettings(defaultBars: 4, overrides: {0: 8})
          ..startEngine(const EngineConfig(playbackDeviceId: 'out-1'));
        addTearDown(repo.dispose);
        final sub = repo.looperState.listen((_) {});
        addTearDown(sub.cancel);
        await Future<void>.delayed(Duration.zero);
        engine
          ..commandsAreSettled = false
          ..publishLengthCommands = false
          ..publishModeCommands = false;
        expect(
          modeRequest
              ? repo.setLooperMode(LooperMode.multi)
              : repo.setDefaultLengthPreset(12),
          EngineResult.ok,
        );
        final abandoned = repo.settleLengthSettings();
        engine.nextSnapshot = runningSnapshot(
          devicePresent: false,
          trackCount: 3,
        );
        ticker.add(null);
        await Future<void>.delayed(Duration.zero);
        engine
          ..devices = const [pinned]
          ..publishLengthCommands = true
          ..publishModeCommands = true;
        reconnectTicker.add(null);
        await Future<void>.delayed(Duration.zero);
        expect(await abandoned, EngineResult.notReady);
        expect(repo.sessionTransport.deviceRunning, isTrue);
        engine.commandsAreSettled = true;
        expect(await repo.settleLengthSettings(), EngineResult.ok);
        expect(repo.sessionTransport.looperMode, LooperMode.free);
        expect(repo.sessionTransport.defaultLengthPresetBars, 4);
        expect(repo.trackLengthPresetOverrides, {0: 8});
        expect(engine.publishedLengths, {
          0: 8,
          for (var i = 1; i < 8; i++) i: 4,
        });
        expect(startCount(), 1);
        expect(reopenCount(), 1);
        expect(stopCount(), 1);
      });
    }

    test(
      'same-name reopen publishes a new lifetime for an identical snapshot',
      () async {
        engine.nextSnapshot = runningSnapshot(devicePresent: true);
        // At the warm-up buffer, so the reconnect opens the same config and
        // no warm-up moves the status (#1533).
        final repo = buildSupervised()
          ..startEngine(
            const EngineConfig(
              playbackDeviceId: 'out-1',
              bufferFrames: kWarmUpBufferFrames,
            ),
          );
        addTearDown(repo.dispose);
        final states = <LooperState>[];
        final sub = repo.looperState.listen(states.add);
        addTearDown(sub.cancel);
        await Future<void>.delayed(Duration.zero);

        engine.nextSnapshot = runningSnapshot(devicePresent: false);
        ticker.add(null);
        await Future<void>.delayed(Duration.zero);
        final before = repo.state;
        expect(before.status.isConnected, isTrue);
        expect(before.mixGeneration, repo.mixGeneration);
        states.clear();

        // The supervisor does a raw stop/start. Keep exactly the same running
        // native snapshot: no synthetic disconnected projection drives this.
        engine.devices = const [pinned];
        reconnectTicker.add(null);
        await Future<void>.delayed(Duration.zero);
        expect(startCount(), 1);
        expect(reopenCount(), 1);
        expect(stopCount(), 1);
        expect(states, isNotEmpty);
        expect(states.every((state) => state.status.isConnected), isTrue);
        final after = states.last;
        // The status is the same device status plus the reconnect's verdict
        // (the only field a reopen adds): everything else is identical.
        expect(after.status.reopen?.outcome, ReopenOutcome.retained);
        expect(
          after.status.toString().replaceAll(
            after.status.reopen.toString(),
            'null',
          ),
          before.status.toString(),
        );
        expect(after.transport, before.transport);
        expect(after.tracks, before.tracks);
        expect(after.mixGeneration, greaterThan(before.mixGeneration));
        expect(after.mixGeneration, repo.mixGeneration);
        expect(after, isNot(before));
      },
    );

    test('reopens a pinned device when it reappears', () async {
      engine.nextSnapshot = runningSnapshot(devicePresent: true);
      final repo = buildSupervised()
        ..startEngine(const EngineConfig(playbackDeviceId: 'out-1'));
      expect(startCount(), 1);

      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero);

      // Device is lost: snapshot reports present == false.
      engine.nextSnapshot = runningSnapshot(devicePresent: false);
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      // Still absent from enumeration → no reopen yet.
      engine.devices = const [];
      reconnectTicker.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(reopenCount(), 0);

      // Reappears → stop + material-preserving reopen on the same device.
      engine.devices = const [pinned];
      reconnectTicker.add(null);
      await Future<void>.delayed(Duration.zero);

      expect(engine.calls, containsAllInOrder(<String>['stop', 'reopen']));
      expect(startCount(), 1);
      expect(reopenCount(), 1);
      expect(engine.lastConfig?.playbackDeviceId, 'out-1');
    });

    test(
      'a reconnect re-applies the remembered rig (lanes + monitors)',
      () async {
        engine.nextSnapshot = runningSnapshot(
          devicePresent: true,
          trackCount: 1,
        );
        final repo = buildSupervised()
          ..startEngine(const EngineConfig(playbackDeviceId: 'out-1'))
          // Stage some live rig state: a monitor enable + a lane routing.
          ..setMonitorInputMode(input: 0, mode: MonitorMode.on)
          ..setLaneOutput(channel: 0, lane: 0, mask: 0x2);
        final sub = repo.looperState.listen((_) {});
        addTearDown(sub.cancel);
        await Future<void>.delayed(Duration.zero);

        final monitorReapplyBefore = engine.calls
            .where((c) => c == 'setMonitorInputEnabled')
            .length;
        final laneReapplyBefore = engine.calls
            .where((c) => c == 'setMix')
            .length;

        // Device lost, then reappears → reconnect.
        engine.nextSnapshot = runningSnapshot(
          devicePresent: false,
          trackCount: 1,
        );
        ticker.add(null);
        await Future<void>.delayed(Duration.zero);
        engine.devices = const [pinned];
        reconnectTicker.add(null);
        await Future<void>.delayed(Duration.zero);

        expect(reopenCount(), 1); // reconnected
        // The reconnect replayed the remembered rig onto the reopened engine
        // — it did not come back at defaults.
        expect(
          engine.calls.where((c) => c == 'setMonitorInputEnabled').length,
          greaterThan(monitorReapplyBefore),
        );
        expect(
          engine.calls.where((c) => c == 'setMix').length,
          greaterThan(laneReapplyBefore),
        );
        expect(engine.laneOutput[(0, 0)], 0x2);
      },
    );

    test('never restarts the system default on transient loss', () async {
      engine.nextSnapshot = runningSnapshot(devicePresent: true);
      final repo = buildSupervised()
        ..startEngine(const EngineConfig()); // empty device id = default
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero);

      engine.nextSnapshot = runningSnapshot(devicePresent: false);
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      // Even though the device "reappears", a default config is never pinned.
      engine.devices = const [pinned];
      reconnectTicker.add(null);
      await Future<void>.delayed(Duration.zero);

      expect(startCount(), 1);
      expect(engine.calls, isNot(contains('stop')));
    });

    test('a deliberate stop cancels reconnection', () async {
      engine.nextSnapshot = runningSnapshot(devicePresent: true);
      final repo = buildSupervised()
        ..startEngine(const EngineConfig(playbackDeviceId: 'out-1'));
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero);

      engine.nextSnapshot = runningSnapshot(devicePresent: false);
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      repo.stopEngine();
      final startsAfterStop = startCount();

      // The device reappears, but the user stopped — no auto-restart.
      engine.devices = const [pinned];
      reconnectTicker.add(null);
      await Future<void>.delayed(Duration.zero);

      expect(startCount(), startsAfterStop);
    });

    test('devicePresent is projected onto EngineStatus', () {
      engine.nextSnapshot = runningSnapshot(devicePresent: true);
      expect(buildSupervised().state.status.devicePresent, isTrue);
      engine.nextSnapshot = runningSnapshot(devicePresent: false);
      expect(buildSupervised().state.status.devicePresent, isFalse);
    });

    test('reopens a pinned capture device when it reappears', () async {
      engine.nextSnapshot = runningSnapshot(devicePresent: true);
      final repo = buildSupervised()
        ..startEngine(const EngineConfig(captureDeviceId: 'in-1'));
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero);

      engine.nextSnapshot = runningSnapshot(devicePresent: false);
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      // A playback device alone does not satisfy a pinned capture device.
      engine.devices = const [pinned];
      reconnectTicker.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(startCount(), 1);

      // The capture device returns → reopen.
      engine.devices = const [pinned, captureDevice];
      reconnectTicker.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(reopenCount(), 1);
      expect(engine.lastConfig?.captureDeviceId, 'in-1');
    });

    test(
      'does not retry a failed restart until the device list changes',
      () async {
        engine.nextSnapshot = runningSnapshot(devicePresent: true);
        final repo = buildSupervised()
          ..startEngine(const EngineConfig(playbackDeviceId: 'out-1'));
        final sub = repo.looperState.listen((_) {});
        addTearDown(sub.cancel);
        await Future<void>.delayed(Duration.zero);

        engine.nextSnapshot = runningSnapshot(devicePresent: false);
        ticker.add(null);
        await Future<void>.delayed(Duration.zero);

        // Device present, but the engine refuses to open it.
        engine
          ..devices = const [pinned]
          ..reopenResult = (
            result: le.EngineResult.device,
            outcome: le.ReopenOutcome.retained,
            droppedTracks: 0,
            openedRate: 0,
          );
        reconnectTicker.add(null);
        await Future<void>.delayed(Duration.zero);
        final stopsAfterFirst = stopCount();
        expect(reopenCount(), 1); // one failed reopen attempt

        // Same device list → no further thrash.
        reconnectTicker.add(null);
        await Future<void>.delayed(Duration.zero);
        expect(stopCount(), stopsAfterFirst);
        expect(reopenCount(), 1);

        // The list changes (a re-plug) → retry, and this time it succeeds.
        engine
          ..reopenResult = (
            result: le.EngineResult.ok,
            outcome: le.ReopenOutcome.retained,
            droppedTracks: 0,
            openedRate: 0,
          )
          ..devices = const [pinned, otherDevice];
        reconnectTicker.add(null);
        await Future<void>.delayed(Duration.zero);
        expect(reopenCount(), 2);
        expect(startCount(), 1);
      },
    );

    test('a refused attempt neither reopens nor consumes the device list; the '
        'next admissible tick reopens on the same list', () async {
      engine.nextSnapshot = runningSnapshot(devicePresent: true);
      final repo = buildSupervised()
        ..startEngine(const EngineConfig(playbackDeviceId: 'out-1'));
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero);

      engine.nextSnapshot = runningSnapshot(devicePresent: false);
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      // The device is back, but a Session boot fence holds the engine: the
      // attempt is refused outright — no raw stop, no reopen, and the device
      // list is NOT recorded as tried.
      repo.blockStartForSessionBoot();
      engine.devices = const [pinned];
      reconnectTicker.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(reopenCount(), 0);
      expect(stopCount(), 0);
      expect(repo.sessionTransport.deviceRunning, isTrue);

      // The fence lifts. The SAME device list now reopens — the refusal must
      // not have burned the one attempt this list gets.
      repo.clearSessionBootStartBlock();
      reconnectTicker.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(engine.calls, containsAllInOrder(<String>['stop', 'reopen']));
      expect(reopenCount(), 1);
      expect(stopCount(), 1);
    });

    test(
      'the reconnect verdict rides the status until the next deliberate start',
      () async {
        engine.nextSnapshot = runningSnapshot(
          devicePresent: true,
          trackCount: 2,
        );
        final repo = buildSupervised()
          ..startEngine(const EngineConfig(playbackDeviceId: 'out-1'));
        final sub = repo.looperState.listen((_) {});
        addTearDown(sub.cancel);
        await Future<void>.delayed(Duration.zero);
        expect(repo.state.status.reopen, isNull);

        engine.nextSnapshot = runningSnapshot(
          devicePresent: false,
          trackCount: 2,
        );
        ticker.add(null);
        await Future<void>.delayed(Duration.zero);
        engine
          ..devices = const [pinned]
          ..reopenResult = (
            result: le.EngineResult.ok,
            outcome: le.ReopenOutcome.retainedPartial,
            droppedTracks: 1 << 1,
            openedRate: 0,
          );
        reconnectTicker.add(null);
        await Future<void>.delayed(Duration.zero);
        final verdict = repo.state.status.reopen;
        expect(
          verdict,
          const EngineReopened(
            outcome: ReopenOutcome.retainedPartial,
            droppedTracks: 2,
            previousSampleRate: 48000,
            sampleRate: 48000,
          ),
        );
        expect(verdict!.droppedChannels, [1]);
        expect(verdict.keepsMaterial, isTrue);
        expect(verdict.retainedAll, isFalse);

        // A deliberate start is not a reconnect: the verdict is gone.
        repo
          ..stopEngine()
          ..startEngine(const EngineConfig(playbackDeviceId: 'out-1'));
        expect(repo.state.status.reopen, isNull);
      },
    );

    test(
      'a return the engine produces on its own, after an earlier partial '
      'reconnect, carries no verdict (the stale-notice repro, #1167)',
      () async {
        engine.nextSnapshot = runningSnapshot(
          devicePresent: true,
          trackCount: 8,
        );
        final repo = buildSupervised()
          ..startEngine(const EngineConfig(playbackDeviceId: 'out-1'));
        final sub = repo.looperState.listen((_) {});
        addTearDown(sub.cancel);
        await Future<void>.delayed(Duration.zero);

        // Episode 1: unplug, replug, partial reopen (track 2 dropped).
        engine.nextSnapshot = runningSnapshot(
          devicePresent: false,
          trackCount: 8,
        );
        ticker.add(null);
        await Future<void>.delayed(Duration.zero);
        engine
          ..devices = const [pinned]
          ..reopenResult = (
            result: le.EngineResult.ok,
            outcome: le.ReopenOutcome.retainedPartial,
            droppedTracks: 1 << 2,
            openedRate: 0,
          );
        reconnectTicker.add(null);
        await Future<void>.delayed(Duration.zero);
        expect(reopenCount(), 1);
        engine.nextSnapshot = runningSnapshot(
          devicePresent: true,
          trackCount: 8,
        );
        ticker.add(null);
        await Future<void>.delayed(Duration.zero);
        expect(repo.state.status.reopen?.droppedChannels, [2]);

        // Episode 2: the backend flips present 0 then 1 by itself (a reroute,
        // an interruption ending) and the poll sees the return before any
        // reconnect tick — nothing reopened for THIS return.
        engine.nextSnapshot = runningSnapshot(
          devicePresent: false,
          trackCount: 8,
        );
        ticker.add(null);
        await Future<void>.delayed(Duration.zero);
        expect(repo.state.status.devicePresent, isFalse);
        engine.nextSnapshot = runningSnapshot(
          devicePresent: true,
          trackCount: 8,
        );
        ticker.add(null);
        await Future<void>.delayed(Duration.zero);
        expect(reopenCount(), 1);
        expect(repo.state.status.devicePresent, isTrue);
        expect(
          repo.state.status.reopen,
          isNull,
          reason: 'a verdict belongs to the reopen that produced it',
        );
      },
    );

    test('a reopen whose rig replay rolls back carries its verdict through the '
        'next deliberate start, and only that one', () async {
      engine.nextSnapshot = runningSnapshot(devicePresent: true, trackCount: 8);
      final repo = buildSupervised()
        ..startEngine(const EngineConfig(playbackDeviceId: 'out-1'));
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero);
      engine.nextSnapshot = runningSnapshot(
        devicePresent: false,
        trackCount: 8,
      );
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);
      // The device comes back at another rate (every loop cleared) and the
      // replay's mix step is refused: the start rolls back.
      engine
        ..devices = const [pinned]
        ..reopenResult = (
          result: le.EngineResult.ok,
          outcome: le.ReopenOutcome.clearedRate,
          droppedTracks: 0,
          openedRate: 0,
        )
        ..mixResult = le.EngineResult.invalid;
      reconnectTicker.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(reopenCount(), 1);
      expect(repo.sessionTransport.deviceRunning, isFalse);
      expect(repo.state.status.reopen?.outcome, ReopenOutcome.clearedRate);

      // The player re-applies: the start that opens the rig again still
      // carries what the reopen did to the loops...
      engine.mixResult = le.EngineResult.ok;
      expect(
        repo.startEngine(const EngineConfig(playbackDeviceId: 'out-1')),
        EngineResult.ok,
      );
      expect(repo.state.status.reopen?.outcome, ReopenOutcome.clearedRate);
      // ...and the start after that is an ordinary one.
      repo.stopEngine();
      expect(
        repo.startEngine(const EngineConfig(playbackDeviceId: 'out-1')),
        EngineResult.ok,
      );
      expect(repo.state.status.reopen, isNull);
    });

    test('a reopen the engine refuses leaves no verdict', () async {
      engine.nextSnapshot = runningSnapshot(devicePresent: true);
      final repo = buildSupervised()
        ..startEngine(const EngineConfig(playbackDeviceId: 'out-1'));
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      await Future<void>.delayed(Duration.zero);
      engine.nextSnapshot = runningSnapshot(devicePresent: false);
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);
      engine
        ..devices = const [pinned]
        ..reopenResult = (
          result: le.EngineResult.device,
          outcome: le.ReopenOutcome.retained,
          droppedTracks: 0,
          openedRate: 0,
        );
      reconnectTicker.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(reopenCount(), 1);
      expect(repo.state.status.reopen, isNull);
    });

    test('devices() forwards to the engine enumeration, mapped to domain', () {
      engine.devices = const [pinned];
      final repo = buildSupervised();
      // The repository maps engine AudioDevice -> domain AudioDevice.
      expect(repo.devices(), const [
        AudioDevice(
          id: 'out-1',
          name: 'Scarlett 2i2',
          isDefault: false,
          isInput: false,
        ),
      ]);
      expect(engine.calls, contains('enumerateDevices'));
    });
  });

  group('dispose', () {
    test('disposes the engine and closes the stream', () async {
      final repo = buildRepo();
      await repo.dispose();
      expect(engine.calls, contains('dispose'));
    });
  });

  group('pluginCatalog', () {
    test('exposes a lazily-built, stable catalog over the engine', () {
      final repo = buildRepo();
      final catalog = repo.pluginCatalog;
      expect(catalog, isA<PluginCatalog>());
      // Lazy + cached: the same instance every read.
      expect(repo.pluginCatalog, same(catalog));
    });
  });

  group('slotId minting at the repository write boundary (A9)', () {
    test('setLaneEffects mints ids for id-less entries exactly once', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo.setLaneEffects(
        channel: 0,
        lane: 0,
        effects: [BuiltInEffect(type: TrackEffectType.drive)],
      );
      final minted = repo.laneEffects(0, 0).single.slotId;
      expect(minted, isNotNull);

      // Re-setting the same (already-minted) chain keeps the id — mint once.
      repo.setLaneEffects(channel: 0, lane: 0, effects: repo.laneEffects(0, 0));
      expect(repo.laneEffects(0, 0).single.slotId, minted);
    });

    test('ids are unique across entries, chains, and stages', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo
        ..setLaneEffects(
          channel: 0,
          lane: 0,
          effects: [
            BuiltInEffect(type: TrackEffectType.drive),
            BuiltInEffect(type: TrackEffectType.delay),
          ],
        )
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.echo)],
        )
        ..setTrackEffects(
          channel: 0,
          effects: [BuiltInEffect(type: TrackEffectType.filter)],
        )
        ..setOutputEffects(
          bus: 0,
          effects: [BuiltInEffect(type: TrackEffectType.reverb)],
        );

      final ids = [
        ...repo.laneEffects(0, 0).map((e) => e.slotId),
        repo.monitorEffects(0).single.slotId,
        repo.trackEffects(0).single.slotId,
        repo.outputEffects(0).single.slotId,
      ];
      expect(ids.every((id) => id != null), isTrue);
      expect(ids.toSet(), hasLength(ids.length));
    });

    test('ids survive param edits and reorders', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo.setLaneEffects(
        channel: 0,
        lane: 0,
        effects: [
          BuiltInEffect(type: TrackEffectType.drive),
          BuiltInEffect(type: TrackEffectType.delay),
        ],
      );
      final before = repo.laneEffects(0, 0).map((e) => e.slotId).toList();

      repo.setLaneEffectParam(
        channel: 0,
        lane: 0,
        index: 0,
        param: 0,
        value: 0.9,
      );
      expect(repo.laneEffects(0, 0).map((e) => e.slotId), before);

      // A reorder re-set through the boundary keeps each entry's id.
      repo.setLaneEffects(
        channel: 0,
        lane: 0,
        effects: repo.laneEffects(0, 0).reversed.toList(),
      );
      expect(repo.laneEffects(0, 0).map((e) => e.slotId), before.reversed);
    });
  });

  group('per-entry channel handling and level (slice 3e)', () {
    const channels = FxChannels(
      input: FxChannelInput.monoSum,
      output: FxChannelOutput.mono,
      placement: -0.5,
      level: 0.25,
    );

    test('rides a chain write to the engine, per entry', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo.setLaneEffects(
        channel: 0,
        lane: 0,
        effects: [
          BuiltInEffect(type: TrackEffectType.drive),
          BuiltInEffect(type: TrackEffectType.echo, channels: channels),
        ],
      );

      // The complete admitted recipe carries both slots' channel settings.
      final slots = engine.recipes[(FxOwner.lane, 0, 0)]!.slots;
      expect(slots[0].channels.level, 1.0);
      expect(slots[1].channels.level, 0.25);
      expect(slots[1].channels.output, le.FxChannelOutput.mono);
    });

    test('the setter names the instance by slot id, never by index', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo.setLaneEffects(
        channel: 0,
        lane: 0,
        effects: [
          BuiltInEffect(type: TrackEffectType.drive),
          BuiltInEffect(type: TrackEffectType.echo),
        ],
      );
      final second = repo.laneEffects(0, 0)[1].slotId!;

      expect(
        repo.setLaneEffectChannels(
          channel: 0,
          lane: 0,
          slotId: second,
          channels: channels,
        ),
        EngineResult.ok,
      );
      expect(repo.laneEffects(0, 0)[1].channels, channels);
      expect(repo.laneEffects(0, 0)[0].channels, FxChannels.defaults);
      expect(
        engine.recipes[(FxOwner.lane, 0, 0)]!.slots[1].channels.level,
        0.25,
      );

      // Reordering carries the settings with the entry, and the re-apply puts
      // them on the slot the entry now occupies.
      repo.setLaneEffects(
        channel: 0,
        lane: 0,
        effects: repo.laneEffects(0, 0).reversed.toList(),
      );
      expect(repo.laneEffects(0, 0)[0].channels, channels);
      final slots = engine.recipes[(FxOwner.lane, 0, 0)]!.slots;
      expect(slots[0].channels.level, 0.25);
      expect(slots[1].channels.level, 1.0);
    });

    test(
      'a refused channel tuple changes neither remembered nor native recipe',
      () {
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);
        expect(
          repo.setLaneEffects(
            channel: 0,
            lane: 0,
            effects: [BuiltInEffect(type: TrackEffectType.drive)],
          ),
          EngineResult.ok,
        );
        expect(
          repo.setMonitorEffects(
            input: 0,
            effects: [BuiltInEffect(type: TrackEffectType.drive)],
          ),
          EngineResult.ok,
        );
        final laneBefore = repo.laneEffects(0, 0).single;
        final monitorBefore = repo.monitorEffects(0).single;
        final nativeLane = engine.recipes[(FxOwner.lane, 0, 0)];
        final nativeMonitor = engine.recipes[(FxOwner.monitor, 0, 0)];
        engine.nextRecipeResult = le.EngineResult.notReady;
        expect(
          repo.setLaneEffectChannels(
            channel: 0,
            lane: 0,
            slotId: laneBefore.slotId!,
            channels: channels,
          ),
          EngineResult.notReady,
        );
        expect(
          repo.setMonitorEffectChannels(
            input: 0,
            slotId: monitorBefore.slotId!,
            channels: channels,
          ),
          EngineResult.notReady,
        );
        expect(repo.laneEffects(0, 0).single.channels, laneBefore.channels);
        expect(repo.monitorEffects(0).single.channels, monitorBefore.channels);
        expect(engine.recipes[(FxOwner.lane, 0, 0)], same(nativeLane));
        expect(engine.recipes[(FxOwner.monitor, 0, 0)], same(nativeMonitor));
      },
    );

    test('an unknown slot id is invalid on both stages', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo
        ..setLaneEffects(
          channel: 0,
          lane: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        )
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        );

      expect(
        repo.setLaneEffectChannels(
          channel: 0,
          lane: 0,
          slotId: 'nobody',
          channels: channels,
        ),
        EngineResult.invalid,
      );
      expect(
        repo.setMonitorEffectChannels(
          input: 0,
          slotId: 'nobody',
          channels: channels,
        ),
        EngineResult.invalid,
      );
    });

    test('survives persist and restore through the envelope, without the '
        'level', () {
      final restored = decodeFxChain(
        encodeFxChain(
          FxChainEnvelope(
            entries: [
              BuiltInEffect(type: TrackEffectType.echo, channels: channels),
            ],
          ),
        ),
      );
      expect(restored.entries.single.channels, channels.copyWith(level: 1));
    });
  });

  group('the All tracks recorded-mix chain (slice 3e)', () {
    test('a chain write pushes types, params, count and every enabled bit', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo.setAllTracksEffects(
        effects: [
          BuiltInEffect(
            type: TrackEffectType.reverb,
            params: const [0.1, 0.2, 0.3, 0.4],
          ),
          BuiltInEffect(type: TrackEffectType.drive, enabled: false),
        ],
      );

      final recipe = engine.recipes[(FxOwner.allTracks, 0, 0)]!;
      expect(recipe.slots.map((slot) => slot.type.code), [
        TrackEffectType.reverb.code,
        TrackEffectType.drive.code,
      ]);
      expect(recipe.slots.first.params[2], 0.3);
      expect(recipe.slots.last.enabled, isFalse);
      expect(recipe.preCount, 0);
    });

    test('is stored wholly post — the stage has no dry original', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo.setAllTracksEffects(
        effects: [
          BuiltInEffect(
            type: TrackEffectType.reverb,
            placement: FxPlacement.pre,
          ),
        ],
      );

      expect(repo.allTracksEffects.single.placement, FxPlacement.post);
      expect(fxPreCount(repo.allTracksEffects), 0);
    });

    test('its chain flag reaches the projected state at once (#1452)', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo.setAllTracksChainEnabled(enabled: false);

      // The Effects page reads All tracks' power from the projection.
      expect(repo.state.allTracksChain.chainEnabled, isFalse);
    });

    test('re-applies on restart, chain flag included', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo
        ..setAllTracksEffects(
          effects: [BuiltInEffect(type: TrackEffectType.echo)],
        )
        ..setAllTracksChainEnabled(enabled: false)
        ..stopEngine();
      engine.calls.clear();
      repo.startEngine(const EngineConfig());

      final recipe = engine.recipes[(FxOwner.allTracks, 0, 0)]!;
      expect(recipe.slots.single.type.code, TrackEffectType.echo.code);
      expect(recipe.enabled, isFalse);
    });

    test(
      'a session that describes no such chain resets the live one',
      () async {
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);

        repo.setAllTracksEffects(
          effects: [BuiltInEffect(type: TrackEffectType.echo)],
        );
        await repo.applySession(const SessionRig());

        // R17: a stage the session does not describe is reset on apply, never
        // left carrying the previous session's chain.
        expect(repo.allTracksEffects, isEmpty);
      },
    );
  });

  group('per-instance placement (slice 3e)', () {
    BuiltInEffect at(TrackEffectType type, FxPlacement placement) =>
        BuiltInEffect(type: type, placement: placement);

    test('a chain write partitions pre entries ahead of post ones', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo.setLaneEffects(
        channel: 0,
        lane: 0,
        effects: [
          at(TrackEffectType.drive, FxPlacement.post),
          at(TrackEffectType.filter, FxPlacement.pre),
          at(TrackEffectType.delay, FxPlacement.post),
          at(TrackEffectType.echo, FxPlacement.pre),
        ],
      );

      expect(repo.laneEffects(0, 0).map((e) => (e as BuiltInEffect).type), [
        TrackEffectType.filter,
        TrackEffectType.echo,
        TrackEffectType.drive,
        TrackEffectType.delay,
      ]);
      expect(fxPreCount(repo.laneEffects(0, 0)), 2);
    });

    test('an over-long chain loses trailing post entries, never the '
        'partition', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      // One more entry than capacity, the last of them Pre. Clamping before
      // the partition would drop that Pre entry; clamping after
      // it keeps every Pre entry and cuts the Post tail.
      repo.setLaneEffects(
        channel: 0,
        lane: 0,
        effects: [
          for (var i = 0; i < kTrackEffectMax; i++)
            at(TrackEffectType.drive, FxPlacement.post),
          at(TrackEffectType.reverb, FxPlacement.pre),
        ],
      );

      final chain = repo.laneEffects(0, 0);
      expect(chain, hasLength(kTrackEffectMax));
      expect(fxPreCount(chain), 1);
      expect((chain.first as BuiltInEffect).type, TrackEffectType.reverb);
    });

    test('a placement move keeps the id and lands at the destination '
        'stage end', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      // The moved entry starts AHEAD of the entries it joins, so "the end of
      // the destination stage" and "wherever it already was" are different
      // answers: leaving it in place would order filter before delay.
      repo.setLaneEffects(
        channel: 0,
        lane: 0,
        effects: [
          at(TrackEffectType.filter, FxPlacement.pre),
          at(TrackEffectType.drive, FxPlacement.post),
          at(TrackEffectType.delay, FxPlacement.post),
        ],
      );
      final moving = repo.laneEffects(0, 0).first.slotId!;

      expect(
        repo.setLaneEffectPlacement(
          channel: 0,
          lane: 0,
          slotId: moving,
          placement: FxPlacement.post,
        ),
        EngineResult.ok,
      );

      final chain = repo.laneEffects(0, 0);
      expect(chain.map((e) => (e as BuiltInEffect).type), [
        TrackEffectType.drive,
        TrackEffectType.delay,
        TrackEffectType.filter,
      ]);
      expect(chain.last.slotId, moving);
      expect(chain.last.placement, FxPlacement.post);
      expect(fxPreCount(chain), 0);
    });

    test('a move into a stage that already holds entries goes behind '
        'them', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo.setLaneEffects(
        channel: 0,
        lane: 0,
        effects: [
          at(TrackEffectType.filter, FxPlacement.pre),
          at(TrackEffectType.drive, FxPlacement.post),
          at(TrackEffectType.delay, FxPlacement.post),
        ],
      );
      final moving = repo.laneEffects(0, 0)[1].slotId!;

      repo.setLaneEffectPlacement(
        channel: 0,
        lane: 0,
        slotId: moving,
        placement: FxPlacement.pre,
      );

      final chain = repo.laneEffects(0, 0);
      expect(chain.map((e) => (e as BuiltInEffect).type), [
        TrackEffectType.filter,
        TrackEffectType.drive,
        TrackEffectType.delay,
      ]);
      expect(chain[1].slotId, moving);
      expect(fxPreCount(chain), 2);
    });

    test('a placement move preserves parameters and the enable state', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo.setLaneEffects(
        channel: 0,
        lane: 0,
        effects: [
          BuiltInEffect(
            type: TrackEffectType.delay,
            params: const [0.11, 0.22, 0.33, 0.44],
            enabled: false,
          ),
        ],
      );
      final id = repo.laneEffects(0, 0).single.slotId!;

      repo.setLaneEffectPlacement(
        channel: 0,
        lane: 0,
        slotId: id,
        placement: FxPlacement.pre,
      );

      final moved = repo.laneEffects(0, 0).single as BuiltInEffect;
      expect(moved.slotId, id);
      expect(moved.params.take(3), const [0.11, 0.22, 0.33]);
      expect(moved.params.skip(3), everyElement(0.0));
      expect(moved.enabled, isFalse);
      expect(moved.placement, FxPlacement.pre);
    });

    test('a move to the placement an entry already has changes nothing', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo.setLaneEffects(
        channel: 0,
        lane: 0,
        effects: [
          at(TrackEffectType.drive, FxPlacement.post),
          at(TrackEffectType.delay, FxPlacement.post),
        ],
      );
      final before = repo.laneEffects(0, 0);

      expect(
        repo.setLaneEffectPlacement(
          channel: 0,
          lane: 0,
          slotId: before.first.slotId!,
          placement: FxPlacement.post,
        ),
        EngineResult.ok,
      );
      // Order too: a no-op move must not send the entry to the stage end.
      expect(repo.laneEffects(0, 0), before);
    });

    test('an unknown slot id is invalid on every switchable stage', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo
        ..setLaneEffects(
          channel: 0,
          lane: 0,
          effects: [at(TrackEffectType.drive, FxPlacement.post)],
        )
        ..setMonitorEffects(
          input: 0,
          effects: [at(TrackEffectType.drive, FxPlacement.post)],
        )
        ..setTrackEffects(
          channel: 0,
          effects: [at(TrackEffectType.drive, FxPlacement.post)],
        );

      expect(
        repo.setLaneEffectPlacement(
          channel: 0,
          lane: 0,
          slotId: 'nobody',
          placement: FxPlacement.pre,
        ),
        EngineResult.invalid,
      );
      expect(
        repo.setMonitorEffectPlacement(
          input: 0,
          slotId: 'nobody',
          placement: FxPlacement.pre,
        ),
        EngineResult.invalid,
      );
      expect(
        repo.setTrackEffectPlacement(
          channel: 0,
          slotId: 'nobody',
          placement: FxPlacement.pre,
        ),
        EngineResult.invalid,
      );
    });

    test('a monitor instance moves the same way a lane one does', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo.setMonitorEffects(
        input: 1,
        effects: [
          at(TrackEffectType.filter, FxPlacement.pre),
          at(TrackEffectType.echo, FxPlacement.pre),
        ],
      );
      final monitorId = repo.monitorEffects(1).first.slotId!;

      repo.setMonitorEffectPlacement(
        input: 1,
        slotId: monitorId,
        placement: FxPlacement.post,
      );

      expect(repo.monitorEffects(1).last.slotId, monitorId);
      expect(fxPreCount(repo.monitorEffects(1)), 1);
    });

    test('a whole track carries the switch, and its split reaches the '
        'engine', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      // A whole track's Pre run is rendered over the combination of its
      // parts, so unlike an output chain it does carry the switch.
      repo.setTrackEffects(
        channel: 2,
        effects: [
          at(TrackEffectType.reverb, FxPlacement.pre),
          at(TrackEffectType.drive, FxPlacement.post),
        ],
      );

      expect(repo.trackEffects(2).map((e) => e.placement), [
        FxPlacement.pre,
        FxPlacement.post,
      ]);
      expect(fxPreCount(repo.trackEffects(2)), 1);
      expect(engine.recipes[(FxOwner.track, 2, 0)]?.slots, hasLength(2));
      expect(engine.recipes[(FxOwner.track, 2, 0)]?.preCount, 1);
    });

    test('a whole-track instance moves to the end of its new stage, keeping '
        'its identity', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo.setTrackEffects(
        channel: 2,
        effects: [
          at(TrackEffectType.filter, FxPlacement.pre),
          at(TrackEffectType.drive, FxPlacement.post),
          at(TrackEffectType.delay, FxPlacement.post),
        ],
      );
      final moving = repo.trackEffects(2).first.slotId!;

      expect(
        repo.setTrackEffectPlacement(
          channel: 2,
          slotId: moving,
          placement: FxPlacement.post,
        ),
        EngineResult.ok,
      );

      final chain = repo.trackEffects(2);
      expect(chain.map((e) => (e as BuiltInEffect).type), [
        TrackEffectType.drive,
        TrackEffectType.delay,
        TrackEffectType.filter,
      ]);
      expect(chain.last.slotId, moving);
      expect(fxPreCount(chain), 0);
      expect(engine.recipes[(FxOwner.track, 2, 0)]?.preCount, 0);
    });

    test('an output chain is stored wholly post, whatever it is handed', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      // The accepted design omits the control here because the stage is fixed
      // after the mix, so a chain arriving with Pre entries — pasted, or
      // restored from a destination that had them — must land Post rather
      // than name a Pre count the output stage cannot honour.
      repo.setOutputEffects(
        bus: 0,
        effects: [
          at(TrackEffectType.reverb, FxPlacement.pre),
          at(TrackEffectType.drive, FxPlacement.post),
        ],
      );

      expect(repo.outputEffects(0).map((e) => e.placement), [
        FxPlacement.post,
        FxPlacement.post,
      ]);
      expect(fxPreCount(repo.outputEffects(0)), 0);
      // Order is the order it was handed: nothing moved, only the placement.
      expect(repo.outputEffects(0).map((e) => (e as BuiltInEffect).type), [
        TrackEffectType.reverb,
        TrackEffectType.drive,
      ]);
    });

    test('the split reaches the engine with the count it belongs to', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo.setLaneEffects(
        channel: 0,
        lane: 0,
        effects: [
          at(TrackEffectType.drive, FxPlacement.post),
          at(TrackEffectType.filter, FxPlacement.pre),
          at(TrackEffectType.delay, FxPlacement.post),
        ],
      );

      expect(engine.recipes[(FxOwner.lane, 0, 0)]?.slots, hasLength(3));
      expect(engine.recipes[(FxOwner.lane, 0, 0)]?.preCount, 1);

      // Moving the one Pre entry to Post leaves nothing printed.
      repo.setLaneEffectPlacement(
        channel: 0,
        lane: 0,
        slotId: repo.laneEffects(0, 0).first.slotId!,
        placement: FxPlacement.post,
      );
      expect(engine.recipes[(FxOwner.lane, 0, 0)]?.slots, hasLength(3));
      expect(engine.recipes[(FxOwner.lane, 0, 0)]?.preCount, 0);
    });

    test('placement survives persist and restore through the envelope', () {
      final chain = [
        at(TrackEffectType.filter, FxPlacement.pre),
        at(TrackEffectType.drive, FxPlacement.post),
      ];
      final restored = decodeFxChain(
        encodeFxChain(FxChainEnvelope(entries: chain)),
      );
      expect(restored.entries.map((e) => e.placement), [
        FxPlacement.pre,
        FxPlacement.post,
      ]);
    });
  });

  group('four-stage chains: track + master setters (FX v3 part 3a)', () {
    test('setTrackEffects updates cache and pushes type/params/enabled/count '
        'to the engine bus stage', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo.setTrackEffects(
        channel: 1,
        effects: [
          BuiltInEffect(
            type: TrackEffectType.delay,
            params: const [0.3, 0.4, 0.5, 0],
          ),
          BuiltInEffect(type: TrackEffectType.reverb, enabled: false),
        ],
      );

      expect(repo.trackEffects(1), hasLength(2));
      final recipe = engine.recipes[(FxOwner.track, 1, 0)]!;
      expect(recipe.slots.map((slot) => slot.type.code), [
        TrackEffectType.delay.code,
        TrackEffectType.reverb.code,
      ]);
      expect(recipe.slots.first.params.first, 0.3);
      expect(recipe.slots.map((slot) => slot.enabled), [true, false]);
    });

    test('setMasterEffects updates cache and pushes the Master insert', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo.setOutputEffects(
        bus: 0,
        effects: [BuiltInEffect(type: TrackEffectType.echo, enabled: false)],
      );

      expect(repo.outputEffects(0), hasLength(1));
      final recipe = engine.recipes[(FxOwner.output, 0, 0)]!;
      expect(recipe.slots.single.type.code, TrackEffectType.echo.code);
      expect(recipe.slots.single.enabled, isFalse);
    });

    test('a hosted plugin at a bus stage publishes as passthrough (no bus '
        'slot ABI yet) and is MARKED unsupported in the domain chain', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo
        ..setTrackEffects(
          channel: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'p'),
            ),
          ],
        )
        ..setOutputEffects(
          bus: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.vst3, id: 'q'),
            ),
          ],
        );

      // Kept, never dropped — but flagged with the D-MISS placeholder posture
      // so it cannot read as an active slot while the engine renders `none`.
      final trackPlugin = repo.trackEffects(0).single as PluginEffect;
      expect(trackPlugin.unavailable, isTrue);
      expect(trackPlugin.unsupported, isTrue);
      expect(trackPlugin.ref.id, 'p');
      final masterPlugin = repo.outputEffects(0).single as PluginEffect;
      expect(masterPlugin.unavailable, isTrue);
      expect(masterPlugin.unsupported, isTrue);
      expect(
        engine.recipes[(FxOwner.track, 0, 0)]?.slots.single.type.code,
        TrackEffectType.none.code,
      );
      expect(
        engine.recipes[(FxOwner.output, 0, 0)]?.slots.single.type.code,
        TrackEffectType.none.code,
      );
    });

    test('track/master chains and flags are projected onto LooperState', () {
      engine.nextSnapshot = _playingSnapshot;
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo
        ..setTrackEffects(
          channel: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        )
        ..setTrackChainEnabled(channel: 0, enabled: false)
        ..setOutputEffects(
          bus: 0,
          effects: [BuiltInEffect(type: TrackEffectType.reverb)],
        )
        ..setOutputChainEnabled(bus: 0, enabled: false);

      final state = repo.state;
      expect(state.tracks.first.effects, hasLength(1));
      expect(state.tracks.first.chainEnabled, isFalse);
      expect(state.outputEffects(0), hasLength(1));
      expect(state.outputChainEnabled(0), isFalse);
    });
  });

  group('per-slot + per-chain enable setters (R15/R16)', () {
    test('per-slot setters update cache + engine together on all four '
        'stages', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo
        ..setLaneEffects(
          channel: 0,
          lane: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        )
        ..setMonitorEffects(
          input: 2,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        )
        ..setTrackEffects(
          channel: 1,
          effects: [BuiltInEffect(type: TrackEffectType.echo)],
        )
        ..setOutputEffects(
          bus: 0,
          effects: [BuiltInEffect(type: TrackEffectType.reverb)],
        );

      expect(
        repo.setLaneEffectEnabled(
          channel: 0,
          lane: 0,
          index: 0,
          enabled: false,
        ),
        EngineResult.ok,
      );
      expect(
        repo.setMonitorEffectEnabled(input: 2, index: 0, enabled: false),
        EngineResult.ok,
      );
      expect(
        repo.setTrackEffectEnabled(channel: 1, index: 0, enabled: false),
        EngineResult.ok,
      );
      expect(
        repo.setOutputEffectEnabled(bus: 0, index: 0, enabled: false),
        EngineResult.ok,
      );

      // Cache side.
      expect(repo.laneEffects(0, 0).single.enabled, isFalse);
      expect(repo.monitorEffects(2).single.enabled, isFalse);
      expect(repo.trackEffects(1).single.enabled, isFalse);
      expect(repo.outputEffects(0).single.enabled, isFalse);
      // Granular enable commands act on the already installed recipe.
      expect(engine.laneFxEnabled[(0, 0, 0)], isFalse);
      expect(engine.monitorFxEnabled[(2, 0)], isFalse);
      expect(engine.trackFxEnabled[(1, 0)], isFalse);
      expect(engine.outputFxEnabled[(0, 0)], isFalse);
    });

    test('per-slot setters reject an out-of-range index', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      expect(
        repo.setLaneEffectEnabled(
          channel: 0,
          lane: 0,
          index: 0,
          enabled: false,
        ),
        EngineResult.invalid,
      );
      expect(
        repo.setOutputEffectEnabled(bus: 0, index: 3, enabled: false),
        EngineResult.invalid,
      );
    });

    test('enabled setters while stopped are replayed in all four recipes', () {
      final repo = buildRepo();
      addTearDown(repo.dispose);

      repo
        ..setLaneEffects(
          channel: 0,
          lane: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        )
        ..setMonitorEffects(
          input: 1,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        )
        ..setTrackEffects(
          channel: 0,
          effects: [BuiltInEffect(type: TrackEffectType.echo)],
        )
        ..setOutputEffects(
          bus: 0,
          effects: [BuiltInEffect(type: TrackEffectType.reverb)],
        )
        ..setLaneEffectEnabled(channel: 0, lane: 0, index: 0, enabled: false)
        ..setMonitorEffectEnabled(input: 1, index: 0, enabled: false)
        ..setTrackEffectEnabled(channel: 0, index: 0, enabled: false)
        ..setOutputEffectEnabled(bus: 0, index: 0, enabled: false)
        ..setLaneChainEnabled(channel: 0, lane: 0, enabled: false)
        ..setMonitorChainEnabled(input: 1, enabled: false)
        ..setTrackChainEnabled(channel: 0, enabled: false)
        ..setOutputChainEnabled(bus: 0, enabled: false);

      expect(repo.laneEffects(0, 0).single.enabled, isFalse);
      expect(repo.monitorEffects(1).single.enabled, isFalse);
      expect(repo.trackEffects(0).single.enabled, isFalse);
      expect(repo.outputEffects(0).single.enabled, isFalse);
      expect(repo.startEngine(const EngineConfig()), EngineResult.ok);
      for (final owner in [
        FxOwner.lane,
        FxOwner.monitor,
        FxOwner.track,
        FxOwner.output,
      ]) {
        final channel = owner == FxOwner.monitor ? 1 : 0;
        final recipe = engine.recipes[(owner, channel, 0)]!;
        expect(recipe.slots.single.enabled, isFalse);
        expect(recipe.enabled, isFalse);
      }
    });

    test('per-chain setters update the remembered flag + engine on all four '
        'stages', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo
        ..setLaneChainEnabled(channel: 0, lane: 1, enabled: false)
        ..setMonitorChainEnabled(input: 3, enabled: false)
        ..setTrackChainEnabled(channel: 2, enabled: false)
        ..setOutputChainEnabled(bus: 0, enabled: false);

      expect(repo.laneChainEnabled(0, 1), isFalse);
      expect(repo.monitorChainEnabled(3), isFalse);
      expect(repo.trackChainEnabled(2), isFalse);
      expect(repo.outputChainEnabled(0), isFalse);
      expect(engine.laneFxChainEnabled[(0, 1)], isFalse);
      expect(engine.monitorFxChainEnabled[3], isFalse);
      expect(engine.trackFxChainEnabled[2], isFalse);
      expect(engine.outputFxChainEnabled[0], isFalse);

      // Flags default to enabled and re-enable restores the default.
      repo.setLaneChainEnabled(channel: 0, lane: 1, enabled: true);
      expect(repo.laneChainEnabled(0, 1), isTrue);
      expect(repo.laneChainEnabled(5, 5), isTrue); // never-set default
    });

    test('a chain apply re-pushes EVERY slot enabled bit so index-keyed '
        'engine flags can never migrate onto the wrong effect (R16)', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      final drive = BuiltInEffect(type: TrackEffectType.drive);
      final delay = BuiltInEffect(type: TrackEffectType.delay, enabled: false);
      repo.setLaneEffects(channel: 0, lane: 0, effects: [drive, delay]);
      expect(
        engine.recipes[(FxOwner.lane, 0, 0)]?.slots.map((slot) => slot.enabled),
        [true, false],
      );

      // Reorder: the disabled DELAY moves to index 0. Every index is
      // re-pushed from the domain chain, so the flags follow the effects.
      repo.setLaneEffects(
        channel: 0,
        lane: 0,
        effects: repo.laneEffects(0, 0).reversed.toList(),
      );
      expect(
        engine.recipes[(FxOwner.lane, 0, 0)]?.slots.map((slot) => slot.enabled),
        [false, true],
      );
    });
  });

  group('four-stage fingerprints (R16)', () {
    test('track/master fingerprints fold the cached chain + flags', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      expect(repo.trackFxChainFingerprint(0), FxFingerprint.offset);
      expect(repo.outputFxChainFingerprint(0), FxFingerprint.offset);

      repo.setTrackEffects(
        channel: 0,
        effects: [BuiltInEffect(type: TrackEffectType.drive)],
      );
      final enabled = repo.trackFxChainFingerprint(0);
      expect(enabled, isNot(FxFingerprint.offset));

      repo.setTrackChainEnabled(channel: 0, enabled: false);
      expect(repo.trackFxChainFingerprint(0), isNot(enabled));
    });

    test('lane/monitor fingerprints reflect per-slot and chain flags', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo.setLaneEffects(
        channel: 0,
        lane: 0,
        effects: [BuiltInEffect(type: TrackEffectType.drive)],
      );
      final base = repo.laneChainFingerprint(0, 0);

      repo.setLaneEffectEnabled(channel: 0, lane: 0, index: 0, enabled: false);
      final slotOff = repo.laneChainFingerprint(0, 0);
      expect(slotOff, isNot(base));

      repo.setLaneEffectEnabled(channel: 0, lane: 0, index: 0, enabled: true);
      expect(repo.laneChainFingerprint(0, 0), base); // toggle round-trip

      repo.setLaneChainEnabled(channel: 0, lane: 0, enabled: false);
      expect(repo.laneChainFingerprint(0, 0), isNot(base));
    });
  });

  group('re-apply on restart: four-stage chains + flags', () {
    test(
      'raw reconnect announces a folded dry Clear to its settings owner',
      () {
        engine.publishRecipes = false;
        final repo = buildRepo();
        addTearDown(repo.dispose);
        expect(repo.startEngine(const EngineConfig()), EngineResult.ok);
        expect(
          repo.setLaneEffects(
            channel: 0,
            lane: 0,
            effects: [BuiltInEffect(type: TrackEffectType.drive)],
          ),
          EngineResult.ok,
        );
        expect(repo.clear(), EngineResult.ok);
        var notices = 0;
        repo.onLaneChainChanged = (_, _) => notices++;
        expect(repo.startEngine(const EngineConfig()), EngineResult.ok);
        expect(repo.laneEffects(0, 0), isEmpty);
        expect(notices, 1);
      },
    );

    test(
      'only a subsequent start announces exact FX replay confirmation',
      () async {
        engine.publishRecipes = false;
        final repo = buildRepo();
        addTearDown(repo.dispose);
        final confirmed = <({int mixGeneration, int sessionRevision})>[];
        final sub = repo.fxReplayConfirmed.listen(confirmed.add);
        addTearDown(sub.cancel);
        expect(repo.startEngine(const EngineConfig()), EngineResult.ok);
        await Future<void>.delayed(Duration.zero);
        expect(confirmed, isEmpty, reason: 'cold boot has not loaded settings');

        expect(
          repo.setTrackEffects(
            channel: 0,
            effects: [BuiltInEffect(type: TrackEffectType.drive)],
          ),
          EngineResult.ok,
        );
        expect(repo.stopEngine(), EngineResult.ok);
        expect(repo.startEngine(const EngineConfig()), EngineResult.ok);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(confirmed, isEmpty, reason: 'replay is still queued');
        engine.publishRecipe((FxOwner.track, 0, 0));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(confirmed, [
          (
            mixGeneration: repo.mixGeneration,
            sessionRevision: repo.sessionRevision,
          ),
        ]);
      },
    );

    test('a restart replays track/master chains and every stage chain '
        'flag', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      repo
        ..setTrackEffects(
          channel: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        )
        ..setOutputEffects(
          bus: 0,
          effects: [BuiltInEffect(type: TrackEffectType.reverb)],
        )
        ..setLaneChainEnabled(channel: 0, lane: 0, enabled: false)
        ..setMonitorChainEnabled(input: 1, enabled: false)
        ..setTrackChainEnabled(channel: 0, enabled: false)
        ..setOutputChainEnabled(bus: 0, enabled: false)
        ..stopEngine();

      expect(repo.startEngine(const EngineConfig()), EngineResult.ok);

      expect(
        engine.recipes[(FxOwner.track, 0, 0)]?.slots.single.type.code,
        TrackEffectType.delay.code,
      );
      expect(
        engine.recipes[(FxOwner.output, 0, 0)]?.slots.single.type.code,
        TrackEffectType.reverb.code,
      );
      expect(engine.recipes[(FxOwner.lane, 0, 0)]?.enabled, isFalse);
      expect(engine.recipes[(FxOwner.monitor, 1, 0)]?.enabled, isFalse);
      expect(engine.recipes[(FxOwner.track, 0, 0)]?.enabled, isFalse);
      expect(engine.recipes[(FxOwner.output, 0, 0)]?.enabled, isFalse);
    });
  });

  group('bus-stage granular params', () {
    test('a track param write pokes the one param, not the whole chain', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setTrackEffects(
          channel: 0,
          effects: [
            BuiltInEffect(type: TrackEffectType.reverb),
            BuiltInEffect(type: TrackEffectType.delay),
          ],
        );
      addTearDown(repo.dispose);
      engine.calls.clear();

      expect(
        repo.setTrackEffectParam(channel: 0, index: 1, param: 0, value: 0.75),
        EngineResult.ok,
      );

      // Re-pushing the chain would re-send every slot's TYPE, and the engine
      // resets a slot's DSP state on every type push — the audible cost this
      // setter exists to avoid.
      expect(engine.calls, contains('setTrackFxParam'));
      expect(engine.calls, isNot(contains('setFxRecipe')));
      expect((repo.trackEffects(0)[1] as BuiltInEffect).params[0], 0.75);
      // The untouched sibling keeps its params.
      expect(
        (repo.trackEffects(0)[0] as BuiltInEffect).params,
        BuiltInEffect(type: TrackEffectType.reverb).params,
      );
    });

    test('a master param write behaves the same', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setOutputEffects(
          bus: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        );
      addTearDown(repo.dispose);
      engine.calls.clear();

      expect(
        repo.setOutputEffectParam(bus: 0, index: 0, param: 0, value: 0.4),
        EngineResult.ok,
      );

      expect(engine.calls, contains('setOutputFxParam'));
      expect(engine.calls, isNot(contains('setFxRecipe')));
      expect((repo.outputEffects(0).single as BuiltInEffect).params[0], 0.4);
    });

    test("the Dub EQ's Mid Freq writes the bell's gain on every stage", () {
      final eq = fxModuleEntry(
        kFxModules.firstWhere((m) => m.name == 'Parametric EQ'),
        const FxPreset(
          family: 'Dub Rack',
          name: 'p',
          id: 'p',
          type: 4,
          params: {'Para EQ': 1, 'EQ Mid Freq': 0.5, 'EQ Mid Gain': 0.8},
        ),
      );
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(channel: 0, lane: 0, effects: [eq])
        ..setTrackEffects(channel: 0, effects: [eq])
        ..setOutputEffects(bus: 0, effects: [eq])
        ..setAllTracksEffects(effects: [eq])
        ..setMonitorEffects(input: 0, effects: [eq]);
      addTearDown(repo.dispose);
      for (final (call, write, read) in [
        (
          'setLaneFxParam',
          (int param, double value) => repo.setLaneEffectParam(
            channel: 0,
            lane: 0,
            index: 0,
            param: param,
            value: value,
          ),
          () => repo.laneEffects(0, 0),
        ),
        (
          'setTrackFxParam',
          (int param, double value) => repo.setTrackEffectParam(
            channel: 0,
            index: 0,
            param: param,
            value: value,
          ),
          () => repo.trackEffects(0),
        ),
        (
          'setOutputFxParam',
          (int param, double value) => repo.setOutputEffectParam(
            bus: 0,
            index: 0,
            param: param,
            value: value,
          ),
          () => repo.outputEffects(0),
        ),
        (
          'setAllTracksFxParam',
          (int param, double value) => repo.setAllTracksEffectParam(
            index: 0,
            param: param,
            value: value,
          ),
          () => repo.allTracksEffects,
        ),
        (
          'setMonitorInputFxParam',
          (int param, double value) => repo.setMonitorEffectParam(
            input: 0,
            index: 0,
            param: param,
            value: value,
          ),
          () => repo.monitorEffects(0),
        ),
      ]) {
        List<double> params() => (read().single as BuiltInEffect).params;
        engine.calls.clear();
        expect(write(15, 0.3), EngineResult.ok, reason: call);
        expect(
          engine.calls.where((c) => c == call),
          hasLength(2),
          reason: call,
        );
        expect((params()[15], params()[7]), (0.3, 0.3), reason: call);
        engine.calls.clear();
        expect(write(7, 0.9), EngineResult.ok, reason: call);
        expect(
          engine.calls.where((c) => c == call),
          hasLength(1),
          reason: call,
        );
        expect((params()[15], params()[7]), (0.3, 0.9), reason: call);
      }
    });

    test('an out-of-range bus param write is rejected', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      expect(
        repo.setTrackEffectParam(channel: 0, index: 0, param: 0, value: 1),
        EngineResult.invalid,
      );
      expect(
        repo.setOutputEffectParam(bus: 0, index: 4, param: 0, value: 1),
        EngineResult.invalid,
      );
    });

    test('a track plugin placeholder refuses a live param write', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setTrackEffects(
          channel: 0,
          effects: [
            BuiltInEffect(type: TrackEffectType.reverb),
            const PluginEffect(
              ref: PluginRef(format: PluginFormat.vst3, id: 'p'),
            ),
          ],
        );
      addTearDown(repo.dispose);
      engine.calls.clear();

      expect(
        repo.setTrackPluginParam(channel: 0, index: 1, paramId: 42, value: 0.3),
        EngineResult.invalid,
      );

      // Bus plugins have no host, so no live value can be accepted or stored.
      expect(engine.calls, isNot(contains('setFxRecipe')));
      expect(engine.pluginParamSets, isEmpty);
      expect((repo.trackEffects(0)[1] as PluginEffect).paramValues, isEmpty);
    });

    test('a master plugin placeholder refuses a live param write', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setOutputEffects(
          bus: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.clap, id: 'm'),
            ),
          ],
        );
      addTearDown(repo.dispose);
      engine.calls.clear();

      expect(
        repo.setOutputPluginParam(bus: 0, index: 0, paramId: 7, value: 0.9),
        EngineResult.invalid,
      );

      expect(engine.calls, isNot(contains('setOutputFx')));
      expect(engine.calls, isNot(contains('setOutputFxParam')));
      expect(engine.pluginParamSets, isEmpty);
      expect(
        (repo.outputEffects(0).single as PluginEffect).paramValues,
        isEmpty,
      );
    });

    test('a bus plugin param write on a built-in entry is rejected', () {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setTrackEffects(
          channel: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        )
        ..setOutputEffects(
          bus: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        );
      addTearDown(repo.dispose);

      expect(
        repo.setTrackPluginParam(channel: 0, index: 0, paramId: 1, value: 0.5),
        EngineResult.invalid,
      );
      expect(
        repo.setOutputPluginParam(bus: 0, index: 0, paramId: 1, value: 0.5),
        EngineResult.invalid,
      );
      // ...and an out-of-range index too.
      expect(
        repo.setTrackPluginParam(channel: 0, index: 9, paramId: 1, value: 0.5),
        EngineResult.invalid,
      );
      expect(
        repo.setOutputPluginParam(bus: 0, index: 9, paramId: 1, value: 0.5),
        EngineResult.invalid,
      );
    });
  });

  group('inheritance rules (R13/R18/A7/A8)', () {
    EngineSnapshot emptyTrackSnapshot() => const EngineSnapshot(
      isRunning: true,
      sampleRate: 48000,
      bufferFrames: 128,
      framesProcessed: 0,
      xrunCount: 0,
      inputRms: 0,
      inputPeak: 0,
      outputRms: 0,
      latencyState: le.LatencyState.idle,
      measuredLatencyMs: -1,
      tracks: _nativeEmptySlots,
    );

    test('re-sync re-copies the routed input chain with a fresh stamp, '
        'and touches nothing else (A6)', () {
      engine.nextSnapshot = emptyTrackSnapshot();
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        )
        ..record();
      addTearDown(repo.dispose);

      // The take drifts from its input: the input chain is re-shaped after it.
      repo.setMonitorEffects(
        input: 0,
        effects: [BuiltInEffect(type: TrackEffectType.reverb)],
      );
      expect(
        (repo.laneEffects(0, 0).single as BuiltInEffect).type,
        TrackEffectType.delay,
      );

      expect(repo.resyncLaneChainFromInput(channel: 0, lane: 0), isTrue);

      // By value, with a fresh provenance stamp — and fresh slot ids, since
      // the take's entries are new identities (A9).
      expect(
        (repo.laneEffects(0, 0).single as BuiltInEffect).type,
        TrackEffectType.reverb,
      );
      expect(repo.laneChainInheritedFrom(0, 0), [0]);
      expect(repo.laneEffects(0, 0).single.slotId, isNotNull);
      expect(
        repo.laneEffects(0, 0).single.slotId,
        isNot(repo.monitorEffects(0).single.slotId),
      );
    });

    test(
      're-sync restores the chain flag of an intentionally silenced take',
      () {
        engine.nextSnapshot = emptyTrackSnapshot();
        final repo = buildRepo()
          ..startEngine(const EngineConfig())
          ..setMonitorEffects(
            input: 0,
            effects: [BuiltInEffect(type: TrackEffectType.delay)],
          )
          ..record()
          ..setLaneChainEnabled(channel: 0, lane: 0, enabled: false);
        addTearDown(repo.dispose);

        repo.resyncLaneChainFromInput(channel: 0, lane: 0);

        // The copy is by value, and the source chain was engaged.
        expect(repo.laneChainEnabled(0, 0), isTrue);
      },
    );

    test('re-sync declines on both dry input shapes, leaving the take alone '
        '(R18)', () {
      engine.nextSnapshot = emptyTrackSnapshot();
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        )
        ..record();
      addTearDown(repo.dispose);
      final take = repo.laneEffects(0, 0);

      // Dry shape 1: an empty input chain.
      repo.setMonitorEffects(input: 0, effects: const []);
      expect(repo.laneCanInheritFromInput(0, 0), isFalse);
      expect(repo.resyncLaneChainFromInput(channel: 0, lane: 0), isFalse);
      expect(repo.laneEffects(0, 0), take);

      // Dry shape 2: a chain-disabled input chain.
      repo
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.reverb)],
        )
        ..setMonitorChainEnabled(input: 0, enabled: false);
      expect(repo.laneCanInheritFromInput(0, 0), isFalse);
      expect(repo.resyncLaneChainFromInput(channel: 0, lane: 0), isFalse);
      expect(repo.laneEffects(0, 0), take);
    });

    test('re-sync notifies so the fresh envelope is persisted (F3)', () {
      engine.nextSnapshot = emptyTrackSnapshot();
      final changed = <(int, int)>[];
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        )
        ..record();
      addTearDown(repo.dispose);

      repo
        ..onLaneChainChanged = ((c, l) => changed.add((c, l)))
        ..resyncLaneChainFromInput(channel: 0, lane: 0);

      expect(changed, [(0, 0)]);
    });

    test('record copies by value with provenance: editing the input chain '
        'afterwards never alters the take (R13)', () {
      engine.nextSnapshot = emptyTrackSnapshot();
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        )
        ..record();
      addTearDown(repo.dispose);

      final take = repo.laneEffects(0, 0);
      expect((take.single as BuiltInEffect).type, TrackEffectType.delay);
      expect(repo.laneChainInheritedFrom(0, 0), [0]);

      // Edit the input chain post-record — the take must be byte-identical.
      repo.setMonitorEffects(
        input: 0,
        effects: [BuiltInEffect(type: TrackEffectType.reverb)],
      );
      expect(repo.laneEffects(0, 0), take);
    });

    test("the take inherits each entry's placement, so an input's Pre run "
        'becomes what the take prints (slice 3e)', () {
      engine.nextSnapshot = emptyTrackSnapshot();
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [
            BuiltInEffect(
              type: TrackEffectType.delay,
              placement: FxPlacement.pre,
            ),
            BuiltInEffect(type: TrackEffectType.reverb),
          ],
        )
        ..record();
      addTearDown(repo.dispose);

      // The input's Pre entry is what the take records; its Post entry runs
      // after that take's player. Both ride the same copy.
      final take = repo.laneEffects(0, 0);
      expect(take.map((e) => e.placement), [FxPlacement.pre, FxPlacement.post]);
      expect(fxPreCount(take), 1);
      expect(engine.recipes[(FxOwner.lane, 0, 0)]?.preCount, 1);
    });

    test('copied entries carry FRESH slot ids — bindings on the input chain '
        'never follow the copy (A9)', () {
      engine.nextSnapshot = emptyTrackSnapshot();
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        );
      addTearDown(repo.dispose);
      final sourceId = repo.monitorEffects(0).single.slotId;

      repo.record();

      final copiedId = repo.laneEffects(0, 0).single.slotId;
      expect(copiedId, isNotNull);
      expect(copiedId, isNot(sourceId));
    });

    test('a disabled monitor slot inherits disabled — the take reproduces '
        'the monitored sound (R18)', () {
      engine.nextSnapshot = emptyTrackSnapshot();
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [
            BuiltInEffect(type: TrackEffectType.drive, enabled: false),
            BuiltInEffect(type: TrackEffectType.reverb),
          ],
        )
        ..record();
      addTearDown(repo.dispose);

      final take = repo.laneEffects(0, 0);
      expect(take[0].enabled, isFalse);
      expect(take[1].enabled, isTrue);
    });

    test('D-CHAINDIS: a chain-disabled monitor chain is treated as dry — the '
        'lane keeps its prior chain (R18)', () {
      engine.nextSnapshot = emptyTrackSnapshot();
      final prior = [BuiltInEffect(type: TrackEffectType.echo)];
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setLaneEffects(channel: 0, lane: 0, effects: prior)
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        )
        ..setMonitorChainEnabled(input: 0, enabled: false)
        ..record();
      addTearDown(repo.dispose);

      // Both dry shapes bail: the lane's chain is untouched.
      expect(
        (repo.laneEffects(0, 0).single as BuiltInEffect).type,
        TrackEffectType.echo,
      );
      expect(repo.laneChainInheritedFrom(0, 0), isEmpty);
    });

    test('a fresh take with the input chain off prints dry: the chain an '
        'earlier take inherited does not carry over (#1306)', () {
      engine.nextSnapshot = emptyTrackSnapshot();
      final changed = <(int, int)>[];
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        )
        ..record();
      addTearDown(repo.dispose);
      expect(repo.laneChainInheritedFrom(0, 0), [0]);

      // The take is undone back to EMPTY (its chain stays for Redo), then
      // the input's chain is switched off and a new take is recorded.
      repo
        ..undo()
        ..setMonitorChainEnabled(input: 0, enabled: false)
        ..onLaneChainChanged = ((c, l) => changed.add((c, l)))
        ..record();

      expect(engine.lastRecordImage!.laneFx[0]!.slots, isEmpty);
      expect(engine.recipes[(FxOwner.lane, 0, 0)]!.slots, isEmpty);
      expect(repo.laneEffects(0, 0), isEmpty);
      expect(repo.laneChainInheritedFrom(0, 0), isEmpty);
      expect(repo.laneChainEnabled(0, 0), isTrue);
      expect(changed, [(0, 0)]);

      // Switching the input's chain back on prints it again.
      repo
        ..setMonitorChainEnabled(input: 0, enabled: true)
        ..record();
      expect(
        (repo.laneEffects(0, 0).single as BuiltInEffect).type,
        TrackEffectType.delay,
      );
      expect(repo.laneChainInheritedFrom(0, 0), [0]);
    });

    test('a fresh take with an empty input chain also drops a previously '
        'inherited chain, and Track FX stay (#1306)', () {
      engine.nextSnapshot = emptyTrackSnapshot();
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setTrackEffects(
          channel: 0,
          effects: [BuiltInEffect(type: TrackEffectType.reverb)],
        )
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        )
        ..record();
      addTearDown(repo.dispose);
      final trackFx = repo.trackEffects(0);

      repo
        ..setMonitorEffects(input: 0, effects: const [])
        ..record();

      expect(repo.laneEffects(0, 0), isEmpty);
      expect(repo.trackEffects(0), trackFx);
      expect(
        (repo.trackEffects(0).single as BuiltInEffect).type,
        TrackEffectType.reverb,
      );
    });

    test('overdub never re-inherits (A7): a record on a non-empty track '
        'leaves the take chain and provenance alone', () {
      engine.nextSnapshot = emptyTrackSnapshot();
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        )
        ..record();
      addTearDown(repo.dispose);
      final take = repo.laneEffects(0, 0);

      // The take exists; a later record press is an overdub (track PLAYING).
      engine.nextSnapshot = _playingSnapshot;
      repo
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.reverb)],
        )
        ..record();

      expect(repo.laneEffects(0, 0), take);
      expect(repo.laneChainInheritedFrom(0, 0), [0]);
    });

    test('divergence query flips when the input chain drifts from the take '
        'chain (A7)', () {
      engine.nextSnapshot = emptyTrackSnapshot();
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        )
        ..record();
      addTearDown(repo.dispose);

      // Right after the copy the two chains sound identical.
      expect(repo.laneChainDivergesFromInput(0, 0), isFalse);

      repo.setMonitorEffects(
        input: 0,
        effects: [BuiltInEffect(type: TrackEffectType.reverb)],
      );
      expect(repo.laneChainDivergesFromInput(0, 0), isTrue);
    });

    test('divergence compares AUDIBLE shapes: dry vs dry never diverges, '
        'dry vs audible always does (D-CHAINDIS)', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      // Chain-disabled monitor chain + empty lane chain: both dry — even
      // though their raw fingerprints differ, nothing audibly diverges.
      repo
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        )
        ..setMonitorChainEnabled(input: 0, enabled: false)
        ..setLaneInput(channel: 0, lane: 0, inputChannel: 0);
      expect(repo.laneChainDivergesFromInput(0, 0), isFalse);

      // A dry monitor vs an audible lane chain: genuinely different sounds.
      repo.setLaneEffects(
        channel: 0,
        lane: 0,
        effects: [BuiltInEffect(type: TrackEffectType.reverb)],
      );
      expect(repo.laneChainDivergesFromInput(0, 0), isTrue);

      // Chain-disabling the lane too makes both sides dry again.
      repo.setLaneChainEnabled(channel: 0, lane: 0, enabled: false);
      expect(repo.laneChainDivergesFromInput(0, 0), isFalse);
    });

    test('the THIRD dry shape — every slot individually disabled — also '
        'never diverges from a dry chain (R16)', () {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      // Lane holds one per-slot-disabled effect (bit-exact passthrough);
      // routed input's monitor chain is empty. Both are audibly dry.
      repo
        ..setLaneInput(channel: 0, lane: 0, inputChannel: 0)
        ..setLaneEffects(
          channel: 0,
          lane: 0,
          effects: [
            BuiltInEffect(type: TrackEffectType.reverb, enabled: false),
          ],
        );
      expect(repo.laneChainDivergesFromInput(0, 0), isFalse);

      // Two all-disabled chains of DIFFERENT types: still dry vs dry.
      repo.setMonitorEffects(
        input: 0,
        effects: [BuiltInEffect(type: TrackEffectType.drive, enabled: false)],
      );
      expect(repo.laneChainDivergesFromInput(0, 0), isFalse);

      // Re-enabling the lane's slot makes it audible again → diverges.
      repo.setLaneEffectEnabled(channel: 0, lane: 0, index: 0, enabled: true);
      expect(repo.laneChainDivergesFromInput(0, 0), isTrue);
    });

    test('a WHOLESALE chain replacement drops the stale inheritedFrom '
        'marker; edits and reorders keep it (A9)', () {
      engine.nextSnapshot = emptyTrackSnapshot();
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [
            BuiltInEffect(type: TrackEffectType.delay),
            BuiltInEffect(type: TrackEffectType.reverb),
          ],
        )
        ..record();
      addTearDown(repo.dispose);
      expect(repo.laneChainInheritedFrom(0, 0), [0]);

      // An edit that keeps entries (reorder + param change) keeps the marker.
      repo
        ..setLaneEffects(
          channel: 0,
          lane: 0,
          effects: repo.laneEffects(0, 0).reversed.toList(),
        )
        ..setLaneEffectParam(
          channel: 0,
          lane: 0,
          index: 0,
          param: 0,
          value: 0.9,
        );
      expect(repo.laneChainInheritedFrom(0, 0), [0]);

      // Replacing the chain with entries sharing NO slot ids (fresh, id-less
      // input entries get new ids minted) is a wholesale replacement — the
      // marker describes nothing that survived and drops.
      repo.setLaneEffects(
        channel: 0,
        lane: 0,
        effects: [BuiltInEffect(type: TrackEffectType.echo)],
      );
      expect(repo.laneChainInheritedFrom(0, 0), isEmpty);
    });

    test('clear-restore carries a DISABLED flag even on a lane with an '
        'empty chain (snapshot key union)', () {
      engine.nextSnapshot = emptyTrackSnapshot();
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);

      engine.undoRestoresClearResult = true;
      repo
        ..setLaneChainEnabled(channel: 0, lane: 0, enabled: false)
        ..clear()
        ..undo();

      expect(repo.laneChainEnabled(0, 0), isFalse);
    });

    test('clear-restore carries the chain flag and provenance: disable → '
        'clear → undo ⇒ still disabled, still inherited (R15)', () {
      engine.nextSnapshot = emptyTrackSnapshot();
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        )
        ..record();
      addTearDown(repo.dispose);
      repo.setLaneChainEnabled(channel: 0, lane: 0, enabled: false);

      engine.undoRestoresClearResult = true;
      repo
        ..clear()
        ..undo();

      expect(repo.laneChainEnabled(0, 0), isFalse);
      expect(repo.laneChainInheritedFrom(0, 0), [0]);
      expect(
        (repo.laneEffects(0, 0).single as BuiltInEffect).type,
        TrackEffectType.delay,
      );
    });

    test('clear without undo resets the lane chain flag and provenance to '
        'the dry defaults', () {
      engine.nextSnapshot = emptyTrackSnapshot();
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.delay)],
        )
        ..record();
      addTearDown(repo.dispose);
      repo
        ..setLaneChainEnabled(channel: 0, lane: 0, enabled: false)
        ..clear();

      expect(repo.laneEffects(0, 0), isEmpty);
      expect(repo.laneChainEnabled(0, 0), isTrue);
      expect(repo.laneChainInheritedFrom(0, 0), isEmpty);
    });
  });

  group('monitorChanges', () {
    test('every monitor write announces its input', () async {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      final seen = <int>[];
      final sub = repo.monitorChanges.listen(seen.add);
      addTearDown(sub.cancel);

      // Monitor state is the one part of the rig that is not projected onto
      // LooperState, so a cache of it (MonitorCubit) has no other way to
      // notice a writer that went straight to the repository.
      repo
        ..setMonitorInputMode(input: 0, mode: MonitorMode.on)
        ..setMonitorOutput(input: 1, mask: 0x2)
        ..setMonitorVolume(input: 2, volume: 0.5)
        ..setMonitorMute(input: 3, muted: true)
        ..setMonitorEffects(
          input: 4,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        )
        ..setMonitorEffectEnabled(input: 4, index: 0, enabled: false)
        ..setMonitorChainEnabled(input: 5, enabled: false);
      await Future<void>.delayed(Duration.zero);

      expect(seen, [0, 1, 2, 3, 4, 4, 5]);
    });

    test('a disposed repository announces nothing', () async {
      final repo = buildRepo()..startEngine(const EngineConfig());
      final seen = <int>[];
      final sub = repo.monitorChanges.listen(seen.add);
      addTearDown(sub.cancel);
      // A chain whose plugin cannot bind, which arms the cold-start recovery
      // scan — the ordinary "quit while the plugin scan is running" path.
      repo.setMonitorEffects(
        input: 0,
        effects: const [
          PluginEffect(
            ref: PluginRef(format: PluginFormat.vst3, id: 'gone'),
          ),
        ],
      );

      await repo.dispose();
      // The scan outlives the dispose, and `dispose` does not clear the
      // running intent — only `stopEngine` does — so its continuation
      // re-applies the chain and announces into a closed controller.
      await repo.pluginCatalog.scan();
      await Future<void>.delayed(Duration.zero);
      // And a plain write after the close, which applySession and the
      // reconnect path can both still make on the way down.
      repo.setMonitorMute(input: 0, muted: true);
      await Future<void>.delayed(Duration.zero);

      expect(seen, [0]); // the one before the dispose, and nothing after
    });

    test('a parameter write does not announce', () async {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      repo.setMonitorEffects(
        input: 0,
        effects: [BuiltInEffect(type: TrackEffectType.drive)],
      );
      final seen = <int>[];
      final sub = repo.monitorChanges.listen(seen.add);
      addTearDown(sub.cancel);

      // Deliberate, and load-bearing: these arrive at controller rate from a
      // mapped CC, and the listener persists what it reads — announcing would
      // write five settings keys per frame of a sweep. Param writes announce
      // on their own throttled stream instead: `monitorParamChanges` (#605).
      repo.setMonitorEffectParam(input: 0, index: 0, param: 0, value: 0.4);
      await Future<void>.delayed(Duration.zero);

      expect(seen, isEmpty);
    });

    test('a relink announces', () async {
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      repo.setMonitorEffects(
        input: 0,
        effects: const [
          PluginEffect(
            ref: PluginRef(format: PluginFormat.vst3, id: 'old'),
          ),
        ],
      );
      final seen = <int>[];
      final sub = repo.monitorChanges.listen(seen.add);
      addTearDown(sub.cancel);

      // Re-identifying an entry changes what the console draws as much as
      // replacing it does — and this is the ONE action a placeholder offers.
      repo.relinkMonitorPlugin(
        input: 0,
        index: 0,
        ref: const PluginRef(format: PluginFormat.vst3, id: 'new'),
      );
      await Future<void>.delayed(Duration.zero);

      expect(seen, [0]);
    });

    test(
      'a rebind that rewrites the chain announces, with no setter called',
      () async {
        engine.pluginScanResults = const [
          le.PluginDescriptor(
            id: 'verb',
            name: 'Catalog Reverb',
            vendor: 'Acme',
            path: '/Library/Audio/Plug-Ins/VST3/verb.vst3',
            format: le.PluginFormat.vst3,
            version: 0,
          ),
        ];
        final repo = buildRepo()..startEngine(const EngineConfig());
        addTearDown(repo.dispose);
        await repo.pluginCatalog.scan();
        final seen = <int>[];
        final sub = repo.monitorChanges.listen(seen.add);
        addTearDown(sub.cancel);

        repo.setMonitorEffects(
          input: 0,
          effects: const [
            PluginEffect(
              ref: PluginRef(format: PluginFormat.vst3, id: 'verb'),
            ),
          ],
        );
        await Future<void>.delayed(Duration.zero);

        // The atomic prepared recipe publishes the bound name with its one
        // accepted chain change; it needs only one monitor notification.
        expect(seen, [0]);
        expect(
          (repo.monitorEffects(0).single as PluginEffect).name,
          'Catalog Reverb',
        );
      },
    );
  });

  group('monitorParamChanges', () {
    // The throttle is a real Timer, so these run under fake time: `elapse`
    // is the only honest way to cross the 100 ms window without a wall-clock
    // wait, and `flushMicrotasks` is what delivers a broadcast add.
    LooperRepository buildWithChain(FakeAsync async) {
      final repo = buildRepo()
        ..startEngine(const EngineConfig())
        ..setMonitorEffects(
          input: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        );
      async.flushMicrotasks();
      return repo;
    }

    test('a param write announces its input', () {
      fakeAsync((async) {
        final repo = buildWithChain(async);
        final seen = <int>[];
        repo.monitorParamChanges.listen(seen.add);

        repo.setMonitorEffectParam(input: 0, index: 0, param: 0, value: 0.4);
        async.flushMicrotasks();

        // Immediately — the knob starts moving on the sweep's first frame,
        // not one throttle window late.
        expect(seen, [0]);
        unawaited(repo.dispose());
        async.flushMicrotasks();
      });
    });

    test('a burst inside the window coalesces to first plus trailing', () {
      fakeAsync((async) {
        final repo = buildWithChain(async);
        final seen = <int>[];
        repo.monitorParamChanges.listen(seen.add);

        // A sweep: many controller frames inside one throttle window.
        for (var i = 0; i < 20; i++) {
          repo.setMonitorEffectParam(
            input: 0,
            index: 0,
            param: 0,
            value: i / 20,
          );
        }
        async.flushMicrotasks();
        expect(seen, [0], reason: 'the window holds everything after the 1st');

        async
          ..elapse(LooperRepository.monitorParamAnnounceInterval)
          ..flushMicrotasks();
        // One trailing announce carries the sweep's last value; a listener
        // re-reads the chain, so the announce needs no payload.
        expect(seen, [0, 0]);
        expect(
          (repo.monitorEffects(0).single as BuiltInEffect).params.first,
          closeTo(19 / 20, 1e-9),
        );

        // And a clean window ends silent — no announce without a write.
        async
          ..elapse(LooperRepository.monitorParamAnnounceInterval * 2)
          ..flushMicrotasks();
        expect(seen, [0, 0]);
        unawaited(repo.dispose());
        async.flushMicrotasks();
      });
    });

    test('a sweep longer than one window announces at the cadence', () {
      fakeAsync((async) {
        final repo = buildWithChain(async);
        final seen = <int>[];
        repo.monitorParamChanges.listen(seen.add);

        // 350 ms of continuous sweeping at ~100 fps.
        for (var t = 0; t < 35; t++) {
          repo.setMonitorEffectParam(
            input: 0,
            index: 0,
            param: 0,
            value: t / 35,
          );
          async
            ..elapse(const Duration(milliseconds: 10))
            ..flushMicrotasks();
        }

        // ≤10 Hz: the leading announce plus one per full window — never one
        // per write.
        expect(seen.length, inInclusiveRange(3, 5));
        unawaited(repo.dispose());
        async.flushMicrotasks();
      });
    });

    test('windows are per input, and rejected writes stay silent', () {
      fakeAsync((async) {
        final repo = buildWithChain(async)
          ..setMonitorEffects(
            input: 3,
            effects: [BuiltInEffect(type: TrackEffectType.delay)],
          );
        async.flushMicrotasks();
        final seen = <int>[];
        repo.monitorParamChanges.listen(seen.add);

        repo
          ..setMonitorEffectParam(input: 0, index: 0, param: 0, value: 0.1)
          // Input 3's window is its own — input 0's open one must not hold it.
          ..setMonitorEffectParam(input: 3, index: 0, param: 0, value: 0.2)
          // Out of range: the write did nothing, so nothing to announce.
          ..setMonitorEffectParam(input: 0, index: 9, param: 0, value: 0.3)
          ..setMonitorEffectParam(input: 7, index: 0, param: 0, value: 0.3);
        async.flushMicrotasks();

        expect(seen, [0, 3]);
        unawaited(repo.dispose());
        async.flushMicrotasks();
      });
    });

    test('a structural write does not announce on the param stream', () {
      fakeAsync((async) {
        final repo = buildWithChain(async);
        final seen = <int>[];
        repo.monitorParamChanges.listen(seen.add);

        repo
          ..setMonitorMute(input: 0, muted: true)
          ..setMonitorChainEnabled(input: 0, enabled: false)
          ..setMonitorEffects(
            input: 0,
            effects: [BuiltInEffect(type: TrackEffectType.delay)],
          );
        async.flushMicrotasks();

        expect(seen, isEmpty);
        unawaited(repo.dispose());
        async.flushMicrotasks();
      });
    });

    test('a disposed repository announces nothing, even mid-window', () {
      fakeAsync((async) {
        final repo = buildWithChain(async);
        final seen = <int>[];
        repo.monitorParamChanges.listen(seen.add);

        // Leave a dirty window open across the dispose: the trailing timer
        // must be cancelled, not left to fire into a closed controller.
        repo
          ..setMonitorEffectParam(input: 0, index: 0, param: 0, value: 0.1)
          ..setMonitorEffectParam(input: 0, index: 0, param: 0, value: 0.2);
        unawaited(repo.dispose());
        async
          ..elapse(LooperRepository.monitorParamAnnounceInterval * 2)
          ..flushMicrotasks();

        expect(seen, [0]); // the leading announce, and nothing after
      });
    });
  });

  group('monitor mode (tri-state)', () {
    EngineSnapshot snapshotWith({
      required le.TrackState state,
      required bool pending,
      int laneInput = 0,
    }) => EngineSnapshot(
      isRunning: true,
      sampleRate: 48000,
      bufferFrames: 128,
      framesProcessed: 0,
      xrunCount: 0,
      inputRms: 0,
      inputPeak: 0,
      outputRms: 0,
      latencyState: le.LatencyState.idle,
      measuredLatencyMs: -1,
      tracks: [
        TrackSnapshot(
          state: state,
          pending: pending,
          volume: 1,
          muted: false,
          lengthFrames: 0,
          undoDepth: 0,
          rms: 0,
          peak: 0,
          lanes: [
            LaneSnapshot(
              inputChannel: laneInput,
              outputMask: 0x3,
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

    int monitorPushes() =>
        engine.calls.where((c) => c == 'setMonitorInputEnabled').length;

    test('off and on ignore the arm state entirely', () async {
      engine.nextSnapshot = snapshotWith(
        state: le.TrackState.recording,
        pending: false,
      );
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      repo.setMonitorInputMode(input: 0, mode: MonitorMode.off);
      expect(repo.monitorResolved(0), isFalse);
      repo.setMonitorInputMode(input: 0, mode: MonitorMode.on);
      expect(repo.monitorResolved(0), isTrue);
    });

    test('auto is closed while nothing is armed', () async {
      engine.nextSnapshot = snapshotWith(
        state: le.TrackState.playing,
        pending: false,
      );
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      repo.setMonitorInputMode(input: 0, mode: MonitorMode.auto);
      expect(repo.monitorMode(0), MonitorMode.auto);
      expect(repo.monitorResolved(0), isFalse);
    });

    test('auto opens while a track fed by the input is capturing', () async {
      engine.nextSnapshot = snapshotWith(
        state: le.TrackState.recording,
        pending: false,
      );
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      repo.setMonitorInputMode(input: 0, mode: MonitorMode.auto);
      expect(repo.monitorResolved(0), isTrue);
    });

    test('auto opens on a PENDING arm, not only once audio flows', () async {
      engine.nextSnapshot = snapshotWith(
        state: le.TrackState.empty,
        pending: true,
      );
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      repo.setMonitorInputMode(input: 0, mode: MonitorMode.auto);
      expect(repo.monitorResolved(0), isTrue);
    });

    test("auto is a fan-in: another input's arm does not open it", () async {
      engine.nextSnapshot = snapshotWith(
        state: le.TrackState.recording,
        pending: false,
      );
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      // The armed track's lane records input 0, so input 1 stays closed.
      repo.setMonitorInputMode(input: 1, mode: MonitorMode.auto);
      expect(repo.monitorResolved(1), isFalse);
    });

    test('an arm that starts and stops opens then closes the gate', () async {
      engine.nextSnapshot = snapshotWith(
        state: le.TrackState.playing,
        pending: false,
      );
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      repo.setMonitorInputMode(input: 0, mode: MonitorMode.auto);
      expect(repo.monitorResolved(0), isFalse);

      engine.nextSnapshot = snapshotWith(
        state: le.TrackState.recording,
        pending: false,
      );
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(repo.monitorResolved(0), isTrue);

      engine.nextSnapshot = snapshotWith(
        state: le.TrackState.playing,
        pending: false,
      );
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(repo.monitorResolved(0), isFalse);
    });

    test('an idle auto input costs no engine writes per tick', () async {
      engine.nextSnapshot = snapshotWith(
        state: le.TrackState.playing,
        pending: false,
      );
      final repo = buildRepo()..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
      final sub = repo.looperState.listen((_) {});
      addTearDown(sub.cancel);
      ticker.add(null);
      await Future<void>.delayed(Duration.zero);

      repo.setMonitorInputMode(input: 0, mode: MonitorMode.auto);
      final after = monitorPushes();

      // Several projections that do not move the arm state.
      for (var i = 0; i < 3; i++) {
        engine.nextSnapshot = snapshotWith(
          state: le.TrackState.playing,
          pending: false,
        );
        ticker.add(null);
        await Future<void>.delayed(Duration.zero);
      }

      expect(monitorPushes(), after);
    });
  });
}

/// The instance fields `class [classHeader]` declares in the library at
/// [relativePath] (relative to this package's root), read from source.
///
/// Source-level rather than reflective because `dart:mirrors` does not exist
/// under `flutter test` and `Isolate.resolvePackageUri` throws there, while the
/// property being guarded is a property of the DECLARATION, not of any
/// instance — no runtime value can reveal a field that is simply absent.
Set<String> _declaredFinalFields(String relativePath, String classHeader) {
  final file = _packageFile(relativePath);
  final source = file.readAsStringSync();

  final start = source.indexOf('\nclass $classHeader {');
  expect(start, isNot(-1), reason: '$classHeader not found in ${file.path}');
  final end = source.indexOf('\n}\n', start);
  expect(end, isNot(-1), reason: '$classHeader has no closing brace');

  final body = source.substring(start, end);
  // `final <type> name;` and `final <type> name = <init>;`, where `<type>` may
  // be absent (inferred), prefixed (`ffi.Pointer<Int32>`), a function type
  // (`void Function(int)`) or a record (`(int, String)`).
  //
  // The type is "anything up to the name that is not `;`, `=` or a newline"
  // rather than an identifier character class, and the initializer arm is
  // optional, because both narrower forms leave the guard with a HOLE: a class
  // of `[\w<>,?\s]` silently skips any field whose type contains `.`, `(` or
  // `)`, and a pattern with no `=` arm silently skips every field carrying a
  // declaration initializer — `final int x = 0;` used to leave this golden
  // green. A field the golden cannot see is a field it cannot guard, and a
  // golden with a hole is worse than none because it is trusted.
  return RegExp(
    r'^  final\s+(?:[^;=\n]+?\s)?(\w+)\s*(?:=[^;]*)?;',
    multiLine: true,
  ).allMatches(body).map((m) => m.group(1)!).toSet();
}

/// Locates [relativePath] whether the suite was started from this package's
/// root (what `flutter test` and CI do) or from an ancestor of it.
File _packageFile(String relativePath) {
  for (var dir = Directory.current; ; dir = dir.parent) {
    for (final prefix in const ['', 'packages/looper_repository/']) {
      final candidate = File('${dir.path}/$prefix$relativePath');
      if (candidate.existsSync()) return candidate;
    }
    if (dir.path == dir.parent.path) {
      fail('could not locate $relativePath from ${Directory.current.path}');
    }
  }
}
