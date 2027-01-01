import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:segno_engine/testing.dart';
import 'package:session_repository/session_repository.dart';
import 'package:session_repository/src/session_audio_files.dart';
import 'package:session_repository/testing.dart';
import 'package:wav_codec/wav_codec.dart';

import 'helpers/bundle_files.dart';
import 'helpers/fake_session_engine.dart';

/// What a session recorded at another rate brought is saved as it was recorded
/// (SEG-288).
void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('segno_own_rate'));
  tearDown(() {
    SessionRepository.debugOnSaveWrite = null;
    root.deleteSync(recursive: true);
  });

  String bundle() => '${root.path}/s-a';

  SessionRepository repository(FakeSessionEngine engine) => SessionRepository(
    guards: GuardRegistry(),
    engine: engine,
    sessionsRoot: () async => root.path,
    syncDirectory: (_) {},
  );

  Future<Session> save(FakeSessionEngine engine) =>
      repository(engine).save(bundle(), settings: const SessionSettings());

  Float32List ramp(int samples, double from) =>
      Float32List.fromList([for (var i = 0; i < samples; i++) from + i / 64]);

  Uint8List wav(Float32List samples, int channels, int rate) =>
      WavCodec.encodeFloat32(
        samples: samples,
        sampleRate: rate,
        channels: channels,
      );

  Map<String, dynamic> manifest(String dir) =>
      jsonDecode(File('$dir/${Session.manifestName}').readAsStringSync())
          as Map<String, dynamic>;

  Uint8List mixdown() =>
      File('${bundle()}/${SessionRepository.mixdownName}').readAsBytesSync();

  // Eight frames at 48 kHz play what seven were at 44.1 kHz.
  final recorded = ramp(7, 1);
  final recordedHeard = ramp(14, 2);
  final played = ramp(8, 3);
  final playedHeard = ramp(16, 4);

  FakeSessionEngine opened({Float32List? pass}) {
    final engine = FakeSessionEngine()
      ..seedLayers(0, [played, pass ?? played], undoDepth: 1)
      ..seedHeard(0, 0, [playedHeard, playedHeard]);
    engine.recordedImages[(0, 0)] = RecordedImage(44100, {
      (0, false): recorded,
      (0, true): recordedHeard,
    });
    if (pass == null) {
      engine.recordedImages[(0, 1)] = engine.recordedImages[(0, 0)]!;
    }
    return engine;
  }

  test('a recording is saved at its own rate, with the length it has in the '
      'session, and a pass over it at the rate of the device', () async {
    final pass = ramp(8, 5);
    final engine = opened(pass: pass);

    final saved = await save(engine);

    final [step, loop] = saved.tracks.single.lanes.single.layers;
    expect(saved.sampleRate, 48000);
    expect(saved.tracks.single.lengthFrames, 8);
    expect(step.lengthFrames, 8);
    expect(step.identity!.sampleRate, 44100);
    expect(step.identity!.frames, 7);
    expect(step.heardIdentity!.sampleRate, 44100);
    expect(step.heardIdentity!.frames, 7);
    expect(loop.lengthFrames, isNull);
    expect(loop.identity!.sampleRate, 48000);
    expect(loop.identity!.frames, 8);
    List<int> bytes(int layer, {bool heard = false}) =>
        File(layerPath(bundle(), layer: layer, heard: heard)!)
            .readAsBytesSync();
    expect(bytes(0), wav(recorded, 1, 44100));
    expect(bytes(0, heard: true), wav(recordedHeard, 2, 44100));
    expect(bytes(1), wav(pass, 1, 48000));
    expect(bytes(1, heard: true), wav(playedHeard, 2, 48000));
    expect(Session.fromJson(manifest(bundle())), saved);
    expect(engine.holdsLeft, 0);
  });

  test('the mixdown is what plays, at the rate of the device', () async {
    await save(opened());
    final ofPlayed = mixdown();
    final files = audioFiles(bundle());
    // The same loop, recorded at the rate of the device.
    Directory(bundle()).deleteSync(recursive: true);
    await save(
      FakeSessionEngine()
        ..seedTrack(0, played)
        ..seedHeard(0, 0, [playedHeard]),
    );

    expect(ofPlayed, mixdown());
    // Nothing that was made for it stays.
    expect(files, hasLength(2));
    expect(files, everyElement(endsWith('_44100.wav')));
  });

  test('a recording keeps its file when its session is saved at another rate, '
      'and back at the first', () async {
    final first = FakeSessionEngine(sampleRate: 44100)..seedTrack(0, recorded);
    await save(first);
    final [name] = audioFiles(bundle());
    final written = <String>[];
    SessionRepository.debugOnSaveWrite = written.add;

    await save(
      FakeSessionEngine()
        ..seedTrack(0, played)
        ..recordedImages[(0, 0)] = RecordedImage(44100, {(0, false): recorded}),
    );
    final [other] = audioFiles(bundle());
    await save(first);

    expect(other, name.replaceFirst('.wav', '_44100.wav'));
    expect(audioFiles(bundle()), [name]);
    expect(
      written.where((path) => path.contains(SessionRepository.audioFolder)),
      isEmpty,
    );
  });

  test('two recordings with the same samples at two rates are two '
      'files', () async {
    final silence = Float32List(8);
    final engine = FakeSessionEngine()
      ..seedTrack(0, silence)
      ..seedTrack(1, silence)
      ..recordedImages[(1, 0)] = RecordedImage(44100, {(0, false): silence});

    final saved = await save(engine);

    expect(audioFiles(bundle()), hasLength(2));
    for (final (track, rate) in [(0, 48000), (1, 44100)]) {
      expect(
        File(layerPath(bundle(), track: track)!).readAsBytesSync(),
        wav(silence, 1, rate),
      );
      final layer = saved.tracks[track].lanes.single.layers.single;
      expect(layer.identity!.sampleRate, rate);
    }
  });

  test('a recording of the rate of the device that is a frame shorter than its '
      'loop is saved so, and plays as long as the loop in the mix', () async {
    final engine = FakeSessionEngine()
      ..seedTrack(0, played)
      ..recordedImages[(0, 0)] = RecordedImage(48000, {(0, false): recorded});

    final saved = await save(engine);
    final ofPlayed = mixdown();

    final layer = saved.tracks.single.lanes.single.layers.single;
    expect((layer.identity!.sampleRate, layer.identity!.frames), (48000, 7));
    expect(layer.lengthFrames, 8);
    expect(
      File(layerPath(bundle())!).readAsBytesSync(),
      wav(recorded, 1, 48000),
    );
    Directory(bundle()).deleteSync(recursive: true);
    await save(FakeSessionEngine()..seedTrack(0, played));
    expect(ofPlayed, mixdown());
  });

  test('a save needs room for what it converts for the mixdown', () async {
    final engine = opened()..freeBytes = 1 << 20;
    await save(engine);
    // Both recordings, the mix, and the heard loop as it plays.
    const headers = 4 * WavCodec.headerBytes;
    const needed = headers + 4 * (7 + 14 + 8 + 16);
    Directory(bundle()).deleteSync(recursive: true);

    engine.freeBytes = needed - 1;
    await expectLater(save(engine), throwsA(isA<FileSystemException>()));
    engine.freeBytes = needed;
    await save(engine);
  });

  test('the copy of a session without lost recordings keeps the rate of the '
      'others, and is as long where a lane is silent', () async {
    final engine = FakeSessionEngine()
      ..seedTrack(0, played)
      ..seedHeard(0, 0, [playedHeard])
      ..seedLane(0, 1, ramp(8, 6))
      ..recordedImages[(0, 0)] = RecordedImage(44100, {
        (0, false): recorded,
        (0, true): recordedHeard,
        (1, false): ramp(7, 7),
      });
    final sessions = repository(engine);
    await save(engine);
    File(layerPath(bundle(), lane: 1)!).deleteSync();
    File(layerPath(bundle(), heard: true)!).deleteSync();
    final lost = await audioToRepair(
      const NativeStorageIo(),
      bundle(),
      Session.fromJson(manifest(bundle())),
    );
    expect(lost, hasLength(2));

    final (:id, conversion: _) = await sessions.copyWithoutAudio(
      's-a',
      recordings: lost,
    );

    final copy = '${root.path}/$id';
    final lanes = Session.fromJson(manifest(copy)).tracks.single.lanes;
    for (final lane in lanes) {
      final layer = lane.layers.single;
      expect(layer.lengthFrames, 8);
      expect(layer.identity!.sampleRate, 44100);
      expect(layer.heard, isNull);
      expect(
        File('$copy/${layer.file}').readAsBytesSync(),
        wav(lane.lane == 0 ? recorded : Float32List(7), 1, 44100),
      );
    }
    expect(
      await audioToRepair(
        const NativeStorageIo(),
        copy,
        Session.fromJson(manifest(copy)),
      ),
      isEmpty,
    );
  });

  test('a session opens at another rate with its recordings as they were '
      'made, and back at the first with its first lengths', () async {
    final loop = ramp(700, 1);
    final heard = ramp(1400, 20);
    final first = FakeSessionEngine(sampleRate: 44100)
      ..seedTrack(0, loop)
      ..seedHeard(0, 0, [heard]);
    final saved = await save(first);

    final there = await repository(FakeSessionEngine(sampleRate: 96000))
        .read(bundle());

    final length = (700 * 96000 / 44100).round();
    expect(there.session.sampleRate, 96000);
    expect(there.session.baseLengthFrames, length);
    expect(there.session.tracks.single.lengthFrames, length);
    for (final (audio, samples) in [
      (there.laneStems[(0, 0)]!.single, loop),
      (there.heardStems[(0, 0)]!.single!, heard),
    ]) {
      expect(audio.sampleRate, 44100);
      expect(audio.frames, 700);
      expect(audio.lengthFrames, length);
      expect(await samplesOf(audio), samples);
    }
    final back = await repository(first).read(bundle());
    expect(back.session, saved);
    expect(back.laneStems[(0, 0)]!.single.lengthFrames, 700);
  });

  test('a recording longer than any loop is refused, at the rate it was '
      'recorded at', () async {
    await save(FakeSessionEngine()..seedTrack(0, played));
    final file = File('${bundle()}/${Session.manifestName}');
    final json = manifest(bundle());
    final layer =
        ((((json['tracks'] as List).single as Map)['lanes'] as List).single
                as Map)['layers']
            as List;
    (layer.single as Map<String, dynamic>)
      ..['lengthFrames'] = 8
      ..remove('audioId');
    file.writeAsStringSync(jsonEncode(json));
    // A second longer than the longest loop, at one frame a second.
    File(layerPath(bundle())!).writeAsBytesSync(wav(Float32List(601), 1, 1));

    await expectLater(
      repository(FakeSessionEngine()).read(bundle()),
      throwsA(
        isA<SessionCorruptLayers>().having(
          (e) => e.reason,
          'reason',
          contains('longer than any loop'),
        ),
      ),
    );
  });

  test('lanes of one track whose recordings differ are refused', () async {
    await save(
      FakeSessionEngine()
        ..seedTrack(0, played)
        ..seedLane(0, 1, ramp(8, 6)),
    );
    final file = File('${bundle()}/${Session.manifestName}');
    final json = manifest(bundle());
    final lanes = ((json['tracks'] as List).single as Map)['lanes'] as List;
    (((lanes.last as Map)['layers'] as List).single as Map<String, dynamic>)
      ..['lengthFrames'] = 8
      ..remove('audioId');
    file.writeAsStringSync(jsonEncode(json));
    File(layerPath(bundle(), lane: 1)!)
        .writeAsBytesSync(wav(ramp(7, 6), 1, 44100));

    await expectLater(
      repository(FakeSessionEngine()).read(bundle()),
      throwsA(
        isA<SessionCorruptLayers>().having(
          (e) => e.reason,
          'reason',
          contains('differ from lane 0'),
        ),
      ),
    );
  });
}
