@Tags(['fuzz'])
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:segno_engine/segno_engine.dart'
    show EngineSnapshot, PumpedNativeEngine, RequestAdmission, TrackSnapshot;

import 'helpers/fake_audio_engine.dart';
import 'helpers/output_peak.dart';

/// A recording whose second half comes when [rest] completes.
class _HeldRecording extends RecordedAudio {
  new(this.samples) : super(frames: samples.length);

  final Float32List samples;
  final rest = Completer<void>();
  bool waits = false;

  @override
  Stream<Float32List> blocks() async* {
    final half = samples.length ~/ 2;
    yield Float32List.sublistView(samples, 0, half);
    waits = true;
    await rest.future;
    yield Float32List.sublistView(samples, half);
  }
}

class _ImportEngine extends PumpedNativeEngine {
  bool deviceAvailable = true;

  @override
  EngineSnapshot snapshot() =>
      super.snapshot().copyWith(devicePresent: deviceAvailable);

  /// Whether the oldest Undo step of every track goes as soon as it came in,
  /// for something that asked for its memory.
  bool oldestGoes = false;

  bool holdFinalization = false;
  bool finalized = false;
  bool holdFade = false;
  bool fadePosted = false;
  int? refusedFadeChannel;
  bool holdReverse = false;
  bool reversePosted = false;
  int? refusedReverseChannel;

  /// Installs forward whatever the rig asked: an OK receipt for a direction
  /// the commit must then refuse to publish.
  bool installForward = false;

  @override
  le.EngineResult finalizeHistory(
    int channel,
    le.TrackHistory history, {
    required List<int> imageLengths,
  }) {
    final goes = oldestGoes && history.undoCount > 0;
    final result = super.finalizeHistory(
      channel,
      goes
          ? le.TrackHistory(
              history.entries.sublist(1),
              undoCount: history.undoCount - 1,
            )
          : history,
      imageLengths: goes ? imageLengths.sublist(1) : imageLengths,
    );
    if (result.isOk) finalized = true;
    return result;
  }

  @override
  RequestAdmission installFade({
    required int channel,
    required le.FadeImage image,
  }) {
    if (channel == refusedFadeChannel) {
      return (result: le.EngineResult.notReady, request: 0);
    }
    final result = super.installFade(channel: channel, image: image);
    if (result.result.isOk) fadePosted = true;
    return result;
  }

  @override
  RequestAdmission installReverse({
    required int channel,
    required bool reversed,
  }) {
    if (channel == refusedReverseChannel) {
      return (result: le.EngineResult.notReady, request: 0);
    }
    final result = super.installReverse(
      channel: channel,
      reversed: reversed && !installForward,
    );
    if (result.result.isOk) reversePosted = true;
    return result;
  }

  bool holdCommit = false;
  bool holdSettings = false;
  bool settingsPosted = false;
  bool dropCommit = false;
  bool committed = false;
  bool staged = false;
  bool refuseCleanup = false;
  int? failedChannel;
  int stops = 0;

  bool get canPump =>
      (!holdCommit || !committed) &&
      (!holdSettings || !settingsPosted) &&
      (!holdFinalization || !finalized) &&
      (!holdFade || !fadePosted) &&
      (!holdReverse || !reversePosted);

  @override
  le.EngineResult setRecordStartSettings({
    required int countInBars,
    required bool soundStart,
    required le.RecordStartEditKind editKind,
  }) {
    final result = super.setRecordStartSettings(
      countInBars: countInBars,
      soundStart: soundStart,
      editKind: editKind,
    );
    if (result.isOk) settingsPosted = true;
    return result;
  }

  @override
  le.EngineResult beginLayer(
    int channel,
    int lane,
    int ordinal, {
    required int frames,
    le.RecordedRate? recordedAt,
    bool heard = false,
  }) {
    if (channel == failedChannel) return le.EngineResult.invalid;
    final result = super.beginLayer(
      channel,
      lane,
      ordinal,
      frames: frames,
      recordedAt: recordedAt,
      heard: heard,
    );
    if (result.isOk) staged = true;
    return result;
  }

  /// What the last [releaseLoops] before an import answered.
  le.EngineResult? released;

  @override
  le.EngineResult releaseLoops() => released = super.releaseLoops();

  bool refuseBlocks = false;

  int? room;

  @override
  int? sessionRoom({bool loops = false}) => room;

  @override
  le.EngineResult writeLayer(
    int channel,
    int lane,
    int ordinal,
    Float32List pcm, {
    bool heard = false,
  }) => refuseBlocks
      ? le.EngineResult.invalid
      : super.writeLayer(channel, lane, ordinal, pcm, heard: heard);

  @override
  le.EngineResult commitSession(int baseFrames, {required int loopBeats}) {
    if (dropCommit) return le.EngineResult.ok;
    final result = super.commitSession(baseFrames, loopBeats: loopBeats);
    if (result.isOk) committed = true;
    return result;
  }

  @override
  le.EngineResult clear({int channel = 0}) {
    if (staged && refuseCleanup) return le.EngineResult.notReady;
    return super.clear(channel: channel);
  }

  @override
  le.EngineResult stop() {
    stops++;
    return super.stop();
  }
}

SessionRig _rig({
  bool secondTrack = false,
  double amount = 1,
  double pcm = .25,
  RecordedAudio? recording,
  Set<int> reversed = const {},
}) => SessionRig(
  baseLengthFrames: 256,
  tracks: [
    for (final channel in [0, if (secondTrack) 1])
      SessionRigTrack(
        fadeAmount: channel == 0 ? amount : 0,
        reversed: reversed.contains(channel),
        channel: channel,
        lanes: [
          SessionRigLane(
            lane: 0,
            layers: [
              recording ??
                  RecordedSamples(Float32List.fromList(List.filled(256, pcm))),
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

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 1000 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  expect(done(), isTrue);
}

void _coherent(LooperState state) {
  for (final track in state.tracks) {
    if (track.state == TrackState.empty) {
      expect(track.lengthFrames, 0);
      expect(track.undoDepth, 0);
      expect(track.lanes.every((lane) => lane.lengthFrames == 0), isTrue);
    }
  }
}

void main() {
  test('settings-only Session restores before device startup', () async {
    final engine = FakeAudioEngine();
    final repository = LooperRepository(engine: engine);
    addTearDown(repository.dispose);
    repository.blockStartForSessionBoot();
    await repository.applySession(
      const SessionRig(tempoBpm: 96, tempoSource: TempoSource.manual),
    );
    expect(repository.sessionTransport.tempoBpm, 96);
    expect(
      repository.state.tracks.every((track) => track.state == TrackState.empty),
      isTrue,
    );
    expect(engine.committedBaseFrames, isNull);
    expect(repository.startEngine(const EngineConfig()), EngineResult.notReady);
    repository.clearSessionBootStartBlock();
    expect(repository.startEngine(const EngineConfig()), EngineResult.ok);
  });

  test('stop supersedes apply before its first wait returns', () async {
    final engine = FakeAudioEngine();
    final repository = LooperRepository(engine: engine);
    addTearDown(repository.dispose);
    expect(repository.startEngine(const EngineConfig()), EngineResult.ok);
    await repository.settleMixSettings();
    final loading = repository.applySession(const SessionRig());
    repository.stopEngine();
    final calls = engine.calls.length;
    await expectLater(loading, throwsStateError);
    expect(engine.calls.length, calls);
  });

  test(
    'ordinary empty redo and invalid raw states are not normalized',
    () async {
      final engine = FakeAudioEngine();
      final repository = LooperRepository(engine: engine);
      addTearDown(repository.dispose);
      engine.nextSnapshot = engine.nextSnapshot.copyWith(
        tracks: const [
          TrackSnapshot(
            state: le.TrackState.empty,
            volume: 1,
            muted: false,
            lengthFrames: 0,
            undoDepth: 0,
            redoDepth: 2,
            rms: 0,
            peak: 0,
          ),
          TrackSnapshot(
            state: le.TrackState.empty,
            volume: 1,
            muted: false,
            lengthFrames: 256,
            undoDepth: 1,
            rms: 0,
            peak: 0,
          ),
        ],
      );
      expect(repository.state.tracks[0].redoDepth, 2);
      expect(repository.state.tracks[1].lengthFrames, 256);
      expect(repository.state.tracks[1].undoDepth, 1);
    },
  );
  group('session import publication', () {
    late _ImportEngine engine;
    late LooperRepository repository;
    late Timer pump;
    late StreamSubscription<LooperState> subscription;
    late List<LooperState> states;

    setUp(() async {
      engine = _ImportEngine();
      repository = LooperRepository(engine: engine);
      states = [];
      subscription = repository.looperState.listen(states.add);
      expect(
        repository.startEngine(
          const EngineConfig(
            sampleRate: 8000,
            inputChannels: 1,
            outputChannels: 1,
            maxLoopFrames: 8192,
          ),
        ),
        EngineResult.ok,
      );
      pump = Timer.periodic(const Duration(milliseconds: 1), (_) {
        if (engine.canPump) engine.pump(frames: 0);
      });
      expect(await repository.settleMixSettings(), EngineResult.ok);
    });

    tearDown(() async {
      pump.cancel();
      await subscription.cancel();
      await repository.dispose();
    });

    test(
      'finalized material waits for its identity before stationary install',
      () async {
        engine.holdFinalization = true;
        final loading = repository.applySession(
          _rig(secondTrack: true, amount: .25, pcm: .5),
        );
        await _until(() => engine.finalized);
        expect(engine.fadePosted, isFalse);
        expect(engine.committed, isFalse);
        expect(repository.play(), EngineResult.notReady);
        expect(
          repository.state.tracks.every((t) => t.state == TrackState.empty),
          isTrue,
        );
        engine.holdFinalization = false;
        await loading;
        states.forEach(_coherent);
        expect(repository.state.tracks[0].fade.amount, .25);
        expect(repository.state.tracks[1].fade.amount, 0);
        expect(pumpOutputPeak(engine, frames: 1), 0);
        expect(repository.play(), EngineResult.ok);
        // The Play fades in over 480 frames (#1400), full on the last one.
        // Only track 0 contributes: PCM .5 times coefficient .25.
        expect(pumpOutputPeak(engine, frames: 480), closeTo(.125, 1e-6));
        expect(repository.play(channel: 1), EngineResult.ok);
        engine.pump(frames: 1024);
        for (final channel in [0, 1]) {
          final track = engine.snapshot().tracks[channel];
          expect(track.fade.amount, channel == 0 ? .25 : 0);
          expect(track.fade.target, track.fade.amount);
          expect(track.fade.fullTravelSeconds, 0);
          expect(track.undoDepth, 0);
          expect(engine.exportTrack(channel), everyElement(.5));
        }
      },
    );

    test('second image refusal clears a partially installed vector', () async {
      engine.refusedFadeChannel = 1;
      await expectLater(
        repository.applySession(_rig(secondTrack: true, amount: .25)),
        throwsStateError,
      );
      expect(engine.fadePosted, isTrue);
      expect(engine.committed, isFalse);
      expect(
        repository.state.tracks.every((t) => t.state == TrackState.empty),
        isTrue,
      );
      states.forEach(_coherent);
      engine.refusedFadeChannel = null;
      await repository.applySession(_rig(amount: .6));
      expect(engine.snapshot().tracks[0].fade.amount, closeTo(.6, 1e-6));
    });

    for (final boundary in ['finalization', 'install']) {
      test(
        'retirement during $boundary cannot install onto replacement material',
        () async {
          engine
            ..holdFinalization = boundary == 'finalization'
            ..holdFade = boundary == 'install';
          final loading = repository.applySession(_rig(amount: .25));
          final failed = expectLater(loading, throwsStateError);
          await _until(
            () => boundary == 'finalization'
                ? engine.finalized
                : engine.fadePosted,
          );
          repository.stopEngine();
          engine
            ..holdFinalization = false
            ..holdFade = false
            ..pump(frames: 0);
          await failed;
          // New Session import; no reconnect-retention claim.
          expect(
            repository.startEngine(const EngineConfig(maxLoopFrames: 8192)),
            EngineResult.ok,
          );
          await repository.applySession(_rig(amount: .6));
          expect(engine.snapshot().tracks[0].fade.amount, closeTo(.6, 1e-6));
        },
      );
    }

    test('timed-out image cannot affect the next imported material', () async {
      engine.holdFade = true;
      final loading = repository.applySession(
        _rig(amount: .25),
        clearPollInterval: const Duration(milliseconds: 1),
      );
      await _until(() => engine.fadePosted);
      await expectLater(loading, throwsStateError);
      expect(engine.committed, isFalse);
      expect(engine.stops, greaterThan(0));
      engine
        ..holdFade = false
        ..pump(frames: 0);
      expect(
        repository.startEngine(const EngineConfig(maxLoopFrames: 8192)),
        EngineResult.ok,
      );
      await repository.applySession(_rig(amount: .6));
      expect(engine.snapshot().tracks[0].fade.amount, closeTo(.6, 1e-6));
    });

    List<bool> directions() => [
      for (final channel in [0, 1]) engine.snapshot().tracks[channel].reversed,
    ];

    test('a refused direction install clears the partial vector', () async {
      engine.refusedReverseChannel = 1;
      await expectLater(
        repository.applySession(_rig(secondTrack: true, reversed: {0, 1})),
        throwsStateError,
      );
      expect(engine.reversePosted, isTrue, reason: 'track 1 was installed');
      expect(engine.committed, isFalse);
      expect(
        repository.state.tracks.every((t) => t.state == TrackState.empty),
        isTrue,
      );
      expect(directions(), [false, false]);
      states.forEach(_coherent);
      engine.refusedReverseChannel = null;
      await repository.applySession(_rig(secondTrack: true));
      expect(directions(), [false, false]);
      await repository.applySession(_rig(secondTrack: true, reversed: {1}));
      expect(directions(), [false, true]);
    });

    test('an engine stop during the direction install cannot reverse the '
        'next material', () async {
      engine.holdReverse = true;
      final loading = repository.applySession(_rig(reversed: {0}));
      final failed = expectLater(loading, throwsStateError);
      await _until(() => engine.reversePosted);
      repository.stopEngine();
      engine
        ..holdReverse = false
        ..pump(frames: 0);
      await failed;
      expect(engine.committed, isFalse);
      expect(
        repository.startEngine(const EngineConfig(maxLoopFrames: 8192)),
        EngineResult.ok,
      );
      await repository.applySession(_rig());
      expect(directions(), [false, false]);
      expect(repository.state.tracks[0].reversed, isFalse);
    });

    test('a superseded load never installs its direction on the '
        'replacement', () async {
      engine.holdReverse = true;
      final first = repository.applySession(_rig(reversed: {0}));
      final rejected = expectLater(first, throwsStateError);
      await _until(() => engine.reversePosted);
      engine.holdReverse = false;
      await repository.applySession(_rig(secondTrack: true));
      await rejected;
      expect(repository.state.tracks[0].lengthFrames, 256);
      expect(repository.state.tracks[1].lengthFrames, 256);
      expect(directions(), [false, false]);
      expect(repository.state.tracks[0].reversed, isFalse);
      expect(engine.stops, 0);
      states.forEach(_coherent);
    });

    test('a timed-out direction install cannot reverse the next '
        'material', () async {
      engine.holdReverse = true;
      final loading = repository.applySession(
        _rig(reversed: {0}),
        clearPollInterval: const Duration(milliseconds: 1),
      );
      await _until(() => engine.reversePosted);
      await expectLater(loading, throwsStateError);
      expect(engine.committed, isFalse);
      expect(engine.stops, greaterThan(0));
      engine
        ..holdReverse = false
        ..pump(frames: 0);
      expect(
        repository.startEngine(const EngineConfig(maxLoopFrames: 8192)),
        EngineResult.ok,
      );
      await repository.applySession(_rig());
      expect(directions(), [false, false]);
    });

    test('the commit refuses a track that came back the wrong way', () async {
      engine.installForward = true;
      await expectLater(
        repository.applySession(_rig(reversed: {0})),
        throwsStateError,
      );
      expect(engine.reversePosted, isTrue);
      expect(
        repository.state.tracks.every((t) => t.state == TrackState.empty),
        isTrue,
      );
      states.forEach(_coherent);
    });

    test(
      'Session boot reservation spans stopped import until release',
      () async {
        repository.blockStartForSessionBoot();
        await repository.applySession(_rig());
        expect(repository.state.tracks[0].state, TrackState.stopped);
        engine.pump();
        expect(engine.snapshot().outputRms, 0);
        expect(engine.snapshot().masterPositionFrames, 0);
        expect(repository.play(), EngineResult.notReady);
        expect(repository.record(), EngineResult.notReady);
        expect(repository.undo(), EngineResult.notReady);
        expect(repository.redo(), EngineResult.notReady);
        expect(repository.clear(), EngineResult.notReady);
        expect(repository.clearAll([0]), EngineResult.notReady);
        expect(repository.undoClearAll(), EngineResult.notReady);
        expect(repository.stopTrack(), EngineResult.ok);
        engine.pump(frames: 0);
        repository.clearSessionBootStartBlock();
        expect(repository.play(), EngineResult.ok);
        engine
          ..pump() // the Play's 480-frame fade-in (#1400)
          ..pump(frames: 256);
        expect(engine.snapshot().outputRms, closeTo(.25, 1e-6));
      },
    );

    test(
      'audio recall refuses absent device before replacing the rig',
      () async {
        await repository.applySession(_rig());
        engine.deviceAvailable = false;
        final session = repository.sessionRevision;
        final generation = repository.mixGeneration;
        engine.staged = false;
        await expectLater(repository.applySession(_rig()), throwsStateError);
        expect(repository.sessionRevision, session);
        expect(repository.mixGeneration, generation);
        expect(engine.staged, isFalse);
        expect(engine.snapshot().tracks[0].lengthFrames, 256);
      },
    );

    test(
      'apply reserves native acquisition and history before importing',
      () async {
        engine
          ..settingsPosted = false
          ..holdSettings = true;
        final loading = repository.applySession(_rig());
        await _until(() => engine.settingsPosted);
        expect(engine.staged, isFalse);
        final generation = repository.mixGeneration;
        expect(repository.play(), EngineResult.notReady);
        expect(repository.record(), EngineResult.notReady);
        expect(repository.undo(), EngineResult.notReady);
        expect(repository.redo(), EngineResult.notReady);
        expect(repository.clear(), EngineResult.notReady);
        expect(repository.clearAll([0, 1]), EngineResult.notReady);
        expect(repository.undoClearAll(), EngineResult.notReady);
        expect(
          repository.startEngine(const EngineConfig()),
          EngineResult.notReady,
        );
        expect(repository.mixGeneration, generation);
        expect(engine.stops, 0);
        engine.holdSettings = false;
        await loading;
        expect(repository.state.tracks[0].lengthFrames, 256);
      },
    );

    test(
      'an accepted command without an actual commit is refused and cleaned',
      () async {
        engine.dropCommit = true;
        await expectLater(repository.applySession(_rig()), throwsStateError);
        expect(engine.snapshot().tracks[0].lengthFrames, 0);
        _coherent(repository.state);
        engine.dropCommit = false;
        await repository.applySession(_rig());
        expect(repository.state.tracks[0].lengthFrames, 256);
      },
    );

    test(
      'a commit deadline cannot release partial content after failed cleanup',
      () async {
        engine.holdCommit = true;
        await expectLater(
          repository.applySession(
            _rig(),
            clearPollInterval: const Duration(milliseconds: 2),
            clearPollAttempts: 30,
          ),
          throwsStateError,
        );
        expect(engine.stops, greaterThan(0));
        _coherent(repository.state);
        expect(repository.record(), EngineResult.notReady);
        expect(repository.play(), EngineResult.notReady);
        states.forEach(_coherent);
        engine.holdCommit = false;
        expect(repository.startEngine(const EngineConfig()), EngineResult.ok);
        await repository.applySession(_rig());
        expect(repository.state.tracks[0].lengthFrames, 256);
      },
    );

    test('staged audio stays private until the real commit callback', () async {
      engine.holdCommit = true;
      var completed = false;
      final loading = repository.applySession(_rig()).then((_) {
        completed = true;
      });
      await _until(() => engine.committed);
      expect(engine.commandsSettled, isFalse);
      expect(engine.snapshot().tracks[0].lengthFrames, 256);
      expect(engine.snapshot().tracks[0].state, le.TrackState.empty);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      _coherent(repository.state);
      states.forEach(_coherent);
      expect(completed, isFalse);
      engine.holdCommit = false;
      await loading;
      expect(repository.state.tracks[0].state, TrackState.stopped);
      expect(repository.state.tracks[0].lengthFrames, 256);
      expect(engine.exportTrack(0).first, closeTo(.25, .00001));
    });

    test(
      'partial import failure clears staged content before returning',
      () async {
        engine.failedChannel = 1;
        await expectLater(
          repository.applySession(_rig(secondTrack: true)),
          throwsStateError,
        );
        expect(engine.staged, isTrue);
        expect(engine.snapshot().tracks[0].lengthFrames, 0);
        _coherent(repository.state);
        states.forEach(_coherent);
        engine.failedChannel = null;
        await repository.applySession(_rig());
        expect(repository.state.tracks[0].lengthFrames, 256);
      },
    );

    test(
      'refused cleanup stays hidden and stopped until a successful retry',
      () async {
        engine
          ..failedChannel = 1
          ..refuseCleanup = true;
        await expectLater(
          repository.applySession(_rig(secondTrack: true)),
          throwsStateError,
        );
        expect(engine.stops, greaterThan(0));
        _coherent(repository.state);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        states.forEach(_coherent);
        engine
          ..failedChannel = null
          ..refuseCleanup = false;
        expect(repository.startEngine(const EngineConfig()), EngineResult.ok);
        await repository.applySession(_rig());
        expect(repository.state.tracks[0].lengthFrames, 256);
      },
    );

    test('a load that another one replaces between two blocks adds nothing to '
        'it (SEG-288)', () async {
      final held = _HeldRecording(Float32List.fromList(List.filled(256, .9)));
      final first = repository.applySession(_rig(recording: held));
      final rejected = expectLater(first, throwsStateError);
      await _until(() => held.waits);
      // The other one is at the same place when the first goes on.
      final other = _HeldRecording(Float32List.fromList(List.filled(256, .5)));
      final second = repository.applySession(_rig(recording: other));
      await _until(() => other.waits);
      held.rest.complete();
      await rejected;
      other.rest.complete();
      await second;
      expect(repository.state.tracks[0].lengthFrames, 256);
      expect(engine.exportLayer(0, 0, 0), everyElement(.5));
      expect(engine.stops, 0);
      states.forEach(_coherent);
    });

    test('opens without the oldest Undo steps when they do not fit '
        '(SEG-300)', () async {
      const layer = le.HistoryEntry(le.HistoryKind.layer);
      SessionRig rig() => SessionRig(
        baseLengthFrames: 256,
        tracks: [
          SessionRigTrack(
            channel: 0,
            fadeAmount: 1,
            reversed: false,
            lanes: [
              SessionRigLane(
                lane: 0,
                layers: [
                  for (final level in [.1, .2, .3, .4, .5])
                    RecordedSamples(
                      Float32List.fromList(List.filled(256, level)),
                    ),
                ],
                volume: 1,
                muted: false,
                outputMask: 1,
                inputChannel: 0,
                history: const TrackHistory([
                  HistoryEntry(HistoryKind.layer),
                  HistoryEntry(HistoryKind.layer),
                  HistoryEntry(HistoryKind.layer),
                  HistoryEntry(HistoryKind.layer),
                ], undoCount: 3),
              ),
            ],
          ),
        ],
      );
      await repository.applySession(rig());
      expect(repository.state.tracks[0].undoDepth, 3);

      engine.room = 3 * engine.importBytes(256);
      await repository.applySession(rig());
      expect(repository.state.tracks[0].undoDepth, 1);
      expect(repository.state.tracks[0].redoDepth, 1);
      expect(engine.exportHistory(0).entries, const [layer, layer]);
      for (final (i, level) in [.3, .4, .5].indexed) {
        expect(engine.exportLayer(0, 0, i), everyElement(closeTo(level, 1e-6)));
      }

      // And one more that goes before the load is done does not fail it.
      engine.oldestGoes = true;
      await repository.applySession(rig());
      expect(repository.state.tracks[0].undoDepth, 0);
      expect(repository.state.tracks[0].state, TrackState.stopped);
      states.forEach(_coherent);
    });

    test('the loops before it are given back before its own come in '
        '(SEG-288)', () async {
      await repository.applySession(_rig(secondTrack: true));
      engine.released = null;
      await repository.applySession(_rig());
      expect(engine.released, le.EngineResult.ok);
    });

    test('a block the engine refuses fails the load and leaves no track '
        '(SEG-288)', () async {
      engine.refuseBlocks = true;
      await expectLater(repository.applySession(_rig()), throwsStateError);
      expect(engine.staged, isTrue);
      expect(engine.snapshot().tracks[0].lengthFrames, 0);
      states.forEach(_coherent);
      engine.refuseBlocks = false;
      await repository.applySession(_rig());
      expect(repository.state.tracks[0].lengthFrames, 256);
    });

    test('a superseded commit wait never clears the replacement rig', () async {
      engine.holdCommit = true;
      final first = repository.applySession(_rig());
      final rejected = expectLater(first, throwsStateError);
      await _until(() => engine.committed);
      engine.holdCommit = false;
      await repository.applySession(_rig(secondTrack: true));
      await rejected;
      expect(repository.state.tracks[0].lengthFrames, 256);
      expect(repository.state.tracks[1].lengthFrames, 256);
      expect(engine.stops, 0);
      states.forEach(_coherent);
    });
  });
}
