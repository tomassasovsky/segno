import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno_engine/segno_engine.dart' hide TrackHistory;
import 'package:session_repository/session_repository.dart' hide EngineResult;
import 'package:session_repository/testing.dart';
import 'package:wav_codec/wav_codec.dart';

import 'helpers/bundle_files.dart';
import 'helpers/fake_session_engine.dart';

/// Calls [onRead] with the hold before each block a save reads.
class _PressedEngine extends FakeSessionEngine {
  void Function(int hold)? onRead;

  /// Throws once, as when an overdub starts as the image at this ordinal is
  /// to be held.
  int? changesOnHold;

  @override
  int holdImage(int channel, int ordinal) {
    if (ordinal != changesOnHold) return super.holdImage(channel, ordinal);
    changesOnHold = null;
    throw const HeldImageGone();
  }

  @override
  HeldRead readHeldImage(
    int hold,
    int lane, {
    bool heard = false,
    bool recorded = false,
    int offset = 0,
    Float32List? into,
  }) {
    if (into != null) onRead?.call(hold);
    return super.readHeldImage(
      hold,
      lane,
      heard: heard,
      recorded: recorded,
      offset: offset,
      into: into,
    );
  }
}

/// A save reads and writes in blocks while the player plays on (SEG-300).
void main() {
  late Directory root;
  late _PressedEngine engine;
  late SessionRepository sessions;

  SessionRepository repository(AudioEngine engine) => SessionRepository(
    guards: GuardRegistry(),
    engine: engine,
    sessionsRoot: () async => root.path,
    syncDirectory: (_) {},
  );

  setUp(() {
    root = Directory.systemTemp.createTempSync('segno_save_blocks');
    engine = _PressedEngine();
    sessions = repository(engine);
  });
  tearDown(() => root.deleteSync(recursive: true));

  String bundle() => '${root.path}/s-a';

  Future<Session> save() =>
      sessions.save(bundle(), settings: const SessionSettings());

  Float32List noise(int samples, int seed) {
    final random = math.Random(seed);
    return Float32List.fromList([
      for (var i = 0; i < samples; i++) random.nextDouble() * 2 - 1,
    ]);
  }

  Float32List filled(double value) => Float32List(4)..fillRange(0, 4, value);

  Uint8List wav(Float32List samples, int channels) => WavCodec.encodeFloat32(
    samples: samples,
    sampleRate: 48000,
    channels: channels,
  );

  test('the files are those of a save in one piece, to the byte', () async {
    // Longer than a block, and no multiple of one.
    const block = HeldImage.blockSamples;
    final long = noise(3 * (block + 1000), 1);
    final short = noise(block + 1000, 2);
    final tiny = noise(3, 3);
    final heard = noise(2 * short.length, 4);
    engine
      ..seedTrack(0, long, volume: 0.7)
      ..seedTrack(1, short, volume: 0.9)
      ..seedHeard(1, 0, [heard])
      ..seedTrack(2, tiny);

    final saved = await save();

    Uint8List bytes(int track, {bool heard = false}) =>
        File(layerPath(bundle(), track: track, heard: heard)!)
            .readAsBytesSync();
    expect(bytes(0), wav(long, 1));
    expect(bytes(1), wav(short, 1));
    expect(bytes(1, heard: true), wav(heard, 2));
    expect(bytes(2), wav(tiny, 1));

    final gains = [
      for (final track in saved.tracks)
        track.lanes.single.volume * track.lanes.single.balance,
    ];
    final folded = Float32List(short.length);
    for (var i = 0; i < folded.length; i++) {
      folded[i] = (heard[2 * i] + heard[2 * i + 1]) * 0.5;
    }
    var period = long.length;
    while (period % tiny.length != 0) {
      period += long.length;
    }
    final mix = Float32List(period);
    for (final (track, pcm) in [long, folded, tiny].indexed) {
      for (var i = 0; i < period; i++) {
        mix[i] += pcm[i % pcm.length] * gains[track];
      }
    }
    expect(
      File('${bundle()}/${SessionRepository.mixdownName}').readAsBytesSync(),
      wav(mix, 1),
    );
    expect(engine.holdsLeft, 0);
  });

  group('a step given up for memory while the save runs', () {
    // Undo steps 1 and 2, the loop 3, the Redo step 4: holds 1 to 4.
    void seed() => engine.seedLayers(
      0,
      [filled(1), filled(2), filled(3), filled(4)],
      undoDepth: 2,
      redoDepth: 1,
    );

    /// Loses [hold] at the [read]th block read of it: a save reads each image
    /// once to name it and once to write it.
    void lose(int hold, {required int read}) {
      var reads = 0;
      engine.onRead = (reading) {
        if (reading == hold && ++reads == read) engine.goneHolds.add(hold);
      };
    }

    for (final read in [1, 2]) {
      test('is left out with those beyond it (read $read)', () async {
        seed();
        lose(2, read: read);

        final saved = await save();

        final lane = saved.tracks.single.lanes.single;
        expect(lane.history.undoCount, 0);
        expect(lane.history.redoCount, 1);
        expect(audioFiles(bundle()), hasLength(2));
        final opened = await sessions.read(bundle());
        expect((await stemsOf(opened.laneStems))[(0, 0)], [
          filled(3),
          filled(4),
        ]);
        expect(engine.holdsLeft, 0);
      });
    }

    test('is no recording the session is still given', () async {
      seed();
      lose(1, read: 2);
      await save();
      // The engine has given it up too.
      engine
        ..onRead = null
        ..goneHolds.clear();

      expect(
        await sessions.saveKeepingAudio(
          bundle(),
          settings: const SessionSettings(),
        ),
        isNotNull,
      );
    });

    test('keeps a save nobody asked for from replacing the bundle that '
        'has it', () async {
      seed();
      await save();
      engine.onRead = (hold) {
        // The second save's oldest step.
        if (hold == 5) engine.goneHolds.add(hold);
      };

      expect(
        await sessions.saveKeepingAudio(
          bundle(),
          settings: const SessionSettings(),
        ),
        isNull,
      );
      final kept = await sessions.read(bundle());
      expect((await stemsOf(kept.laneStems))[(0, 0)], hasLength(4));
      expect(root.listSync(), hasLength(1));
      expect(engine.holdsLeft, 0);
    });
  });

  test('a loop a Clear took before it was written: what the rig holds then is '
      'saved', () async {
    engine
      ..seedTrack(0, filled(1))
      ..seedTrack(1, filled(2));
    engine.onRead = (hold) {
      engine
        ..onRead = null
        ..goneHolds.add(hold)
        ..seedTrack(0, filled(3));
    };

    await save();

    final opened = await sessions.read(bundle());
    expect((await stemsOf(opened.laneStems))[(0, 0)]!.single, filled(3));
    expect((await stemsOf(opened.laneStems))[(1, 0)]!.single, filled(2));
    expect(engine.holdsLeft, 0);
  });

  test('an overdub that starts as the loops are captured: the save starts '
      'again', () async {
    // The steps are held by then, the loop is not.
    engine
      ..seedLayers(0, [filled(1), filled(2), filled(3)], undoDepth: 2)
      ..changesOnHold = 2;

    await save();

    final opened = await sessions.read(bundle());
    expect((await stemsOf(opened.laneStems))[(0, 0)], [
      filled(1),
      filled(2),
      filled(3),
    ]);
    expect(engine.holdsLeft, 0);
  });

  test('a save that keeps losing its loop fails, and the bundle there '
      'stays', () async {
    engine.seedTrack(0, filled(1));
    await save();
    engine
      ..seedTrack(0, filled(2))
      ..onRead = engine.goneHolds.add;

    await expectLater(save(), throwsA(isA<HeldImageGone>()));

    final opened = await sessions.read(bundle());
    expect((await stemsOf(opened.laneStems))[(0, 0)]!.single, filled(1));
    expect(engine.holdsLeft, 0);
  });

  test('Clear and a new take during the save leave in the bundle what played '
      'when it began', () async {
    final native = PumpedNativeEngine();
    addTearDown(native.dispose);
    native.start(const EngineConfig(sampleRate: 48000));
    final pcm = noise(3 * HeldImage.blockSamples, 5);
    expect(native.importTrackLane(0, 0, pcm), EngineResult.ok);
    expect(native.commitSession(pcm.length, loopBeats: 0), EngineResult.ok);
    native.pump();
    final repository_ = repository(native);

    var done = false;
    final saving = repository_
        .save(bundle(), settings: const SessionSettings())
        .whenComplete(() => done = true);
    var turns = 0;
    while (!done) {
      if (turns == 2) native.clear();
      if (turns == 4) native.record();
      native
        ..pump(input: 0.5)
        ..snapshot();
      turns++;
      await Future<void>.delayed(Duration.zero);
    }
    await saving;

    expect(turns, greaterThan(4));
    expect(native.snapshot().tracks.first.state, isNot(TrackState.playing));
    final opened = await repository_.read(bundle());
    expect((await stemsOf(opened.laneStems))[(0, 0)]!.single, pcm);
  });
}
