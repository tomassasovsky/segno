import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart';

/// Answers [readHeldImage] from [pcm], after what [before] has queued up.
class _Engine extends MockAudioEngine {
  Float32List pcm = Float32List(0);
  int stamp = 1;
  final Map<int, void Function()> atRead = {};
  final List<HeldRead> before = [];
  int reads = 0;
  final Set<bool> askedRecorded = {};

  @override
  HeldRead readHeldImage(
    int hold,
    int lane, {
    bool heard = false,
    bool recorded = false,
    int offset = 0,
    Float32List? into,
  }) {
    askedRecorded.add(recorded);
    if (into == null) {
      return HeldFrames(pcm.length ~/ (heard ? 2 : 1), stamp: stamp);
    }
    atRead.remove(reads++)?.call();
    if (before.isNotEmpty) return before.removeAt(0);
    final channels = heard ? 2 : 1;
    into.setRange(0, into.length, pcm, offset * channels);
    return HeldFrames(into.length ~/ channels, stamp: stamp);
  }
}

void main() {
  const io = NativeStorageIo();
  late Directory dir;
  late _Engine engine;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('held');
    engine = _Engine()
      ..pcm = Float32List.fromList([
        for (var i = 0; i < 2 * HeldImage.blockSamples + 10; i++) i / 7,
      ]);
  });

  tearDown(() => dir.deleteSync(recursive: true));

  Future<(String, Uint8List)> write(HeldImage image) async {
    final file = File('${dir.path}/out');
    final to = await file.open(mode: FileMode.write);
    try {
      await to.writeFrom([1, 2, 3, 4]); // a header
      return (await image.read(io, to: to), file.readAsBytesSync());
    } finally {
      await to.close();
    }
  }

  String digestOf(Float32List pcm) =>
      io.digestBytes(Uint8List.sublistView(pcm));

  test('writes the image in blocks after the header and digests it', () async {
    for (final heard in [false, true]) {
      final image = HeldImage(engine, 1, lane: 0, heard: heard);
      expect(image.frames, engine.pcm.length ~/ (heard ? 2 : 1));
      final (digest, bytes) = await write(image);
      expect(digest, digestOf(engine.pcm));
      expect(bytes.sublist(0, 4), [1, 2, 3, 4]);
      expect(bytes.sublist(4), Uint8List.sublistView(engine.pcm));
    }
  });

  test('reads the image as it was recorded only when asked to', () async {
    await write(HeldImage(engine, 1, lane: 0));
    expect(engine.askedRecorded, {false});
    engine.askedRecorded.clear();
    final (digest, _) = await write(
      HeldImage(engine, 1, lane: 0, recorded: true),
    );
    expect(engine.askedRecorded, {true});
    expect(digest, digestOf(engine.pcm));
  });

  test('waits while an overdub moves the image', () async {
    engine.before.addAll([const HeldBusy(), const HeldBusy()]);
    final (digest, _) = await write(HeldImage(engine, 1, lane: 0));
    expect(digest, digestOf(engine.pcm));
  });

  test('reads again from the start once an ending was added', () async {
    final image = HeldImage(engine, 1, lane: 0);
    engine.atRead[1] = () {
      engine
        ..pcm = Float32List.fromList([for (final v in engine.pcm) v + 1])
        ..stamp = 2;
    };
    final (digest, bytes) = await write(image);
    expect(digest, digestOf(engine.pcm));
    expect(bytes.sublist(4), Uint8List.sublistView(engine.pcm));
  });

  test('says so when the image goes', () async {
    final image = HeldImage(engine, 1, lane: 0);
    engine.before.add(const HeldGone());
    await expectLater(image.read(io), throwsA(isA<HeldImageGone>()));
  });

  test('the native engine holds a take through a Clear', () async {
    final engine = PumpedNativeEngine();
    addTearDown(engine.dispose);
    expect(
      engine.start(const EngineConfig(sampleRate: 48000)),
      EngineResult.ok,
    );
    final pcm = Float32List.fromList([
      for (var i = 0; i < 70000; i++) (i % 97) / 97,
    ]);
    expect(engine.importTrackLane(0, 0, pcm), EngineResult.ok);
    expect(engine.commitSession(pcm.length, loopBeats: 0), EngineResult.ok);
    engine.pump();
    final hold = engine.holdImage(0, 0);
    final image = HeldImage(engine, hold, lane: 0);
    expect(image.frames, pcm.length);
    expect(HeldImage(engine, hold, lane: 0, heard: true).frames, 0);
    engine
      ..clear()
      ..pump();
    expect(engine.exportTrackLane(0, 0), isEmpty);
    expect(await image.read(io), digestOf(pcm));
    engine.releaseHold(hold);
    expect(() => engine.readHeldImage(hold, 0), throwsStateError);
  });
}
