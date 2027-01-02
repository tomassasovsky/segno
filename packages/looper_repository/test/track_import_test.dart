import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart'
    show
        AudioDecoder,
        AudioFileInfo,
        AudioProbe,
        BounceGroup,
        ClockSyncSnapshot,
        DecodedAudio,
        EngineException,
        EngineSnapshot,
        MockAudioDecoder,
        MockAudioFile,
        TrackSnapshot;
import 'package:segno_engine/segno_engine.dart'
    as le
    show ClockState, EngineResult, LooperMode, TempoSource, TrackState;

import 'helpers/fake_audio_engine.dart';

/// Eight tracks at 48 kHz, those in [lengths] holding a take of that length.
EngineSnapshot _rig({
  Map<int, int> lengths = const {},
  Map<int, int> redos = const {},
  le.LooperMode mode = le.LooperMode.multi,
  int loop = 0,
  int beats = 0,
  double? bpm,
}) => const EngineSnapshot.initial().copyWith(
  isRunning: true,
  sampleRate: 48000,
  looperMode: mode,
  masterLengthFrames: loop,
  loopBeats: beats,
  tempoBpm: bpm,
  tempoSource: bpm == null ? le.TempoSource.none : le.TempoSource.derived,
  tracks: [
    for (var i = 0; i < 8; i++)
      TrackSnapshot(
        state: lengths.containsKey(i)
            ? le.TrackState.playing
            : le.TrackState.empty,
        volume: 1,
        muted: false,
        lengthFrames: lengths[i] ?? 0,
        undoDepth: 0,
        redoDepth: redos[i] ?? 0,
        rms: 0,
        peak: 0,
      ),
  ],
);

/// A steady external MIDI clock at 90 BPM.
const _synced = ClockSyncSnapshot(state: le.ClockState.synced, bpm: 90);

/// [rig] at the external clock's tempo.
EngineSnapshot _external(EngineSnapshot rig) =>
    rig.copyWith(tempoSource: le.TempoSource.external);

/// A file of [frames] at 48 kHz.
TrackImportFile _file(int frames, {int rate = 48000}) =>
    TrackImportFile(path: 'loop.wav', sampleRate: rate, frames: frames);

/// Two seconds: one bar at 120 BPM.
const _bar = 96000;

/// A decoder that hands its samples out once [ready] completes.
class _SlowDecoder implements AudioDecoder {
  const new(this.inner, this.ready);

  final AudioDecoder inner;
  final Future<void> ready;

  @override
  Future<DecodedAudio> decode(
    String path, {
    required int sampleRate,
    int startFrame = 0,
    int maxFrames = 0,
    bool Function()? cancelled,
    void Function(double fraction)? onProgress,
  }) async {
    await ready;
    return await inner.decode(
      path,
      sampleRate: sampleRate,
      startFrame: startFrame,
      maxFrames: maxFrames,
      cancelled: cancelled,
      onProgress: onProgress,
    );
  }

  @override
  Future<DecodedAudio> adapt(
    DecodedAudio audio, {
    required int frames,
    bool Function()? cancelled,
    void Function(double fraction)? onProgress,
  }) => inner.adapt(
    audio,
    frames: frames,
    cancelled: cancelled,
    onProgress: onProgress,
  );

  @override
  Future<AudioProbe> probe(
    String path, {
    int buckets = 512,
    bool Function()? cancelled,
  }) => inner.probe(path, buckets: buckets, cancelled: cancelled);

  @override
  Future<AudioFileInfo> measure(String path, {bool Function()? cancelled}) =>
      inner.measure(path, cancelled: cancelled);
}

/// A decoder that reads every file and has no memory left to stretch one.
class _FullDecoder extends MockAudioDecoder {
  new({required super.files});

  @override
  Future<DecodedAudio> adapt(
    DecodedAudio audio, {
    required int frames,
    bool Function()? cancelled,
    void Function(double fraction)? onProgress,
  }) => throw const EngineException(le.EngineResult.capacity, 'adapt');
}

void main() {
  const unchanged = UnchangedTiming();
  const oneBar = FileTempoTiming(bars: 1);
  const adaptOne = AdaptTiming(bars: 1);

  group(LooperRepository, () {
    late FakeAudioEngine engine;
    late MockAudioDecoder decoder;
    late StreamController<void> ticker;
    late LooperRepository repo;

    setUp(() {
      engine = FakeAudioEngine()..nextSnapshot = _rig();
      decoder = MockAudioDecoder(
        files: {
          'loop.wav': const MockAudioFile(
            sourceRate: 48000,
            sourceFrames: _bar,
          ),
          'text.wav': const MockAudioFile.refused(le.EngineResult.unsupported),
        },
      );
      ticker = StreamController<void>.broadcast(sync: true);
      repo = LooperRepository(
        engine: engine,
        decoder: decoder,
        ticker: ticker.stream,
      )..startEngine(const EngineConfig());
    });

    tearDown(() async {
      engine.answerWithheld();
      await repo.dispose();
      await ticker.close();
    });

    group('probeImport', () {
      test('returns the length and rate of a file that decodes', () async {
        final probed = await repo.probeImport('loop.wav');

        expect(probed.file, equals(_file(_bar)));
        expect(probed.file?.seconds, equals(2));
      });

      test('says why a file cannot be read', () async {
        expect(
          await repo.probeImport('text.wav'),
          equals((result: EngineResult.unsupported, file: null)),
        );
        expect(
          await repo.probeImport('gone.wav'),
          equals((result: EngineResult.invalid, file: null)),
        );
      });
    });

    group('maxLoopSeconds', () {
      test('is a minute until the player sets a maximum', () {
        expect(repo.maxLoopSeconds, 60);

        repo
          ..stopEngine()
          ..startEngine(const EngineConfig(maxLoopFrames: 48000 * 60 * 3));

        expect(repo.maxLoopSeconds, 180);
      });

      test('is unknown before an audio device ran', () {
        engine.nextSnapshot = const EngineSnapshot.initial();

        expect(repo.maxLoopSeconds, isNull);
      });
    });

    group('checkImport', () {
      TrackImportCheck fits(int frames) =>
          TrackImportCheck.fits(frames: frames, seconds: frames / 48000);

      void expectCheck(
        EngineSnapshot rig,
        int frames,
        TrackImportTiming timing,
        TrackImportCheck expected, {
        int? track = 1,
      }) {
        engine.nextSnapshot = rig;
        expect(
          repo.checkImport(_file(frames), timing, track: track),
          equals(expected),
          reason: '${rig.looperMode} $timing $frames frames',
        );
      }

      test('makes the file the loop on an empty rig, in every mode', () {
        for (final mode in le.LooperMode.values) {
          final rig = _rig(mode: mode, bpm: 90);
          expectCheck(rig, _bar, unchanged, fits(_bar));
          expectCheck(rig, _bar, oneBar, fits(_bar));
        }
      });

      test('counts the length at the rate of the engine', () {
        final check = repo.checkImport(_file(44100, rate: 44100), unchanged);

        expect(check, equals(fits(48000)));
      });

      test('gives a file in Multi the span of the loop', () {
        final rig = _rig(lengths: {0: _bar}, loop: _bar, bpm: 120);

        expectCheck(rig, _bar, unchanged, fits(_bar));
        expectCheck(rig, 1000, unchanged, fits(_bar));
        expectCheck(
          rig,
          _bar + 49,
          unchanged,
          const .refused(TrackImportRefusal.longerThanLoop),
        );
      });

      test('allows a file the converter left a millisecond over', () {
        final rig = _rig(lengths: {0: _bar}, loop: _bar, bpm: 120);

        expectCheck(rig, _bar + 48, unchanged, fits(_bar));
      });

      test('gives a file in Sync and Band the smallest span that holds it', () {
        for (final mode in [le.LooperMode.sync, le.LooperMode.band]) {
          final rig = _rig(
            lengths: {0: _bar},
            loop: _bar,
            bpm: 120,
            mode: mode,
          );

          expectCheck(rig, _bar ~/ 2, unchanged, fits(_bar ~/ 2));
          expectCheck(rig, _bar ~/ 2 + 100, unchanged, fits(_bar));
          expectCheck(rig, _bar + 100, unchanged, fits(_bar * 2));
          expectCheck(rig, _bar * 3, unchanged, fits(_bar * 4));
          expectCheck(
            rig,
            _bar * 4 + 100,
            unchanged,
            const .refused(TrackImportRefusal.longerThanLoop),
          );
        }
      });

      test('keeps the length of a file in Free and Song', () {
        for (final mode in [le.LooperMode.free, le.LooperMode.song]) {
          final rig = _rig(lengths: {0: 5000}, mode: mode, bpm: 90);

          expectCheck(rig, _bar, unchanged, fits(_bar));
        }
      });

      test('takes the tempo of a file beside a take only when it is equal', () {
        for (final mode in le.LooperMode.values) {
          final shared = mode != .free && mode != .song;
          EngineSnapshot rig(double? bpm) => _rig(
            lengths: {0: _bar},
            loop: shared ? _bar : 0,
            mode: mode,
            bpm: bpm,
          );

          expectCheck(rig(120), _bar, oneBar, fits(_bar));
          for (final other in [90.0, null]) {
            expectCheck(
              rig(other),
              _bar,
              oneBar,
              const .refused(TrackImportRefusal.otherTiming),
            );
          }
        }
      });

      test('takes bars only from 30 to 300 BPM', () {
        // Eight seconds: one bar is 30 BPM, ten are 300.
        final rig = _rig();
        const outside = TrackImportCheck.refused(.tempoRange);

        expectCheck(rig, _bar * 4, oneBar, fits(_bar * 4));
        expectCheck(
          rig,
          _bar * 4,
          const FileTempoTiming(bars: 10),
          fits(_bar * 4),
        );
        expectCheck(rig, _bar * 4 + 480, oneBar, outside);
        expectCheck(
          rig,
          _bar * 4 - 480,
          const FileTempoTiming(bars: 10),
          outside,
        );
      });

      test('adapts a file to its bars at the tempo of an empty rig', () {
        for (final mode in le.LooperMode.values) {
          final rig = _rig(mode: mode, bpm: 90);

          expectCheck(rig, _bar, adaptOne, fits(128000));
          expectCheck(
            rig,
            _bar,
            const AdaptTiming(bars: 2),
            const .refused(TrackImportRefusal.tooFar),
          );
        }
      });

      test('adapts only between half and twice the length of the file', () {
        const tooFar = TrackImportCheck.refused(.tooFar);
        final rig = _rig(bpm: 120);

        expectCheck(rig, _bar * 2, adaptOne, fits(_bar));
        expectCheck(rig, _bar * 2 + 1, adaptOne, tooFar);
        expectCheck(rig, _bar ~/ 2, adaptOne, fits(_bar));
        expectCheck(rig, _bar ~/ 2 - 1, adaptOne, tooFar);
      });

      test('adapts nothing without a tempo', () {
        const none = TrackImportCheck.refused(.noTempo);

        expectCheck(_rig(), _bar, adaptOne, none);
        expectCheck(_rig(lengths: {0: _bar}, loop: _bar), _bar, adaptOne, none);
      });

      test('adapts nothing while the tempo of a first loop settles', () {
        expectCheck(
          _rig(
            lengths: {0: _bar},
            loop: _bar,
            beats: 4,
            bpm: 120,
          ).copyWith(tempoSettling: true),
          _bar,
          adaptOne,
          const .refused(TrackImportRefusal.noTempo),
        );
      });

      test('counts the bars of an adapted file in the beats of the loop', () {
        // 120 BPM to a tenth, and a frame off it.
        const loop = _bar * 2 + 2;
        EngineSnapshot rig(le.LooperMode mode) => _rig(
          lengths: {0: loop},
          loop: loop,
          beats: 8,
          bpm: 120,
          mode: mode,
        );
        const two = AdaptTiming(bars: 2);

        for (final mode in [
          le.LooperMode.multi,
          le.LooperMode.sync,
          le.LooperMode.band,
        ]) {
          expectCheck(rig(mode), _bar * 2, two, fits(loop));
        }
        expectCheck(rig(.multi), _bar, adaptOne, fits(loop));
        expectCheck(rig(.sync), _bar, adaptOne, fits(loop ~/ 2));
        expectCheck(
          rig(.multi),
          _bar * 2,
          const AdaptTiming(bars: 3),
          const .refused(TrackImportRefusal.longerThanLoop),
        );
        // Free and Song have no shared loop: the tempo alone counts.
        expectCheck(rig(.free), _bar * 2, two, fits(_bar * 2));
      });

      test('counts as many beats in a bar as the time signature', () {
        for (final (beats, unit) in [(3, 4), (6, 8)]) {
          final rig = _rig(bpm: 120).copyWith(tsNum: beats, tsDen: unit);

          expectCheck(rig, _bar, adaptOne, fits(beats * 24000));
        }
      });

      test('counts bars at the tempo beside a loop that has no beats', () {
        EngineSnapshot rig(int loop) =>
            _rig(lengths: {0: loop}, loop: loop, bpm: 120);

        expectCheck(rig(_bar * 2), 80000, adaptOne, fits(_bar * 2));
        // The bar is a few frames over the loop, and ends with it.
        expectCheck(rig(_bar - 4), 80000, adaptOne, fits(_bar - 4));
      });

      test('holds the maximum loop length against the adapted length', () {
        const second = 48000;
        final rig = _rig(bpm: 120);

        expectCheck(
          rig,
          40 * second,
          const AdaptTiming(bars: 40),
          const .refused(TrackImportRefusal.overMaximum),
        );
        expectCheck(
          rig,
          70 * second,
          const AdaptTiming(bars: 25),
          fits(50 * second),
        );
      });

      test('refuses a take over the maximum loop length', () {
        const over = TrackImportCheck.refused(.overMaximum);
        const minute = 60 * 48000;

        expectCheck(_rig(), minute, unchanged, fits(minute));
        expectCheck(_rig(), minute + 1, unchanged, over);
        // The file fits, and the span that holds it does not.
        expectCheck(
          _rig(
            lengths: {0: minute ~/ 3},
            loop: minute ~/ 3,
            mode: le.LooperMode.sync,
          ),
          minute ~/ 3 * 2 + 100,
          unchanged,
          over,
        );
        expectCheck(
          _rig(lengths: {0: _bar}, loop: _bar),
          minute + 1,
          unchanged,
          over,
        );
      });

      test('refuses a track that holds audio', () {
        final rig = _rig(lengths: {1: _bar}, loop: _bar);

        expectCheck(
          rig,
          _bar,
          unchanged,
          const .refused(TrackImportRefusal.trackNotEmpty),
        );
        expectCheck(rig, _bar, unchanged, fits(_bar), track: null);
      });

      test('only adapts a file under an external clock', () {
        for (final clock in [
          le.ClockState.waiting,
          le.ClockState.synced,
          le.ClockState.lost,
        ]) {
          engine.simulatedClock = ClockSyncSnapshot(state: clock);
          for (final timing in [unchanged, const FileTempoTiming(bars: 1)]) {
            expectCheck(
              _external(_rig(bpm: 120)),
              _bar,
              timing,
              const .refused(TrackImportRefusal.externalClock),
            );
          }
        }
        engine.simulatedClock = _synced;
        expectCheck(_external(_rig(bpm: 90)), _bar, adaptOne, fits(128000));
      });

      test('waits for the external clock to be steady', () {
        const wait = TrackImportCheck.refused(
          TrackImportRefusal.clockNotSynced,
        );
        for (final clock in [le.ClockState.waiting, le.ClockState.lost]) {
          engine.simulatedClock = ClockSyncSnapshot(state: clock);
          expectCheck(_external(_rig(bpm: 90)), _bar, adaptOne, wait);
        }
        // Steady, and its tempo has not reached the empty rig yet.
        engine.simulatedClock = _synced;
        expectCheck(_rig(bpm: 90), _bar, adaptOne, wait);
        // Back at another tempo, which has not reached it either.
        expectCheck(_external(_rig(bpm: 120)), _bar, adaptOne, wait);
        // A loop already at the clock's tempo is never given one.
        expectCheck(
          _rig(lengths: {0: _bar}, loop: _bar, beats: 4, bpm: 120),
          _bar,
          adaptOne,
          fits(_bar),
        );
      });

      test('refuses while the take that defines the loop records', () {
        expectCheck(
          _rig(lengths: {0: 0}),
          _bar,
          unchanged,
          const .refused(TrackImportRefusal.loopRecording),
        );
      });

      test('refuses before an audio device runs', () {
        expectCheck(
          _rig().copyWith(sampleRate: 0),
          _bar,
          unchanged,
          const .refused(TrackImportRefusal.notRunning),
        );
      });

      test('keeps the loop that the Redo of another track needs', () {
        final rig = _rig(redos: {0: 1}, loop: _bar, bpm: 90);
        const other = TrackImportCheck.refused(.otherTiming);

        expectCheck(rig, _bar, oneBar, other);
        // A cleared take gives its loop up to a fresh one.
        engine.undoRestoresClearChannels = {0};
        expectCheck(rig, _bar, oneBar, fits(_bar));
      });

      test('ignores a Redo whose loop went with its Undo', () {
        expectCheck(_rig(redos: {0: 1}), _bar, oneBar, fits(_bar));
      });
    });

    group('importIntoTrack', () {
      Future<TrackImportOutcome> load({
        int track = 1,
        TrackImportTiming timing = oneBar,
      }) => repo.importIntoTrack(_file(_bar), timing, track: track);

      test('sends the file as a stereo pair and keeps the mix', () async {
        final drive = BuiltInEffect(type: TrackEffectType.drive);
        repo
          ..setVolume(0.5, channel: 1)
          ..setLaneEffects(channel: 1, lane: 0, effects: [drive])
          ..setTrackEffects(channel: 1, effects: [drive])
          ..setTrackChainEnabled(channel: 1, enabled: false);
        await repo.settleMixSettings();

        expect(await load(), equals(const TrackImportLanded()));

        final sent = engine.imports.single;
        expect((
          sent.destination,
          sent.lengthFrames,
          sent.bars,
        ), equals((1, _bar, 1)));
        expect(sent.topology?.laneCounts, equals({1: 2}));
        expect(sent.topology?.trackLevels, equals({1: 0.5}));
        expect(sent.topology?.images[(1, 0)]?.pan, equals(-1));
        expect(sent.topology?.images[(1, 1)]?.pan, equals(1));
        expect(sent.laneFx.every((fx) => fx.slots.isEmpty), isTrue);
        expect(sent.trackFx?.slots, hasLength(1));
        expect(sent.trackFx?.enabled, isFalse);
        expect(repo.trackChainEnabled(1), isFalse);
        expect(repo.laneCount(1), equals(2));
        expect(repo.trackLevels[1], equals(0.5));
        expect(repo.laneEffects(1, 0), isEmpty);
        expect(repo.trackEffects(1), hasLength(1));
        expect(decoder.live, isZero);
      });

      test('sends no bars beside a take of the same tempo', () async {
        engine.nextSnapshot = _rig(lengths: {0: _bar}, loop: _bar, bpm: 120);

        expect(await load(), equals(const TrackImportLanded()));
        expect(engine.imports.single.bars, isZero);
      });

      test('sends an adapted file at the length of its bars', () async {
        engine.nextSnapshot = _rig(bpm: 90);

        expect(await load(timing: adaptOne), equals(const TrackImportLanded()));
        final sent = engine.imports.single;
        expect(sent.audio.frames, equals(128000));
        expect(sent.lengthFrames, equals(128000));
        expect(decoder.live, isZero);
      });

      test('sets no tempo with an adapted file where the player did', () async {
        for (final (source, bars) in [
          (le.TempoSource.manual, 0),
          (le.TempoSource.tapped, 0),
          // Nothing but this file holds a derived one.
          (le.TempoSource.derived, 1),
          // A clock's takes the file's exact length.
          (le.TempoSource.external, 1),
        ]) {
          engine
            ..simulatedClock = source == le.TempoSource.external
                ? _synced
                : ClockSyncSnapshot.initial
            ..nextSnapshot = _rig(bpm: 90).copyWith(tempoSource: source);

          await load(timing: adaptOne);

          expect(engine.imports.last.bars, equals(bars), reason: '$source');
        }
      });

      test('sends nothing when there is no memory to adapt it', () async {
        engine.nextSnapshot = _rig(bpm: 90);
        final full = _FullDecoder(
          files: {
            'loop.wav': const MockAudioFile(
              sourceRate: 48000,
              sourceFrames: _bar,
            ),
          },
        );
        final other = LooperRepository(
          engine: engine,
          decoder: full,
          ticker: ticker.stream,
        )..startEngine(const EngineConfig());
        addTearDown(other.dispose);

        expect(
          await other.importIntoTrack(_file(_bar), adaptOne, track: 1),
          equals(const TrackImportFailed(EngineResult.capacity)),
        );
        expect(engine.imports, isEmpty);
        expect(full.live, isZero);
      });

      test('says how far it is, the stretch included', () async {
        engine.nextSnapshot = _rig(bpm: 90);
        final heard = <double>[];

        await repo.importIntoTrack(
          _file(_bar),
          adaptOne,
          track: 1,
          onProgress: heard.add,
        );

        expect(heard, equals([0.125, 0.25, 0.625, 1]));
      });

      test('frees the file when a Cancel stops its stretch', () async {
        engine.nextSnapshot = _rig(bpm: 90);
        var at = 0.0;

        expect(
          await repo.importIntoTrack(
            _file(_bar),
            adaptOne,
            track: 1,
            cancelled: () => at > 0.5,
            onProgress: (fraction) => at = fraction,
          ),
          equals(const TrackImportCancelled()),
        );
        expect(engine.imports, isEmpty);
        expect(decoder.live, isZero);
      });

      test('stops at a Cancel that comes once the file is read', () async {
        var at = 0.0;

        expect(
          await repo.importIntoTrack(
            _file(_bar),
            unchanged,
            track: 1,
            cancelled: () => at == 1,
            onProgress: (fraction) => at = fraction,
          ),
          equals(const TrackImportCancelled()),
        );
        expect(engine.imports, isEmpty);
        expect(decoder.live, isZero);
        expect(
          await repo.importIntoTrack(_file(_bar), unchanged, track: 1),
          equals(const TrackImportLanded()),
        );
      });

      test('ends an adapted file with a loop a few frames shorter', () async {
        engine.nextSnapshot = _rig(
          lengths: {0: _bar - 4},
          loop: _bar - 4,
          bpm: 120,
        );

        expect(await load(timing: adaptOne), equals(const TrackImportLanded()));
        expect(engine.imports.single.audio.frames, equals(_bar - 4));
      });

      test('fills only its own bars of a longer loop', () async {
        engine.nextSnapshot = _rig(
          lengths: {0: _bar * 2},
          loop: _bar * 2,
          beats: 8,
          bpm: 120,
        );

        expect(await load(timing: adaptOne), equals(const TrackImportLanded()));
        expect(engine.imports.single.audio.frames, equals(_bar));
        expect(engine.imports.single.lengthFrames, equals(_bar * 2));
      });

      test('is not listed as a Bounce', () async {
        await load();

        expect(repo.latestBounce(redo: false), isNull);
      });

      test('ends the listing of an older Bounce onto its track', () async {
        engine.nextSnapshot = _rig(lengths: {0: _bar}, loop: _bar, bpm: 120);
        final run = repo
            .bounce(
              const SelectedRender(sources: {0}, tails: RenderTailRule.cut),
              destination: 1,
              keepSources: true,
            )
            .run!;
        expect((await run.outcome).landed, isTrue);
        expect(repo.latestBounce(redo: false), isNotNull);

        // The player cleared the result, and loads a file there.
        expect(await load(), equals(const TrackImportLanded()));

        expect(repo.latestBounce(redo: false), isNull);
      });

      test('does not decode a file the rig cannot take', () async {
        engine.nextSnapshot = _rig(lengths: {1: _bar}, loop: _bar);

        expect(
          await load(),
          equals(const TrackImportRefused(TrackImportRefusal.trackNotEmpty)),
        );
        expect(decoder.requests, isEmpty);
      });

      test('refuses a track that filled while the file decoded', () async {
        final outcome = load();
        engine.nextSnapshot = _rig(lengths: {1: _bar}, loop: _bar);

        expect(
          await outcome,
          equals(const TrackImportRefused(TrackImportRefusal.trackNotEmpty)),
        );
        expect(engine.imports, isEmpty);
        expect(decoder.live, isZero);
      });

      test('takes the length that fits the rig after the decode', () async {
        engine.nextSnapshot = _rig(lengths: {0: _bar * 2}, loop: _bar * 2);
        final outcome = load(timing: unchanged);
        engine.nextSnapshot = _rig();

        expect(await outcome, equals(const TrackImportLanded()));
        expect(engine.imports.single.lengthFrames, equals(_bar));
      });

      group('while the file decodes', () {
        late Completer<void> decoding;
        late LooperRepository slow;

        setUp(() {
          decoding = Completer<void>();
          slow = LooperRepository(
            engine: engine,
            decoder: _SlowDecoder(decoder, decoding.future),
            ticker: ticker.stream,
          )..startEngine(const EngineConfig());
        });

        tearDown(() => slow.dispose());

        Future<void> expectStopped(Future<TrackImportOutcome> outcome) async {
          decoding.complete();
          expect(
            await outcome,
            equals(const TrackImportFailed(EngineResult.tracksChanged)),
          );
          expect(engine.imports, isEmpty);
          expect(decoder.live, isZero);
        }

        test('another session that opens stops it', () async {
          final outcome = slow.importIntoTrack(
            _file(_bar),
            unchanged,
            track: 1,
          );
          await slow.applySession(const SessionRig());

          await expectStopped(outcome);
        });

        test('another tempo stops one that adapts', () async {
          engine.nextSnapshot = _rig(bpm: 90);
          final outcome = slow.importIntoTrack(_file(_bar), adaptOne, track: 1);
          engine.nextSnapshot = _rig(bpm: 100);

          await expectStopped(outcome);
        });

        test('a clock that moves a little does not stop one', () async {
          engine
            ..simulatedClock = _synced
            ..nextSnapshot = _external(_rig(bpm: 90));
          final outcome = slow.importIntoTrack(_file(_bar), adaptOne, track: 1);
          engine.nextSnapshot = _external(_rig(bpm: 90.03));
          decoding.complete();

          expect(await outcome, equals(const TrackImportLanded()));
          final sent = engine.imports.single;
          expect(sent.audio.frames, equals(128000));
          expect(sent.lengthFrames, equals(128000));
          expect(sent.bars, equals(1));
        });

        for (final mode in [le.LooperMode.free, le.LooperMode.song]) {
          test('nor one beside a $mode take', () async {
            EngineSnapshot rig(double bpm) =>
                _external(_rig(lengths: {0: _bar}, mode: mode, bpm: bpm));
            engine
              ..simulatedClock = _synced
              ..nextSnapshot = rig(90);
            final outcome = slow.importIntoTrack(
              _file(_bar),
              adaptOne,
              track: 1,
            );
            engine.nextSnapshot = rig(90.03);
            decoding.complete();

            expect(await outcome, equals(const TrackImportLanded()));
            final sent = engine.imports.single;
            expect(sent.lengthFrames, equals(128000));
            expect(sent.bars, isZero);
          });
        }

        test('a clock that changes its tempo stops one', () async {
          engine
            ..simulatedClock = _synced
            ..nextSnapshot = _external(_rig(bpm: 90));
          final outcome = slow.importIntoTrack(_file(_bar), adaptOne, track: 1);
          engine.nextSnapshot = _external(_rig(bpm: 90.2));

          await expectStopped(outcome);
        });

        test('a loop the clock retimed stops one', () async {
          EngineSnapshot loop(int frames, double bpm) => _external(
            _rig(lengths: {0: frames}, loop: frames, beats: 4, bpm: bpm),
          );
          engine
            ..simulatedClock = _synced
            ..nextSnapshot = loop(128000, 90);
          final outcome = slow.importIntoTrack(_file(_bar), adaptOne, track: 1);
          engine.nextSnapshot = loop(127957, 90.03);

          await expectStopped(outcome);
        });

        test('a Cancel leaves the track empty', () async {
          var cancelled = false;
          final outcome = slow.importIntoTrack(
            _file(_bar),
            unchanged,
            track: 1,
            cancelled: () => cancelled,
          );
          cancelled = true;
          decoding.complete();

          expect(await outcome, equals(const TrackImportCancelled()));
          expect(engine.imports, isEmpty);
          expect(decoder.live, isZero);
        });

        test('another sample rate stops it', () async {
          final outcome = slow.importIntoTrack(
            _file(_bar),
            unchanged,
            track: 1,
          );
          engine.nextSnapshot = _rig().copyWith(sampleRate: 44100);

          await expectStopped(outcome);
        });
      });

      test('is refused, like a probe, without a decoder', () async {
        final bare = LooperRepository(engine: engine, ticker: ticker.stream);
        addTearDown(bare.dispose);

        expect(
          await bare.importIntoTrack(_file(_bar), unchanged, track: 1),
          equals(const TrackImportFailed(EngineResult.unsupported)),
        );
        expect(
          await bare.probeImport('loop.wav'),
          equals((result: EngineResult.unsupported, file: null)),
        );
      });

      test('leaves the record of a later Bounce alone on Redo', () async {
        await load();
        engine.nextSnapshot = _rig(lengths: {1: _bar}, loop: _bar, bpm: 120);
        final run = repo
            .bounce(
              const SelectedRender(sources: {1}, tails: RenderTailRule.cut),
              destination: 1,
              keepSources: true,
            )
            .run!;
        expect((await run.outcome).landed, isTrue);
        final later = repo.latestBounce(redo: false)!.bounce;
        const step = BounceGroup(destination: 1, sources: {}, whole: true);
        engine.bounceGroups[(1, redo: false)] = step;
        engine.bounceGroups[(1, redo: true)] = step;

        await repo.undoBounce(channel: 1);
        await repo.undoBounce(channel: 1); // the import
        await repo.redoBounce(channel: 1);

        expect(repo.bounceInPlace(later), isFalse);
        await repo.redoBounce(channel: 1);
        expect(repo.bounceInPlace(later), isTrue);
      });

      test('leaves the track free after each ending', () async {
        engine.bounceResult = le.EngineResult.notReady;
        expect(
          await load(),
          equals(const TrackImportFailed(EngineResult.notReady)),
        );
        engine
          ..bounceResult = le.EngineResult.ok
          ..bounceAdmission = le.EngineResult.capacity;
        expect(
          await load(),
          equals(const TrackImportFailed(EngineResult.capacity)),
        );
        expect(repo.laneCount(1), equals(1));
        engine.bounceAdmission = le.EngineResult.ok;

        expect(await load(), equals(const TrackImportLanded()));
        expect(decoder.live, isZero);
      });

      test('refuses a second import while one is with the engine', () async {
        engine.withholdReceipts = true;
        final first = load();
        while (engine.imports.isEmpty) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }

        expect(
          await load(track: 2),
          equals(const TrackImportFailed(EngineResult.notReady)),
        );
        var read = false;
        expect(
          await repo.importIntoTrack(
            _file(_bar),
            oneBar,
            track: 2,
            cancelled: () => read,
            onProgress: (fraction) => read = fraction == 1,
          ),
          equals(const TrackImportCancelled()),
        );
        engine.answerWithheld();
        expect(await first, equals(const TrackImportLanded()));
      });

      test('reports the failure of a file that does not decode', () async {
        decoder.files['loop.wav'] = const MockAudioFile.refused(
          le.EngineResult.invalid,
        );

        expect(
          await load(),
          equals(const TrackImportFailed(EngineResult.invalid)),
        );
        expect(engine.imports, isEmpty);
      });
    });
  });
}
