import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';

import 'helpers/bundle_files.dart';
import 'helpers/fake_session_engine.dart';

/// Every saved layer records what its file holds (SEG-58).
void main() {
  late Directory root;
  late FakeSessionEngine engine;

  setUp(() {
    root = Directory.systemTemp.createTempSync('segno_identity');
    engine = FakeSessionEngine();
  });
  tearDown(() => root.deleteSync(recursive: true));

  SessionRepository repo() => SessionRepository(
    guards: GuardRegistry(),
    engine: engine,
    sessionsRoot: () async => root.path,
    syncDirectory: (_) {},
  );

  String bundle() => '${root.path}/s-a';

  Map<String, dynamic> manifest() =>
      jsonDecode(File('${bundle()}/session.json').readAsStringSync())
          as Map<String, dynamic>;

  Map<String, dynamic> firstLayer(Map<String, dynamic> json) {
    final track = (json['tracks'] as List<dynamic>).first;
    final lane = ((track as Map<String, dynamic>)['lanes'] as List).first;
    return ((lane as Map<String, dynamic>)['layers'] as List).first
        as Map<String, dynamic>;
  }

  /// `sha256:` and the digest of [bytes], through the engine's own hash.
  String idOf(List<int> bytes) {
    final sha = const NativeStorageIo().digestBytes(Uint8List.fromList(bytes));
    return 'sha256:$sha';
  }

  test('a save records the digest and format of the exact samples', () async {
    engine.seedTrack(0, Float32List.fromList([0, 0.5, -0.5, 1]));

    final saved = await repo().save(
      bundle(),
      settings: const SessionSettings(),
    );

    final layer = firstLayer(manifest());
    expect(
      layer['audioId'],
      idOf([
        ...[0x00, 0x00, 0x00, 0x00],
        ...[0x00, 0x00, 0x00, 0x3f],
        ...[0x00, 0x00, 0x00, 0xbf],
        ...[0x00, 0x00, 0x80, 0x3f],
      ]),
    );
    expect(layer['frames'], 4);
    expect(layer['sampleRate'], 48000);
    expect(layer['channels'], 1);
    expect(layer['encoding'], 'f32');
    expect(layer.containsKey('heardAudio'), isFalse);
    // The save returns the manifest it wrote, identities included.
    expect(firstLayer(saved.toJson()), layer);
  });

  test('a heard image has its own identity, in stereo', () async {
    engine
      ..seedTrack(0, Float32List.fromList([1, 1]))
      ..seedHeard(0, 0, [
        Float32List.fromList([1, 0, 1, 0]),
      ]);

    await repo().save(bundle(), settings: const SessionSettings());

    final layer = SessionLayer.fromJson(firstLayer(manifest()));
    expect(layer.heardIdentity!.channels, 2);
    expect(layer.heardIdentity!.frames, 2);
    expect(layer.heardIdentity!.audioId, isNot(layer.identity!.audioId));
  });

  test('a long image is hashed without holding up the event loop', () async {
    final pcm = Float32List(4 << 20);
    pcm[pcm.length - 1] = 0.25;
    engine.seedTrack(0, pcm);
    var hashing = false;
    var turns = 0;
    final io = _ObservedIo((running) => hashing = running);
    final ticker = Timer.periodic(Duration.zero, (_) {
      if (hashing) turns++;
    });

    await SessionRepository(
      guards: GuardRegistry(),
      engine: engine,
      syncDirectory: (_) {},
      storageIo: io,
    ).save(bundle(), settings: const SessionSettings());
    ticker.cancel();

    // 16 MiB is 64 windows; other work ran between them.
    expect(turns, greaterThan(10));
    expect(firstLayer(manifest())['audioId'], idOf(pcm.buffer.asUint8List()));
  });

  test('a layer saved without an identity opens, and is unverified', () async {
    engine.seedTrack(0, Float32List.fromList([1, 2, 3, 4]));
    await repo().save(bundle(), settings: const SessionSettings());
    final json = manifest();
    firstLayer(json).removeWhere((key, _) => key != 'file');
    File('${bundle()}/session.json').writeAsStringSync(jsonEncode(json));

    final read = await repo().read(bundle());

    final layer = read.session.tracks.single.lanes.single.layers.single;
    expect('${bundle()}/${layer.file}', layerPath(bundle()));
    expect(layer.identity, isNull);
    expect(layer.heardIdentity, isNull);
    expect(read.laneStems[(0, 0)]!.single, [1, 2, 3, 4]);
  });

  group('SessionAudioIdentity', () {
    final json = {
      'audioId': 'sha256:${'0a' * 32}',
      'frames': 4,
      'sampleRate': 48000,
      'channels': 1,
      'encoding': 'f32',
    };

    test('round-trips', () {
      final identity = SessionAudioIdentity.tryParse(json)!;
      expect(identity.toJson(), json);
      expect(identity, SessionAudioIdentity.tryParse(json));
      expect(identity.hashCode, SessionAudioIdentity.tryParse(json).hashCode);
    });

    test('a malformed one reads as none, never as a failure', () {
      for (final (key, value) in <(String, Object?)>[
        ('audioId', 7),
        ('audioId', 'sha256:short'),
        ('audioId', '../${'0a' * 32}'),
        ('frames', 0),
        ('frames', 'four'),
        ('channels', 0),
        ('sampleRate', null),
        ('encoding', null),
      ]) {
        expect(
          SessionAudioIdentity.tryParse({...json, key: value}),
          isNull,
          reason: '$key: $value',
        );
      }
      expect(SessionAudioIdentity.tryParse(null), isNull);
    });
  });
}

/// The engine's own calls, saying when a digest starts and ends.
class _ObservedIo extends NativeStorageIo {
  new(this._onHashing);

  final void Function(bool running) _onHashing;

  @override
  Future<String> digestBytesInSteps(Uint8List bytes) async {
    _onHashing(true);
    try {
      return await super.digestBytesInSteps(bytes);
    } finally {
      _onHashing(false);
    }
  }
}
