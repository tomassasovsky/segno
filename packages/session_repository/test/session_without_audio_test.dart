import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:session_repository/session_repository.dart';
import 'package:session_repository/src/session_without_audio.dart';
import 'package:wav_codec/wav_codec.dart';

import 'helpers/bundle_files.dart';
import 'helpers/fake_session_engine.dart';

const _layer = HistoryEntry(HistoryKind.layer);

/// A track whose lane `l` holds the images `l<l>i0`, `l<l>i1`...
SessionTrack _track(TrackHistory history, {int lanes = 1}) => SessionTrack(
  channel: 0,
  multiple: 1,
  lengthFrames: 4,
  fadeAmount: 1,
  reversed: false,
  lanes: [
    for (var lane = 0; lane < lanes; lane++)
      SessionLane(
        lane: lane,
        volume: 1,
        muted: false,
        outputMask: 3,
        inputChannel: lane,
        history: history,
        layers: [
          for (var image = 0; image < history.imageCount; image++)
            SessionLayer(file: 'l${lane}i$image', heard: 'l${lane}h$image'),
        ],
      ),
  ],
);

void main() {
  group('TrackWithoutAudio', () {
    for (final (what, track, lost, expected)
        in <
          (
            String,
            SessionTrack,
            Set<String>,
            ({
              int first,
              int live,
              int undo,
              int redo,
              Set<int> silent,
              bool less,
            })?,
          )
        >[
          (
            'a lost heard image changes nothing here',
            _track(const TrackHistory([_layer], undoCount: 1)),
            {'l0h1'},
            (first: 0, live: 1, undo: 1, redo: 0, silent: {}, less: false),
          ),
          (
            'the only image lost is an empty track',
            _track(TrackHistory.none),
            {'l0i0'},
            null,
          ),
          (
            'every image lost is an empty track',
            _track(const TrackHistory([_layer], undoCount: 1)),
            {'l0i0', 'l0i1'},
            null,
          ),
          (
            'the live image lost goes back to the newest whole one',
            _track(const TrackHistory([_layer, _layer, _layer], undoCount: 2)),
            {'l0i2'},
            (first: 0, live: 1, undo: 1, redo: 0, silent: {}, less: true),
          ),
          (
            'only a Redo image left is an empty track',
            _track(const TrackHistory([_layer], undoCount: 0)),
            {'l0i0'},
            null,
          ),
          (
            'an Undo image lost ends Undo above it',
            _track(const TrackHistory([_layer, _layer, _layer], undoCount: 3)),
            {'l0i1'},
            (first: 2, live: 3, undo: 1, redo: 0, silent: {}, less: false),
          ),
          (
            'a Redo image lost ends Redo before it',
            _track(const TrackHistory([_layer, _layer, _layer], undoCount: 0)),
            {'l0i2'},
            (first: 0, live: 0, undo: 0, redo: 1, silent: {}, less: false),
          ),
          (
            'it never goes back over a length edit',
            _track(
              const TrackHistory([
                _layer,
                HistoryEntry(HistoryKind.length),
              ], undoCount: 2),
            ),
            {'l0i2'},
            null,
          ),
          (
            'it never goes back over a Peel',
            _track(
              const TrackHistory([
                _layer,
                HistoryEntry(HistoryKind.peel),
              ], undoCount: 2),
            ),
            {'l0i2'},
            null,
          ),
          (
            'a Redo Peel holds no image',
            _track(
              const TrackHistory([
                _layer,
                HistoryEntry(HistoryKind.peel),
              ], undoCount: 1),
            ),
            {'l0h0'},
            (first: 0, live: 1, undo: 1, redo: 1, silent: {}, less: false),
          ),
          (
            'a Redo Peel goes with the layer it takes',
            _track(
              const TrackHistory([
                _layer,
                HistoryEntry(HistoryKind.peel),
              ], undoCount: 1),
            ),
            {'l0i0'},
            (first: 1, live: 1, undo: 0, redo: 0, silent: {}, less: false),
          ),
          (
            'a lane lost for good is silent, and the other keeps its steps',
            _track(const TrackHistory([_layer], undoCount: 1), lanes: 2),
            {'l0i0', 'l0i1'},
            (first: 0, live: 1, undo: 1, redo: 0, silent: {0}, less: true),
          ),
          (
            'both lanes go back together, never to two different passes',
            _track(const TrackHistory([_layer], undoCount: 1), lanes: 2),
            {'l0i1'},
            (first: 0, live: 0, undo: 0, redo: 0, silent: {}, less: true),
          ),
          (
            'no pass has more lanes than the live one, so it stays',
            _track(const TrackHistory([_layer], undoCount: 1), lanes: 2),
            {'l0i1', 'l1i0'},
            (first: 1, live: 1, undo: 0, redo: 0, silent: {0}, less: true),
          ),
        ]) {
      test(what, () {
        final left = TrackWithoutAudio.of(track, lost);
        if (expected == null) {
          expect(left, isNull);
          return;
        }
        expect(left!.first, expected.first);
        expect(left.live, expected.live);
        expect(left.history.undoCount, expected.undo);
        expect(left.history.redoCount, expected.redo);
        expect(left.silent, expected.silent);
        expect(left.playsLess, expected.less);
      });
    }
  });

  group('copyWithoutAudio', () {
    late Directory root;
    late Directory usb;
    late FakeSessionEngine engine;
    late GuardRegistry guards;
    late SessionRepository repo;

    Float32List pcm(int seed, [int frames = 4]) =>
        Float32List.fromList([for (var i = 0; i < frames; i++) seed + i / 16]);

    setUp(() {
      final temp = Directory.systemTemp.createTempSync('segno_without_audio');
      addTearDown(() => temp.deleteSync(recursive: true));
      addTearDown(() => SessionRepository.debugOnDuplicateWrite = null);
      root = Directory('${temp.path}/sessions')..createSync();
      usb = Directory('${temp.path}/usb')..createSync();
      engine = FakeSessionEngine();
      guards = GuardRegistry();
      repo = SessionRepository(
        guards: guards,
        engine: engine,
        sessionsRoot: () async => root.path,
        syncDirectory: (_) {},
      );
    });

    String bundle([String id = 's-a']) => '${root.path}/$id';

    /// Track 1 has two lanes; track 2 an undo layer and a live one with heard
    /// images, its own mix and the crown.
    Future<void> saved() async {
      engine
        ..seedTrack(0, pcm(1))
        ..seedLane(0, 1, pcm(5), volume: 0.5)
        ..seedLayers(1, [pcm(2), pcm(3)], undoDepth: 1)
        ..seedHeard(1, 0, [pcm(20, 8), pcm(30, 8)]);
      await repo.save(
        bundle(),
        settings: const SessionSettings(
          primaryTrack: 1,
          trackLevels: {1: 0.25},
          trackPans: {1: -0.5},
        ),
        name: 'Evening',
      );
    }

    File file(int track, int layer, {int lane = 0, bool heard = false}) => File(
      layerPath(
        bundle(),
        track: track,
        lane: lane,
        layer: layer,
        heard: heard,
      )!,
    );

    Map<String, List<int>> filesOf(Directory dir) => {
      for (final f in dir.listSync(recursive: true))
        if (f is File) f.path.substring(dir.path.length): f.readAsBytesSync(),
    };
    Map<String, List<int>> original() => filesOf(Directory(bundle()));

    Future<List<AudioToRepair>> refused() async {
      try {
        await repo.open(bundle());
      } on SessionAudioDamaged catch (error) {
        return error.recordings;
      }
      fail('the session opened');
    }

    test('a lost track is empty in a new session and keeps its settings; the '
        'original is as it was, later saves included', () async {
      await saved();
      file(1, 0).deleteSync();
      final bad = file(1, 1)..writeAsBytesSync([1, 2, 3]);
      final before = original();
      final recordings = await refused();

      expect(
        await repo.withoutAudio('s-a', recordings),
        const SessionWithoutAudio(empty: [1], less: []),
      );
      final (:id, conversion: _) = await repo.copyWithoutAudio(
        's-a',
        recordings: recordings,
      );

      expect(id, isNot('s-a'));
      expect(original(), before);
      expect(bad.readAsBytesSync(), [1, 2, 3]);
      final data = (await repo.open(bundle(id))).bundle;
      final session = data.session;
      expect(session.name, 'Evening (2)');
      expect(session.tracks.single.channel, 0);
      expect(session.primaryTrack, -1);
      expect(session.trackLevels, {1: 0.25});
      expect(session.trackPans, {1: -0.5});
      expect(session.laneInputs[(1, 0)], 0);
      expect(session.laneOutputs[(1, 0)], 3);
      expect(session.laneCounts[1], 1);
      expect(audioFiles(bundle(id)), hasLength(2));
      expect(root.listSync(), hasLength(2));

      engine.seedTrack(2, pcm(9));
      await repo.save(
        bundle(id),
        settings: const SessionSettings(),
        name: 'Evening (2)',
      );
      await repo.deleteSession(id);
      expect(original(), before);
    });

    test('a lost heard image plays the clean take', () async {
      await saved();
      file(1, 1, heard: true).deleteSync();
      final recordings = await refused();

      expect(
        await repo.withoutAudio('s-a', recordings),
        const SessionWithoutAudio(empty: [], less: []),
      );
      final (:id, conversion: _) = await repo.copyWithoutAudio(
        's-a',
        recordings: recordings,
      );

      final layers = (await repo.open(bundle(id)))
          .bundle
          .session
          .tracks
          .last
          .lanes
          .single
          .layers;
      expect(layers.first.heard, isNotNull);
      expect(layers.last.heard, isNull);
      expect(
        File(layerPath(bundle(id), track: 1, layer: 1)!).readAsBytesSync(),
        file(1, 1).readAsBytesSync(),
      );
    });

    for (final identities in [true, false]) {
      test('a lost lane is silent beside the other, as long as it, '
          '${identities ? 'with' : 'without'} identities', () async {
        await saved();
        if (!identities) dropIdentities(bundle());
        file(0, 0).deleteSync();
        final recordings = await refused();

        expect(
          await repo.withoutAudio('s-a', recordings),
          const SessionWithoutAudio(empty: [], less: [0]),
        );
        final (:id, conversion: _) = await repo.copyWithoutAudio(
          's-a',
          recordings: recordings,
        );

        final lanes = (await repo.open(bundle(id)))
            .bundle
            .session
            .tracks
            .first
            .lanes;
        expect(lanes.map((l) => l.volume), [1, 0.5]);
        List<double> samples(int lane) => WavCodec.decodeFloat32(
          File(layerPath(bundle(id), lane: lane)!).readAsBytesSync(),
        ).samples;
        expect(samples(0), [0, 0, 0, 0]);
        expect(samples(1), pcm(5));
      });
    }

    test('takes the copies there are, and leaves the rest', () async {
      await saved();
      final copy = File('${usb.path}/x.wav')
        ..writeAsBytesSync(file(1, 1).readAsBytesSync());
      file(0, 0).deleteSync();
      file(1, 1).deleteSync();
      final before = original();
      final recordings = await refused();
      final found = AudioCopy(
        path: copy.path,
        sessionName: null,
        onDrive: true,
      );

      Future<SessionCopy> make({bool stopped = false}) => repo.copyWithoutAudio(
        's-a',
        recordings: recordings,
        copies: {recordings.last: found},
        stopped: (_) => stopped,
      );
      final id = (await make()).id;
      final session = (await repo.open(bundle(id))).bundle.session;
      expect(session.tracks.last.lanes.single.layers, hasLength(2));
      await repo.deleteSession(id);

      // Its drive is being ejected, or it changed since it was chosen.
      final lost = throwsA(
        isA<SessionCopyLost>().having(
          (e) => e.recording,
          'it',
          recordings.last,
        ),
      );
      await expectLater(make(stopped: true), lost);
      copy.writeAsBytesSync(copy.readAsBytesSync()..last ^= 1);
      await expectLater(make(), lost);
      copy.deleteSync();
      await expectLater(make(), lost);
      expect(original(), before);
      expect(root.listSync(), hasLength(1));
    });

    test(
      'a failure at any file leaves the original and nothing else',
      () async {
        await saved();
        file(0, 0).deleteSync();
        final before = original();
        final recordings = await refused();
        var writes = 0;
        SessionRepository.debugOnDuplicateWrite = (_) => writes++;
        await repo.deleteSession(
          (await repo.copyWithoutAudio('s-a', recordings: recordings)).id,
        );
        final total = writes;
        expect(total, greaterThan(4));

        for (var cut = 1; cut <= total; cut++) {
          writes = 0;
          SessionRepository.debugOnDuplicateWrite = (_) {
            if (++writes == cut) throw const FileSystemException('disk full');
          };
          await expectLater(
            repo.copyWithoutAudio('s-a', recordings: recordings),
            throwsA(isA<FileSystemException>()),
          );
          expect(original(), before);
          expect(root.listSync(), hasLength(1), reason: 'cut at $cut');
        }
      },
    );

    test(
      'a power cut part way leaves only the original in the catalog',
      () async {
        await saved();
        file(0, 0).deleteSync();
        final before = original();
        final recordings = await refused();
        final cut = <String, List<int>>{};
        SessionRepository.debugOnDuplicateWrite = (_) {
          if (cut.isEmpty) cut.addAll(filesOf(root));
        };
        await repo.deleteSession(
          (await repo.copyWithoutAudio('s-a', recordings: recordings)).id,
        );
        for (final MapEntry(key: name, value: bytes) in cut.entries) {
          File('${root.path}$name')
            ..parent.createSync(recursive: true)
            ..writeAsBytesSync(bytes);
        }
        expect(root.listSync(), hasLength(2));

        final next = SessionRepository(
          guards: GuardRegistry(),
          engine: engine,
          sessionsRoot: () async => root.path,
          syncDirectory: (_) {},
        );
        expect((await next.listSessions()).single.name, 'Evening');
        expect(root.listSync(), hasLength(1));
        expect(original(), before);
      },
    );

    test('converts a session of an older schema, and says so', () async {
      await saved();
      final manifest = File('${bundle()}/session.json');
      final json = jsonDecode(manifest.readAsStringSync()) as Map
        ..['version'] = Session.formatVersion - 1;
      manifest.writeAsStringSync(jsonEncode(json));
      file(0, 0).deleteSync();
      final before = original();
      final recordings = await refused();

      final (:id, :conversion) = await repo.copyWithoutAudio(
        's-a',
        recordings: recordings,
      );

      expect(conversion?.fromVersion, Session.formatVersion - 1);
      expect((await repo.open(bundle(id))).conversion, isNull);
      expect(original(), before);
    });

    test('a recording with a name of its own takes one a save '
        'replaces', () async {
      await saved();
      dropIdentities(bundle());
      final manifest = File('${bundle()}/session.json');
      final name = file(1, 1).uri.pathSegments.last;
      file(1, 1).renameSync('${bundle()}/track2.wav');
      manifest.writeAsStringSync(
        manifest.readAsStringSync().replaceAll('audio/$name', 'track2.wav'),
      );
      file(0, 0).deleteSync();
      final before = original();
      final recordings = await refused();

      final (:id, conversion: _) = await repo.copyWithoutAudio(
        's-a',
        recordings: recordings,
      );

      final copied = File(layerPath(bundle(id), track: 1, layer: 1)!);
      expect(copied.uri.pathSegments.last, 'track1_lane0_L1.wav');
      expect(copied.readAsBytesSync(), file(1, 1).readAsBytesSync());
      await repo.open(bundle(id));
      await repo.save(
        bundle(id),
        settings: const SessionSettings(),
        name: 'Evening (2)',
      );
      expect(copied.existsSync(), isFalse);
      expect(original(), before);
    });

    test('offers nothing when no track is left, and makes nothing', () async {
      engine.seedTrack(0, pcm(1));
      await repo.save(bundle(), settings: const SessionSettings());
      file(0, 0).deleteSync();
      final recordings = await refused();

      expect(await repo.withoutAudio('s-a', recordings), isNull);
      await expectLater(
        repo.copyWithoutAudio('s-a', recordings: recordings),
        throwsStateError,
      );
      expect(root.listSync(), hasLength(1));
    });

    test('copies no file from outside the session', () async {
      await saved();
      file(0, 0).deleteSync();
      final manifest = File('${bundle()}/session.json');
      final name = file(0, 0, lane: 1).uri.pathSegments.last;
      File('${root.path}/victim.wav')
          .writeAsBytesSync(file(0, 0, lane: 1).readAsBytesSync());
      manifest.writeAsStringSync(
        manifest.readAsStringSync().replaceFirst(
          'audio/$name',
          '../victim.wav',
        ),
      );
      final recordings = await refused();
      await expectLater(
        repo.copyWithoutAudio('s-a', recordings: recordings),
        throwsStateError,
      );
      expect(root.listSync(), hasLength(2));
    });

    test('is refused during a shutdown', () async {
      await saved();
      file(0, 0).deleteSync();
      final recordings = await refused();
      guards.enter(
        GuardKind.restart,
        const GuardScope.internal(),
        purpose: 'power off',
      );
      await expectLater(
        repo.copyWithoutAudio('s-a', recordings: recordings),
        throwsA(isA<GuardRefused>()),
      );
      expect(root.listSync(), hasLength(1));
      expect(
        jsonDecode(File('${bundle()}/session.json').readAsStringSync()),
        isMap,
      );
    });
  });
}
