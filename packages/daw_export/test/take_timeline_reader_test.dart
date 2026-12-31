import 'dart:io';

import 'package:daw_export/daw_export.dart';
import 'package:test/test.dart';

import 'helpers/take_log.dart';

/// A loop's start, played frames and whole length.
List<(int, int, int)> spans(TakeTimeline take) => [
  for (final l in take.loops) (l.start, l.length, l.fullLength),
];

void main() {
  group(TakeTimelineReader, () {
    late Directory dir;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('take_timeline');
    });

    tearDown(() {
      dir.deleteSync(recursive: true);
    });

    TakeTimeline read() => TakeTimelineReader.read(dir.path)!;

    group('manifest', () {
      test('gives no timeline when there is none', () {
        expect(TakeTimelineReader.read(dir.path), isNull);
      });

      test('gives no timeline when it is not a JSON object', () {
        final file = File('${dir.path}/performance.json')
          ..writeAsStringSync('{"sample_rate":');
        expect(TakeTimelineReader.read(dir.path), isNull);
        file.writeAsStringSync('[]');
        expect(TakeTimelineReader.read(dir.path), isNull);
      });

      test('gives no timeline for a take without audio', () {
        TakeLog.writeManifest(dir.path, frames: 0);
        expect(TakeTimelineReader.read(dir.path), isNull);
      });
    });

    // The frames below follow logs the engine wrote: a take's own lock is
    // logged as it ends, and the beat a frame later.
    group('loops', () {
      test('starts the first where the take that defines it ends', () {
        TakeLog.writeManifest(dir.path, frames: 400000);
        TakeLog.write(dir.path, [
          TakeLog.armed(),
          TakeLog.tempo(0, position: 512),
          TakeLog.locked(100000, 96000),
          TakeLog.recordEnd(100000, 0),
          TakeLog.tempo(100001, position: 1),
          TakeLog.tempo(196000),
          TakeLog.tempo(292000),
          TakeLog.tempo(388000),
        ]);

        final take = read();
        expect(take.sampleRate, 48000);
        expect(take.frames, 400000);
        expect(take.logVersion, 30);
        expect(take.noLoops, isNull);
        expect(spans(take), [
          (100000, 96000, 96000),
          (196000, 96000, 96000),
          (292000, 96000, 96000),
          (388000, 12000, 96000),
        ]);
        expect(take.loops.first.num, 4);
        expect(take.loops.first.den, 4);
        expect(take.loops.first.bpm, closeTo(120, 1e-4));
        expect(take.loops.map((l) => l.bars), everyElement(1));
      });

      test('starts at the first top for a take armed inside a loop', () {
        TakeLog.writeManifest(dir.path, frames: 200000);
        TakeLog.write(dir.path, [
          TakeLog.armed(position: 40000, length: 96000),
          TakeLog.tempo(0, position: 40000),
          TakeLog.tempo(56000),
          TakeLog.tempo(152000),
        ]);

        expect(spans(read()), [(56000, 96000, 96000), (152000, 48000, 96000)]);
      });

      test('ends at a stop and starts again with the next Play', () {
        TakeLog.writeManifest(dir.path, frames: 400000);
        TakeLog.write(dir.path, [
          TakeLog.armed(length: 96000),
          TakeLog.tempo(0),
          TakeLog.held(30000, 30000),
          TakeLog.locked(200000, 96000),
          TakeLog.tempo(200001, position: 1),
          TakeLog.tempo(296000),
        ]);

        expect(spans(read()), [
          (0, 30000, 96000),
          (200000, 96000, 96000),
          (296000, 96000, 96000),
        ]);
      });

      test('has none for a stop on the top itself', () {
        TakeLog.writeManifest(dir.path, frames: 200000);
        TakeLog.write(dir.path, [
          TakeLog.armed(length: 96000),
          TakeLog.tempo(0),
          TakeLog.tempo(96000),
          TakeLog.held(96000, 0),
          // The beat runs on through the hold, at the tempo's own rate.
          TakeLog.tempo(96001, position: 1, bpm: 119),
        ]);

        expect(spans(read()), [(0, 96000, 96000)]);
      });

      test('ends by its own length when no top follows', () {
        TakeLog.writeManifest(dir.path, frames: 400000);
        TakeLog.write(dir.path, [
          TakeLog.armed(length: 96000),
          TakeLog.tempo(0),
          TakeLog.clear(50000, 0),
          TakeLog.locked(300000, 48000),
          TakeLog.recordEnd(300000, 0),
          TakeLog.tempo(300001, position: 1),
        ]);

        expect(spans(read()), [(0, 96000, 96000), (300000, 48000, 48000)]);
      });

      test('runs the one a tempo change catches to its new end', () {
        TakeLog.writeManifest(dir.path, frames: 400000);
        TakeLog.write(dir.path, [
          TakeLog.armed(length: 96000),
          TakeLog.tempo(0),
          TakeLog.retime(48000, bpm: 90, length: 128000, position: 64000),
          TakeLog.tempo(48000, position: 64000, bpm: 90),
          TakeLog.tempo(112000, bpm: 90),
          TakeLog.tempo(240000, bpm: 90),
        ]);

        final take = read();
        expect(spans(take), [
          (0, 112000, 96000),
          (112000, 128000, 128000),
          (240000, 128000, 128000),
        ]);
        expect(take.loops.map((l) => l.bpm!.round()), [120, 90, 90]);
        expect(take.loops.map((l) => l.bars), everyElement(1));
      });

      test('keeps one start for a tempo change right after the top', () {
        TakeLog.writeManifest(dir.path, frames: 100000);
        TakeLog.write(dir.path, [
          TakeLog.armed(length: 96000),
          TakeLog.tempo(0),
          TakeLog.retime(1, bpm: 90, length: 128000, position: 1),
          TakeLog.tempo(1, position: 1, bpm: 90),
        ]);

        expect(spans(read()), [(0, 100000, 96000)]);
      });

      test('follows a length edit, and a clock that slipped', () {
        TakeLog.writeManifest(dir.path, frames: 300000);
        TakeLog.write(dir.path, [
          TakeLog.armed(length: 192000),
          TakeLog.tempo(0),
          // First half: two bars become one, the playhead kept.
          TakeLog.locked(120000, 96000, position: 24000),
          TakeLog.tempo(192000),
          TakeLog.slip(192040, position: 80, length: 96000),
          TakeLog.tempo(192041, position: 81),
          TakeLog.held(290000, 0),
        ]);

        expect(spans(read()), [(0, 192000, 192000), (192000, 95960, 96000)]);
      });

      test('puts the top of a take closed late before its lock', () {
        TakeLog.writeManifest(dir.path, frames: 200000);
        TakeLog.write(dir.path, [
          TakeLog.armed(),
          TakeLog.locked(100000, 96000, position: 3000),
          TakeLog.recordEnd(100000, 0),
          TakeLog.tempo(100001, position: 3001),
          TakeLog.tempo(193000),
        ]);

        expect(spans(read()), [(97000, 96000, 96000), (193000, 7000, 96000)]);
      });

      test('stays one base loop long under a track of two', () {
        TakeLog.writeManifest(
          dir.path,
          frames: 384000,
          armTracks: [TakeLog.track(0, 'playing'), TakeLog.track(1, 'empty')],
          disarmTracks: [
            TakeLog.track(0, 'playing'),
            {...TakeLog.track(1, 'playing'), 'multiple': 2},
          ],
        );
        TakeLog.write(dir.path, [
          TakeLog.armed(length: 96000),
          TakeLog.tempo(0),
          TakeLog.tempo(96000),
          TakeLog.recordEnd(192000, 1),
          TakeLog.tempo(192000),
          TakeLog.tempo(288000),
        ]);

        final take = read();
        expect(spans(take), [
          (0, 96000, 96000),
          (96000, 96000, 96000),
          (192000, 96000, 96000),
          (288000, 96000, 96000),
        ]);
        expect(take.tracks[1].playing, [(from: 192000, to: 384000)]);
      });

      test('counts bars in the signature, whatever its beat', () {
        TakeLog.writeManifest(dir.path, frames: 288000);
        TakeLog.write(dir.path, [
          TakeLog.armed(length: 288000),
          TakeLog.tempo(0, num: 6, den: 8),
        ]);

        final loop = read().loops.single;
        expect((loop.num, loop.den, loop.bars), (6, 8, 2));
        expect(loop.bpm, closeTo(120, 1e-4));
      });

      test('has no bars when it is not a whole number of them', () {
        TakeLog.writeManifest(dir.path, frames: 70000);
        TakeLog.write(dir.path, [
          TakeLog.armed(length: 70123),
          TakeLog.tempo(0),
        ]);

        final loop = read().loops.single;
        expect(loop.bpm, closeTo(120, 1e-4));
        expect(loop.bars, isNull);
      });

      test('has no tempo when only the beat of an unset one runs', () {
        final entries = [TakeLog.armed(length: 96000), TakeLog.tempo(0)];
        TakeLog.write(dir.path, entries);
        TakeLog.writeManifest(dir.path, frames: 96000, armTempo: 0);
        expect(read().loops.single.bpm, isNull);
        expect(read().loops.single.bars, isNull);

        TakeLog.writeManifest(
          dir.path,
          frames: 96000,
          armTempo: 0,
          disarmTempo: 120,
        );
        expect(read().loops.single.bpm, closeTo(120, 1e-4));
        expect(read().loops.single.bars, 1);
      });

      test('takes a tempo the loop gave without a snapshot of it', () {
        // A crash leaves no disarm snapshot.
        TakeLog.writeManifest(dir.path, frames: 100000, armTempo: 0);
        TakeLog.write(dir.path, [
          TakeLog.armed(),
          TakeLog.locked(1000, 100000),
          TakeLog.recordEnd(1000, 0),
          TakeLog.tempo(1001, position: 1, bpm: 115.2),
        ]);

        expect(read().loops.single.bpm, closeTo(115.2, 1e-4));
        expect(read().loops.single.bars, 1);
      });
    });

    group('noLoops', () {
      void expectNone(NoLoopsReason reason) {
        expect(read().loops, isEmpty);
        expect(read().noLoops, reason);
      }

      final looped = [TakeLog.armed(length: 96000), TakeLog.tempo(0)];

      test('says the log is missing', () {
        TakeLog.writeManifest(dir.path, frames: 96000);
        expectNone(NoLoopsReason.noLog);
        expect(read().logVersion, isNull);
      });

      test('says the log is from before the beat was in it', () {
        TakeLog.writeManifest(dir.path, frames: 96000);
        TakeLog.write(dir.path, looped, version: 13);
        expectNone(NoLoopsReason.logTooOld);
        TakeLog.write(dir.path, looped, version: 14);
        expect(read().loops, hasLength(1));
      });

      test('says the log is newer than the reader, and reads nothing '
          'from it', () {
        TakeLog.writeManifest(
          dir.path,
          frames: 96000,
          armTracks: [TakeLog.track(0, 'playing', name: 'Bass')],
        );
        TakeLog.write(
          dir.path,
          looped,
          version: TakeTimelineReader.newestLogVersion + 1,
        );
        expectNone(NoLoopsReason.logTooNew);
        expect(read().logVersion, TakeTimelineReader.newestLogVersion + 1);
        expect(read().tracks.single.name, 'Bass');
        expect(read().tracks.single.playing, isEmpty);
      });

      test('says every track ran at its own length', () {
        TakeLog.writeManifest(
          dir.path,
          frames: 400000,
          armTracks: [TakeLog.track(0, 'empty')],
        );
        TakeLog.write(dir.path, [
          TakeLog.armed(),
          TakeLog.tempo(0),
          TakeLog.locked(100000, 96000, position: 95999),
          TakeLog.recordEnd(100000, 0),
          TakeLog.tempo(200000, position: 200000, bpm: 100),
        ]);
        expectNone(NoLoopsReason.ownLengths);
      });

      test('says no loop began', () {
        TakeLog.writeManifest(
          dir.path,
          frames: 40000,
          armTracks: [TakeLog.track(0, 'playing')],
        );
        TakeLog.write(dir.path, [
          TakeLog.armed(position: 10000, length: 96000),
          TakeLog.tempo(0, position: 10000),
        ]);
        expectNone(NoLoopsReason.noLoop);

        TakeLog.write(dir.path, [TakeLog.armed(), TakeLog.tempo(0)]);
        TakeLog.writeManifest(dir.path, frames: 40000);
        expectNone(NoLoopsReason.noLoop);
      });
    });

    group('tracks', () {
      test('are those that held a loop, with their names, lanes and pans', () {
        TakeLog.writeManifest(
          dir.path,
          frames: 100000,
          armTracks: [
            TakeLog.track(0, 'playing', name: 'Bass', pans: [-0.5, 0.5]),
            TakeLog.track(1, 'empty', pans: [0.25]),
            TakeLog.track(2, 'empty'),
            TakeLog.track(3, 'stopped'),
          ],
          disarmTracks: [
            TakeLog.track(1, 'playing', pans: [0.75]),
          ],
        );
        TakeLog.write(dir.path, [
          TakeLog.armed(),
          TakeLog.edge(0, 3, playing: false),
          TakeLog.lanePan(100, 0, 0, 1),
          TakeLog.lanePan(200, 1, 0, 0.5),
          TakeLog.recordEnd(300, 1),
          TakeLog.lanePan(400, 1, 0, 0.75),
        ]);

        final tracks = read().tracks;
        expect(tracks.map((t) => (t.channel, t.name)), [
          (0, 'Bass'),
          (1, 'Track 2'),
          (3, 'Track 4'),
        ]);
        expect(tracks[0].lanes.map((l) => (l.lane, l.pan)), [
          (0, -0.5),
          (1, 0.5),
        ]);
        // Its lanes are apart, so it has no place of its own.
        expect(tracks.map((t) => t.pan), [null, 0.5, 0]);
        expect(tracks[1].lanes.single.pan, 0.5);
        expect(tracks[2].playing, isEmpty);
      });

      test('play from a take or a Play to a stop or a clear', () {
        TakeLog.writeManifest(
          dir.path,
          frames: 100000,
          armTracks: [
            TakeLog.track(0, 'playing'),
            TakeLog.track(1, 'recording'),
            TakeLog.track(2, 'empty'),
          ],
        );
        TakeLog.write(dir.path, [
          TakeLog.armed(),
          // The press; the loop stops later, at its end.
          TakeLog.stop(5000, 0),
          TakeLog.edge(10000, 0, playing: false),
          TakeLog.edge(20000, 0, playing: true),
          TakeLog.recordEnd(30000, 1),
          TakeLog.clear(40000, 1),
          TakeLog.play(50000, 2),
          // A take that ends stopped never plays.
          TakeLog.recordEnd(60000, 2),
          TakeLog.edge(60000, 2, playing: false),
        ]);

        final tracks = read().tracks;
        expect(tracks.map((t) => t.channel), [0, 1]);
        expect(tracks[0].playing, [
          (from: 0, to: 10000),
          (from: 20000, to: 100000),
        ]);
        expect(tracks[1].playing, [(from: 30000, to: 40000)]);
        expect(tracks[0].sounding, tracks[0].playing);
      });

      test('play until Undo takes their first take back', () {
        TakeLog.writeManifest(
          dir.path,
          frames: 100000,
          armTracks: [TakeLog.track(0, 'playing')],
        );
        TakeLog.write(dir.path, [
          TakeLog.armed(),
          TakeLog.undoToEmpty(30000, 0),
        ]);

        expect(read().tracks.single.playing, [(from: 0, to: 30000)]);
      });

      test('play by the presses in a log without edges', () {
        TakeLog.writeManifest(
          dir.path,
          frames: 100000,
          armTracks: [TakeLog.track(0, 'stopped'), TakeLog.track(1, 'empty')],
        );
        TakeLog.write(version: 17, dir.path, [
          TakeLog.armed(),
          TakeLog.play(10000, 0),
          TakeLog.play(10000, 1),
          TakeLog.stop(20000, 0),
        ]);

        final track = read().tracks.single;
        expect(track.channel, 0);
        expect(track.playing, [(from: 10000, to: 20000)]);
      });

      test('are not heard while muted or while another is alone', () {
        TakeLog.writeManifest(
          dir.path,
          frames: 100000,
          armTracks: [
            TakeLog.track(0, 'playing', pans: [0, 0], muted: {1}),
            TakeLog.track(1, 'playing'),
          ],
        );
        TakeLog.write(dir.path, [
          TakeLog.armed(),
          TakeLog.laneMute(10000, 0, 0, on: true),
          TakeLog.laneMute(20000, 0, 1, on: false),
          TakeLog.solo(30000, 1, on: true),
          TakeLog.solo(40000, 1, on: false),
          TakeLog.mute(50000, 1, on: true),
        ]);

        final tracks = read().tracks;
        expect(tracks[0].playing, [(from: 0, to: 100000)]);
        expect(tracks[0].sounding, [
          (from: 0, to: 10000),
          (from: 20000, to: 30000),
          (from: 40000, to: 100000),
        ]);
        expect(tracks[1].sounding, [(from: 0, to: 50000)]);
      });

      test('have the lanes they mixed, and are heard by those alone', () {
        TakeLog.writeManifest(
          dir.path,
          frames: 100000,
          armTracks: [
            TakeLog.track(0, 'empty', pans: [0, 0]),
            TakeLog.track(1, 'playing', muted: {0}),
          ],
          disarmTracks: [
            TakeLog.track(0, 'playing'),
            TakeLog.track(1, 'playing', pans: [0, 0.5]),
          ],
        );
        TakeLog.write(dir.path, [
          TakeLog.armed(),
          TakeLog.laneCount(0, 0, 2),
          TakeLog.laneCount(0, 1, 1),
          TakeLog.laneCount(5000, 0, 1),
          // The pan of a track goes to every lane it could have.
          for (var lane = 0; lane < 8; lane++)
            TakeLog.lanePan(6000, 0, lane, -0.25),
          TakeLog.recordStart(7000, 0),
          TakeLog.recordEnd(10000, 0),
          TakeLog.laneMute(20000, 0, 0, on: true),
          TakeLog.laneCount(60000, 1, 2),
        ]);

        final tracks = read().tracks;
        expect(tracks[0].lanes.map((l) => (l.lane, l.pan)), [(0, -0.25)]);
        expect(tracks[0].sounding, [(from: 10000, to: 20000)]);
        expect(tracks[1].lanes.map((l) => (l.lane, l.pan)), [
          (0, 0.0),
          (1, 0.5),
        ]);
        expect(tracks[1].sounding, [(from: 60000, to: 100000)]);
      });

      test('give a lane that joins while they play its own pan', () {
        TakeLog.writeManifest(
          dir.path,
          frames: 100000,
          armTracks: [TakeLog.track(0, 'playing')],
        );
        TakeLog.write(dir.path, [
          TakeLog.armed(),
          TakeLog.laneCount(0, 0, 1),
          // Lane 0 is in the mix, and lane 1 is not there yet.
          for (var lane = 0; lane < 8; lane++)
            TakeLog.lanePan(10000, 0, lane, 0.25),
          TakeLog.laneCount(20000, 0, 2),
          TakeLog.lanePan(20000, 0, 1, 0.5),
          TakeLog.lanePan(30000, 0, 1, -1),
        ]);

        expect(read().tracks.single.lanes.map((l) => (l.lane, l.pan)), [
          (0, 0.0),
          (1, 0.5),
        ]);
      });

      test('hold nothing after a take that a Clear ended', () {
        TakeLog.writeManifest(
          dir.path,
          frames: 100000,
          armTracks: [TakeLog.track(0, 'playing')],
        );
        TakeLog.write(dir.path, [
          TakeLog.armed(),
          TakeLog.laneCount(0, 0, 1),
          TakeLog.clear(10000, 0),
          TakeLog.recordStart(20000, 0),
          // The engine still ends the take, stopped.
          TakeLog.clear(30000, 0),
          TakeLog.recordEnd(30000, 0),
          TakeLog.edge(30000, 0, playing: false),
          TakeLog.laneCount(40000, 0, 2),
        ]);

        final track = read().tracks.single;
        expect(track.lanes.map((l) => l.lane), [0]);
        expect(track.playing, [(from: 0, to: 10000)]);
      });

      test('have the lanes the snapshots list in a log without a count', () {
        TakeLog.writeManifest(
          dir.path,
          frames: 100000,
          armTracks: [TakeLog.track(0, 'empty')],
        );
        TakeLog.write(version: 16, dir.path, [
          TakeLog.armed(),
          for (var lane = 0; lane < 8; lane++)
            TakeLog.lanePan(5000, 0, lane, 0.5),
          TakeLog.recordStart(7000, 0),
          TakeLog.recordEnd(10000, 0),
          TakeLog.laneMute(20000, 0, 0, on: true),
        ]);

        final track = read().tracks.single;
        expect(track.lanes.map((l) => (l.lane, l.pan)), [(0, 0.5)]);
        expect(track.sounding, [(from: 10000, to: 20000)]);
      });

      test('are heard again after a clear, which unmutes them', () {
        TakeLog.writeManifest(
          dir.path,
          frames: 100000,
          armTracks: [TakeLog.track(0, 'playing')],
        );
        TakeLog.write(dir.path, [
          TakeLog.armed(),
          TakeLog.laneMute(10000, 0, 0, on: true),
          TakeLog.clear(20000, 0),
          TakeLog.applied(30000, 0, playing: true),
          TakeLog.clear(40000, 0),
          // A mute that waited for the end of a cleared take.
          TakeLog.laneMute(40000, 0, 0, on: true),
          TakeLog.recordStart(50000, 0),
          TakeLog.recordEnd(60000, 0),
        ]);

        expect(read().tracks.single.sounding, [
          (from: 0, to: 10000),
          (from: 30000, to: 40000),
          (from: 60000, to: 100000),
        ]);
      });

      test('play again after the Undo of a clear in a log without edges', () {
        TakeLog.writeManifest(
          dir.path,
          frames: 100000,
          armTracks: [TakeLog.track(0, 'playing')],
        );
        TakeLog.write(version: 17, dir.path, [
          TakeLog.armed(),
          TakeLog.clear(10000, 0),
          TakeLog.applied(20000, 0, playing: true),
          TakeLog.stop(30000, 0),
          TakeLog.play(40000, 0),
        ]);

        expect(read().tracks.single.playing, [
          (from: 0, to: 10000),
          (from: 20000, to: 30000),
          (from: 40000, to: 100000),
        ]);
      });

      test('do not play from a take a Stop or a Clear ended in a log '
          'without edges', () {
        TakeLog.writeManifest(
          dir.path,
          frames: 100000,
          armTracks: [TakeLog.track(0, 'empty'), TakeLog.track(1, 'empty')],
        );
        TakeLog.write(version: 17, dir.path, [
          TakeLog.armed(),
          TakeLog.recordStart(10000, 0),
          TakeLog.stop(20000, 0),
          TakeLog.recordEnd(20240, 0),
          TakeLog.play(30000, 0),
          TakeLog.recordStart(40000, 1),
          TakeLog.clear(50000, 1),
          TakeLog.recordEnd(50000, 1),
          TakeLog.play(60000, 1),
          TakeLog.recordStart(70000, 1),
          TakeLog.recordEnd(80000, 1),
        ]);

        final tracks = read().tracks;
        expect(tracks[0].playing, [(from: 30000, to: 100000)]);
        expect(tracks[1].playing, [(from: 80000, to: 100000)]);
      });

      test('stay in one range when nothing between is heard as a gap', () {
        TakeLog.writeManifest(
          dir.path,
          frames: 100000,
          armTracks: [TakeLog.track(0, 'playing')],
        );
        TakeLog.write(dir.path, [
          TakeLog.armed(),
          TakeLog.edge(50000, 0, playing: false),
          TakeLog.edge(50000, 0, playing: true),
        ]);

        expect(read().tracks.single.playing, [(from: 0, to: 100000)]);
      });
    });

    test('names the inputs recorded as heard', () {
      TakeLog.writeManifest(
        dir.path,
        frames: 100000,
        inputs: [1, 0, 32],
        inputNames: [
          {'input': 1, 'name': 'Voice'},
        ],
      );

      expect(read().inputs.map((i) => (i.input, i.name)), [
        (0, 'Input 1'),
        (1, 'Voice'),
        (32, 'Instrument 1'),
      ]);
    });

    test('knows the version the engine writes', () {
      // A new version may change what a code means: check this reader against
      // it before raising newestLogVersion.
      final source = File('../segno_engine/src/core/perf_drain.c');
      final version = RegExp(r'const uint32_t version = (\d+);')
          .firstMatch(source.readAsStringSync());

      expect(
        int.parse(version!.group(1)!),
        TakeTimelineReader.newestLogVersion,
      );
    });
  });
}
