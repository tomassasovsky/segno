import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:session_repository/session_repository.dart';
import 'package:session_repository/testing.dart';
import 'package:wav_codec/wav_codec.dart';

import 'helpers/bundle_files.dart';
import 'helpers/fake_session_engine.dart';

void main() {
  late Directory root;
  late Directory usb;
  late FakeSessionEngine engine;
  late GuardRegistry guards;
  late SessionRepository repo;

  /// Four samples, all different, that no other [seed] gives.
  Float32List pcm(int seed, [int frames = 4]) =>
      Float32List.fromList([for (var i = 0; i < frames; i++) seed + i / 16]);

  setUp(() {
    final temp = Directory.systemTemp.createTempSync('segno_audio_repair');
    addTearDown(() => temp.deleteSync(recursive: true));
    root = Directory('${temp.path}/sessions')..createSync();
    usb = Directory('${temp.path}/usb/Segno/Sessions')
      ..createSync(recursive: true);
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

  /// Saves track 1 with one layer and track 2 with an undo layer and a live
  /// one, both with heard images.
  Future<void> saved({String id = 's-a', String name = 'Evening'}) async {
    engine
      ..seedTrack(0, pcm(1))
      ..seedLayers(1, [pcm(2), pcm(3)], undoDepth: 1)
      ..seedHeard(1, 0, [pcm(20, 8), pcm(30, 8)]);
    await repo.save(bundle(id), settings: const SessionSettings(), name: name);
  }

  Map<String, dynamic> manifest([String id = 's-a']) =>
      jsonDecode(File('${bundle(id)}/session.json').readAsStringSync())
          as Map<String, dynamic>;

  /// The file of layer [layer] of track [track].
  File layerFile(int track, int layer, {bool heard = false}) {
    final tracks = (manifest()['tracks'] as List).cast<Map<String, dynamic>>();
    final lanes = tracks.firstWhere((t) => t['channel'] == track)['lanes'];
    final layers = ((lanes as List).first as Map)['layers'] as List;
    final name = (layers[layer] as Map)[heard ? 'heard' : 'file'] as String;
    return File('${bundle()}/$name');
  }

  Map<String, List<int>> filesOf(Directory dir) => {
    for (final f in dir.listSync(recursive: true))
      if (f is File) f.path.substring(dir.path.length): f.readAsBytesSync(),
  };

  Future<List<AudioToRepair>> refused() async {
    try {
      await repo.open(bundle());
    } on SessionAudioDamaged catch (error) {
      expect('$error', contains(error.recordings.first.files.first));
      return error.recordings;
    }
    fail('the session opened');
  }

  /// Puts [bytes] in the backup [name] on the drive as [file].
  File onDrive(String name, String file, List<int> bytes) =>
      File('${usb.path}/$name/$file')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(bytes);

  group('open', () {
    test('names every recording that is missing, those of Undo and heard '
        'images included, and touches nothing', () async {
      await saved();
      layerFile(1, 0).deleteSync();
      layerFile(1, 1).deleteSync();
      layerFile(1, 1, heard: true).deleteSync();
      final before = filesOf(root);

      final recordings = await refused();

      expect({for (final r in recordings) r.problem}, {AudioProblem.missing});
      expect(
        [for (final r in recordings) r.places.single],
        const [
          AudioPlace(channel: 1, lane: 0, layer: 0),
          AudioPlace(channel: 1, lane: 0, layer: 1),
          AudioPlace(channel: 1, lane: 0, layer: 1, heard: true),
        ],
      );
      expect(filesOf(root), before);
    });

    test('names one recording once, with every track that plays it', () async {
      engine
        ..seedTrack(0, pcm(1))
        ..seedTrack(1, pcm(1));
      await repo.save(bundle(), settings: const SessionSettings());
      layerFile(0, 0).deleteSync();

      expect((await refused()).single.places, const [
        AudioPlace(channel: 0, lane: 0, layer: 0),
        AudioPlace(channel: 1, lane: 0, layer: 0),
      ]);
    });

    test('names one recording once when two files should hold it, and a '
        'repair fills both', () async {
      engine
        ..seedTrack(0, pcm(1))
        ..seedTrack(1, pcm(1));
      await repo.save(bundle(), settings: const SessionSettings());
      final file = layerFile(0, 0);
      final manifestFile = File('${bundle()}/session.json');
      final name = 'audio/${file.uri.pathSegments.last}';
      // As a session saved by place names them.
      manifestFile.writeAsStringSync(
        manifestFile.readAsStringSync().replaceFirst(
          name,
          'track0_lane0_L0.wav',
        ),
      );
      onDrive('gig', 'audio/x.wav', file.readAsBytesSync());
      file.deleteSync();

      final recording = (await refused()).single;
      expect(recording.files, ['track0_lane0_L0.wav', name]);
      expect(recording.places, hasLength(2));

      final copies = await repo.findCopies(recording, backups: [usb.path]);
      await repo.repairAudio('s-a', {recording: copies.single});
      await repo.open(bundle());
    });

    for (final (what, damage) in <(String, void Function(File file))>[
      (
        'cut short',
        (file) => file.writeAsBytesSync(file.readAsBytesSync().sublist(0, 50)),
      ),
      (
        'of the right name and length with other samples',
        (file) => file.writeAsBytesSync(
          file.readAsBytesSync()..[WavCodec.headerBytes + 2] ^= 1,
        ),
      ),
      (
        'at another rate',
        (file) => file.writeAsBytesSync(file.readAsBytesSync()..[24] ^= 1),
      ),
      (
        'that is no file',
        (file) {
          file.deleteSync();
          Directory(file.path).createSync();
        },
      ),
    ]) {
      test('takes a file $what for damaged, or missing', () async {
        await saved();
        damage(layerFile(0, 0));

        final recording = (await refused()).single;

        expect(
          recording.problem,
          what == 'that is no file'
              ? AudioProblem.missing
              : AudioProblem.damaged,
        );
        expect(recording.places.single.channel, 0);
      });
    }

    test('says a missing recording has no identity when the session was '
        'saved before they were', () async {
      await saved();
      dropIdentities(bundle());
      await repo.open(bundle());
      layerFile(0, 0).deleteSync();

      final recording = (await refused()).single;

      expect(recording.identity, isNull);
      expect(await repo.findCopies(recording), isEmpty);
    });
  });

  group('findCopies', () {
    test('finds a copy in another session by its name', () async {
      await saved();
      await repo.duplicateSession('s-a', 'Evening copy');
      layerFile(0, 0).deleteSync();

      final copy = (await repo.findCopies((await refused()).single)).single;

      expect(copy.sessionName, 'Evening copy');
      expect(copy.onDrive, isFalse);
    });

    test('finds a renamed copy on a drive by its content', () async {
      await saved();
      final file = layerFile(0, 0);
      onDrive('gig', 'track0_lane0_L0.wav', file.readAsBytesSync());
      onDrive(
        'gig',
        'session.json',
        utf8.encode(jsonEncode({...manifest(), 'name': 'Gig'})),
      );
      file.deleteSync();

      final copies = await repo.findCopies(
        (await refused()).single,
        backups: [usb.path],
      );

      expect(copies, [
        AudioCopy(
          path: '${usb.path}/gig/track0_lane0_L0.wav',
          sessionName: 'Gig',
          onDrive: true,
        ),
      ]);
    });

    test('offers no file that only shares the name, the length or the '
        'samples', () async {
      await saved();
      final file = layerFile(0, 0);
      final good = file.readAsBytesSync();
      final name = file.uri.pathSegments.last;
      onDrive('a', 'audio/$name', [...good]..[WavCodec.headerBytes] ^= 1);
      onDrive(
        'b',
        'audio/$name',
        WavCodec.encodeFloat32(samples: pcm(1), sampleRate: 44100, channels: 1),
      );
      file.deleteSync();

      expect(
        await repo.findCopies((await refused()).single, backups: [usb.path]),
        isEmpty,
      );
    });

    test('finds one a save that never finished holds, and no drive is no '
        'copy', () async {
      await saved();
      final file = layerFile(0, 0);
      File('${bundle('s-b')}/audio/x.wav')
        ..createSync(recursive: true)
        ..writeAsBytesSync(file.readAsBytesSync());
      file.deleteSync();

      final copies = await repo.findCopies(
        (await refused()).single,
        backups: ['${usb.path}/gone'],
      );

      expect(copies.single.sessionName, isNull);
    });
  });

  group('repairAudio', () {
    test('puts each copy in place, leaves the manifest as it was, and the '
        'session opens whole', () async {
      await saved();
      await repo.duplicateSession('s-a', 'Evening copy');
      final whole = await repo.read(bundle());
      final before = File('${bundle()}/session.json').readAsBytesSync();
      layerFile(1, 0).deleteSync();
      layerFile(1, 1, heard: true).deleteSync();
      final recordings = await refused();

      await repo.repairAudio('s-a', {
        for (final r in recordings) r: (await repo.findCopies(r)).first,
      });

      expect(File('${bundle()}/session.json').readAsBytesSync(), before);
      final read = await repo.read(bundle());
      expect(await stemsOf(read.laneStems), await stemsOf(whole.laneStems));
      expect(await stemsOf(read.heardStems), await stemsOf(whole.heardStems));
      expect(filesOf(root).keys.where((f) => f.endsWith('.part')), isEmpty);
    });

    test('keeps a damaged file beside the good one, each time', () async {
      await saved();
      await repo.duplicateSession('s-a', 'Evening copy');
      final file = layerFile(0, 0);
      final bad = file.readAsBytesSync()..[WavCodec.headerBytes] ^= 1;
      for (final aside in ['damaged', 'damaged-2']) {
        file.writeAsBytesSync(bad);
        final recording = (await refused()).single;
        await repo.repairAudio('s-a', {
          recording: (await repo.findCopies(recording)).first,
        });
        final kept = '${bundle()}/${file.uri.pathSegments.last}.$aside';
        expect(File(kept).readAsBytesSync(), bad);
      }
      // The next save keeps it too.
      final kept = '${bundle()}/${file.uri.pathSegments.last}.damaged';
      await repo.open(bundle());
      await repo.save(
        bundle(),
        settings: const SessionSettings(),
        name: 'Evening',
      );
      expect(File(kept).readAsBytesSync(), bad);
    });

    for (final (what, change) in <(String, void Function(File copy))>[
      ('left with its drive', (_) => usb.deleteSync(recursive: true)),
      (
        'changed since it was chosen',
        (copy) => copy.writeAsBytesSync(
          copy.readAsBytesSync()..[WavCodec.headerBytes] ^= 1,
        ),
      ),
    ]) {
      test('changes nothing when a copy $what', () async {
        await saved();
        await repo.duplicateSession('s-a', 'Evening copy');
        final first = layerFile(0, 0);
        final second = layerFile(1, 0);
        final copy = onDrive('gig', 'audio/x.wav', second.readAsBytesSync());
        first.writeAsBytesSync([1, 2, 3]);
        second.deleteSync();
        final recordings = await refused();
        final before = filesOf(Directory(bundle()));
        final chosen = {
          recordings.first: (await repo.findCopies(recordings.first)).first,
          recordings.last: AudioCopy(
            path: copy.path,
            sessionName: null,
            onDrive: true,
          ),
        };
        change(copy);

        await expectLater(
          repo.repairAudio('s-a', chosen),
          throwsA(
            isA<SessionCopyLost>()
                .having((e) => e.recording, 'recording', recordings.last)
                .having((e) => '$e', 'text', contains('is gone')),
          ),
        );

        expect(filesOf(Directory(bundle())), before);
      });
    }

    test('puts everything back when a rename fails, and a retry sets no good '
        'copy aside', () async {
      addTearDown(() => SessionRepository.debugOnRepairRename = null);
      await saved();
      await repo.duplicateSession('s-a', 'Evening copy');
      layerFile(0, 0).writeAsBytesSync([1, 2, 3]);
      layerFile(1, 0).writeAsBytesSync([4, 5, 6]);
      final before = filesOf(Directory(bundle()));
      final chosen = {
        for (final r in await refused()) r: (await repo.findCopies(r)).first,
      };
      var renames = 0;
      SessionRepository.debugOnRepairRename = (_) {
        if (++renames == 4) throw const FileSystemException('I/O error');
      };
      await expectLater(
        repo.repairAudio('s-a', chosen),
        throwsA(isA<FileSystemException>()),
      );
      expect(renames, 4);
      expect(filesOf(Directory(bundle())), before);

      SessionRepository.debugOnRepairRename = null;
      await repo.repairAudio('s-a', chosen);
      final after = filesOf(Directory(bundle()));
      await repo.repairAudio('s-a', chosen);
      expect(filesOf(Directory(bundle())), after);
    });

    test('never touches a file outside the session', () async {
      await saved();
      await repo.duplicateSession('s-a', 'Evening copy');
      final file = layerFile(0, 0);
      final manifestFile = File('${bundle()}/session.json');
      manifestFile.writeAsStringSync(
        manifestFile.readAsStringSync().replaceFirst(
          'audio/${file.uri.pathSegments.last}',
          '../victim.wav',
        ),
      );
      File('${root.path}/victim.wav').writeAsBytesSync([1]);
      final before = filesOf(root);
      final recording = (await refused()).single;
      final copy = (await repo.findCopies(recording)).first;

      await expectLater(
        repo.repairAudio('s-a', {recording: copy}),
        throwsStateError,
      );
      expect(filesOf(root), before);
    });

    test('a damaged file set aside is not duplicated or backed up', () async {
      await saved();
      await repo.duplicateSession('s-a', 'Evening copy');
      layerFile(0, 0).writeAsBytesSync([1, 2, 3]);
      final recording = (await refused()).single;
      await repo.repairAudio('s-a', {
        recording: (await repo.findCopies(recording)).first,
      });
      final copy = await repo.duplicateSession('s-a', 'Third');
      bool aside(String file) => file.contains('.damaged');
      expect(filesOf(Directory(bundle())).keys.where(aside), hasLength(1));
      expect(filesOf(Directory(bundle(copy))).keys.where(aside), isEmpty);
      expect((await repo.bundleFiles('s-a')).where(aside), isEmpty);
    });

    test('begins no copy from a drive being ejected', () async {
      await saved();
      final file = layerFile(0, 0);
      onDrive('gig', 'audio/x.wav', file.readAsBytesSync());
      file.deleteSync();
      final recording = (await refused()).single;
      final copy = (await repo.findCopies(
        recording,
        backups: [usb.path],
      )).single;
      expect(
        await repo.findCopies(
          recording,
          backups: [usb.path],
          stopped: () => true,
        ),
        isEmpty,
      );
      await expectLater(
        repo.repairAudio('s-a', {recording: copy}, stopped: (_) => true),
        throwsA(isA<SessionCopyLost>()),
      );
    });

    test('is refused during a shutdown, and changes nothing', () async {
      await saved();
      await repo.duplicateSession('s-a', 'Evening copy');
      layerFile(0, 0).deleteSync();
      final recording = (await refused()).single;
      final copy = (await repo.findCopies(recording)).first;
      final before = filesOf(root);
      guards.enter(
        GuardKind.restart,
        const GuardScope.internal(),
        purpose: 'power off',
      );

      await expectLater(
        repo.repairAudio('s-a', {recording: copy}),
        throwsA(isA<GuardRefused>()),
      );
      expect(filesOf(root), before);
    });
  });
}
