import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:document_store_client/document_store_client.dart';
import 'package:document_store_client/testing.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:take_player_client/take_player_client.dart';
import 'package:take_player_client/testing.dart';

import '../helpers/grid.dart';
import '../helpers/takes.dart';

class _MockDocumentStore extends Mock implements DocumentStore;

/// A player whose files open when a test says so, for the paths in [waits].
class _SlowPlayer extends FakeTakePlayer {
  new({super.lengths});

  final Map<String, Completer<void>> waits = {};

  @override
  Future<PlayerSource> load(String path) async {
    await waits[path]?.future;
    return await super.load(path);
  }
}

const _rate = 2000;

Duration _at(int frame) =>
    Duration(microseconds: frame * Duration.microsecondsPerSecond ~/ _rate);

/// The files of [edit], as long as its recordings are.
Map<String, Duration> _filesOf(TakeEdit edit) => {
  for (final track in edit.tracks)
    for (final lane in track.lanes)
      for (final file in [...lane.files, ?lane.dry])
        '${edit.source.folder}/$file': _at(edit.frames),
};

void main() {
  group(EditRepository, () {
    late _SlowPlayer player;
    late EditRepository edits;
    late List<double?> columns;

    /// Makes a repository whose player has [files].
    void openWith(Map<String, Duration> files, {DocumentStore? documents}) {
      player = _SlowPlayer(lengths: files);
      edits = EditRepository(
        documents: documents ?? FakeDocumentStore(),
        player: player,
      );
      columns = [];
      edits.column.listen(columns.add);
    }

    /// The voices that are heard, by when they start.
    List<VoicePlan> heard() => [
      for (final (source: _, :plan) in player.voices)
        if (plan.levels.any((level) => level.gain > 0)) plan,
    ];

    /// Lets the clock run from [from] to [to] as a screen draws.
    void run(int from, int to) {
      for (var frame = from; frame <= to; frame += _rate ~/ 60) {
        player.moveTo(_at(frame));
      }
    }

    group('play', () {
      test('has its voices at once when the files are open', () async {
        final edit = gridEdit(['XX']);
        openWith(_filesOf(edit));
        await edits.prepare(edit);
        expect(player.open, {'/takes/take-1/stems/wet/track0-lane0.wav'});

        final started = edits.play(edit, fromColumn: 0);
        await pumpEventQueue(times: 10);

        expect(
          heard().single,
          VoicePlan(
            at: Duration.zero,
            from: Duration.zero,
            length: _at(2 * round),
          ),
        );
        await started;
      });

      test('plays what was heard of a track with pedals of its own, and the '
          'dry lanes where it was muted', () async {
        final grid = gridEdit(['XX']);
        final edit = grid
            .copyWith(
              tracks: const [
                EditTrack(
                  name: 'Bass',
                  channel: 0,
                  heard: 'heard.wav',
                  lanes: [
                    EditLane(files: ['a.wav'], dry: 'dry-a.wav', pan: -0.5),
                    EditLane(files: ['b.wav'], dry: 'dry-b.wav', pan: 0.5),
                  ],
                ),
              ],
            )
            .withCell(1, const EditCell(on: true, from: round, dry: true));
        openWith({
          for (final name in ['heard', 'dry-a', 'dry-b'])
            '/takes/take-1/$name.wav': _at(edit.frames),
        });

        await edits.play(edit, fromColumn: 0.5);

        expect(
          [
            for (final (:source, :plan) in player.voices)
              if (plan.levels.any((level) => level.gain > 0))
                (source.path.split('/').last, plan.at, plan.pan),
          ],
          [
            ('heard.wav', Duration.zero, 0.0),
            ('dry-a.wav', _at(round ~/ 2), -0.5),
            ('dry-b.wav', _at(round ~/ 2), 0.5),
          ],
        );
        // The lanes with their own pedals alone are never asked for.
        expect(player.open, hasLength(3));
      });

      test('says where it is, and null at the end', () async {
        final edit = gridEdit(['XX']);
        openWith(_filesOf(edit));

        await edits.play(edit, fromColumn: 0.5);
        expect(heard().single.from, _at(round ~/ 2));
        player
          ..moveTo(_at(0))
          ..moveTo(_at(round ~/ 2))
          ..moveTo(_at(round))
          ..moveTo(_at(3 * round ~/ 2));
        await pumpEventQueue();

        expect(columns, [0.5, 1, 1.5, null]);
        expect(player.voices, isEmpty);
      });

      test('ends at once when the take came without its files', () async {
        final edit = gridEdit(['X']);
        openWith(const {});

        await edits.play(
          edit.copyWith(
            tracks: const [
              EditTrack(
                name: 'Drums',
                lanes: [EditLane(files: [])],
              ),
            ],
          ),
          fromColumn: 0,
        );
        await pumpEventQueue();

        expect(columns, [null]);
        expect(player.voices, isEmpty);
      });

      test('starts the clock also when silence is first', () async {
        final edit = gridEdit(['...X']);
        openWith(_filesOf(edit));

        await edits.play(edit, fromColumn: 0);

        expect(player.voices.single.plan.at, Duration.zero);
        expect(heard(), isEmpty);
        run(0, 3 * round - 200);
        expect(heard().single.at, _at(3 * round));
      });

      test('plans each voice 100 ms ahead at least, and not all', () async {
        final edit = gridEdit(['X.X.X.X.', '.X.X.X.X']);
        openWith(_filesOf(edit));
        await edits.play(edit, fromColumn: 0);
        expect(heard().length, lessThan(4));

        var known = player.voices.length;
        for (var frame = 0; frame < edit.length; frame += 33) {
          player.moveTo(_at(frame));
          for (final (source: _, :plan) in player.voices.skip(known)) {
            expect(
              plan.at - _at(frame),
              greaterThanOrEqualTo(const Duration(milliseconds: 100)),
            );
          }
          known = player.voices.length;
        }

        expect(heard(), hasLength(8));
      });

      test('goes on over the parts of a file, and has each pan', () async {
        final edit = gridEdit(['X']);
        final laned = TakeEdit(
          source: edit.source,
          sampleRate: edit.sampleRate,
          frames: round,
          tracks: const [
            EditTrack(
              name: 'Guitar',
              pan: -0.5,
              lanes: [
                EditLane(files: ['a-001.wav', 'a-002.wav']),
                EditLane(files: ['b.wav'], pan: 0.75),
              ],
            ),
          ],
          columns: edit.columns,
        );
        openWith({
          '/takes/take-1/a-001.wav': _at(1500),
          '/takes/take-1/a-002.wav': _at(round - 1500),
          '/takes/take-1/b.wav': _at(round),
        });

        await edits.play(laned, fromColumn: 0.25);

        expect(
          [for (final it in heard()) (it.at, it.from, it.length, it.pan)],
          [
            (_at(0), _at(1000), _at(500), -0.5),
            (_at(0), _at(1000), _at(3000), 0.25),
            (_at(500), _at(0), _at(2500), -0.5),
          ],
        );
      });

      test('goes round a loop without a gap', () async {
        final edit = gridEdit(['XXX']);
        openWith(_filesOf(edit));

        await edits.play(
          edit,
          fromColumn: 0,
          loop: const EditLoop(from: 1, to: 2),
        );
        run(0, 2 * round + 100);

        final voices = heard();
        // From outside of the loop it goes to its start.
        expect(voices.map((plan) => plan.from).toSet(), {_at(round)});
        expect(voices.take(3).map((plan) => plan.at), [
          _at(0),
          _at(round),
          _at(2 * round),
        ]);
        // The old one fades while the new one rises.
        expect(voices.first.length, _at(round + join));
        expect(columns.last, closeTo(1.02, 0.01));
      });

      test('stays in a loop when no frame was drawn for long', () async {
        final edit = gridEdit(['X']);
        openWith(_filesOf(edit));
        await edits.play(
          edit,
          fromColumn: 0,
          loop: const EditLoop(from: 0, to: 1),
        );

        player.moveTo(_at(10 * round + round ~/ 2));

        expect(columns, [0.5]);
      });

      test('goes elsewhere while it plays', () async {
        final edit = gridEdit(['XXXX']);
        openWith(_filesOf(edit));
        await edits.play(edit, fromColumn: 0);
        player.moveTo(_at(1000));

        await edits.play(edit, fromColumn: 3);

        // 150 ms after what is heard.
        expect(player.ends, [_at(1300)]);
        expect(heard().last.at, _at(1300));
        expect(heard().last.from, _at(3 * round));
        player
          ..moveTo(_at(1200))
          ..moveTo(_at(1300));
        expect(columns, [0.25, 0.3, 3]);
      });

      test('has nothing to do at the end', () async {
        final edit = gridEdit(['X']);
        openWith(_filesOf(edit));

        await edits.play(edit, fromColumn: 1);

        expect(columns, [null]);
        expect(player.voices, isEmpty);
      });

      test('closes the files of the take before', () async {
        final edit = gridEdit(['X']);
        const next = EditSource(takeId: 'take-2', folder: '/takes/take-2');
        final other = TakeEdit(
          source: next,
          sampleRate: edit.sampleRate,
          frames: edit.frames,
          tracks: edit.tracks,
          columns: edit.columns,
        );
        openWith({..._filesOf(edit), ..._filesOf(other)});
        await edits.play(edit, fromColumn: 0);

        await edits.play(other, fromColumn: 0);

        expect(player.open, {'/takes/take-2/stems/wet/track0-lane0.wav'});
        expect(columns, [null]);
        expect(heard(), hasLength(1));
      });

      test('leaves the files of the last one open when the one before it '
          'comes late', () async {
        final edit = gridEdit(['X', 'X']);
        const next = EditSource(takeId: 'take-2', folder: '/takes/take-2');
        final other = TakeEdit(
          source: next,
          sampleRate: edit.sampleRate,
          frames: edit.frames,
          tracks: edit.tracks,
          columns: edit.columns,
        );
        openWith({..._filesOf(edit), ..._filesOf(other)});
        const first = '/takes/take-1/stems/wet/track0-lane0.wav';

        for (final start in [
          () => edits.play(edit, fromColumn: 0),
          () => edits.prepare(edit),
        ]) {
          final wait = player.waits[first] = Completer();
          final late = start();
          await pumpEventQueue();
          await edits.play(other, fromColumn: 0);
          wait.complete();
          await late;

          expect(heard(), hasLength(2));
          // Nor does it open the rest of its own.
          expect(player.open.where((path) => path.contains('take-1')), [first]);
          await edits.stop();
        }
      });

      test('keeps its files when another edit is prepared', () async {
        final edit = gridEdit(['X']);
        final other = TakeEdit(
          source: const EditSource(takeId: 'b', folder: '/takes/b'),
          sampleRate: edit.sampleRate,
          frames: edit.frames,
          tracks: edit.tracks,
          columns: edit.columns,
        );
        openWith({..._filesOf(edit), ..._filesOf(other)});
        const file = '/takes/take-1/stems/wet/track0-lane0.wav';
        await edits.prepare(other);

        // Also before it plays.
        final wait = player.waits[file] = Completer();
        final started = edits.play(edit, fromColumn: 0);
        await pumpEventQueue();
        final prepared = edits.prepare(other);
        await pumpEventQueue();
        wait.complete();
        await started;
        await prepared;
        expect(heard(), hasLength(1));

        await edits.prepare(other);
        expect(heard(), hasLength(1));
        expect(player.open, contains(file));

        await edits.stop();
        await edits.prepare(other);
        expect(player.open, isNot(contains(file)));
      });

      test('says that it is over when the player is taken while its files '
          'open', () async {
        final edit = gridEdit(['X']);
        openWith(_filesOf(edit));
        final wait = player.waits['/takes/take-1/stems/wet/track0-lane0.wav'] =
            Completer();
        final late = edits.play(edit, fromColumn: 0);
        await pumpEventQueue();

        await player.claim(() {});
        expect(columns, [null]);
        wait.complete();
        await late;
        expect(player.voices, isEmpty);
        expect(columns, [null]);
      });

      test('ends for who takes the player, and leaves it alone', () async {
        final edit = gridEdit(['XX']);
        openWith(_filesOf(edit));
        await edits.play(edit, fromColumn: 0);
        final source = player.voices.first.source;

        await player.claim(() {});
        player.schedule(
          source,
          VoicePlan(at: Duration.zero, from: Duration.zero, length: _at(round)),
        );
        run(0, 2 * round + 100);
        await pumpEventQueue();

        expect(columns, [null]);
        expect(player.voices, hasLength(1));
      });

      test('says when a file is not there', () async {
        final edit = gridEdit(['X']);
        openWith(const {});
        final dry = gridEdit(
          ['X'],
          live: ['X'],
        ).withCell(0, const EditCell(on: true, from: 0, dry: true), track: 1);

        await expectLater(
          edits.play(edit, fromColumn: 0),
          throwsA(isA<EditSourceException>()),
        );
        openWith(_filesOf(dry));
        await expectLater(
          edits.play(dry, fromColumn: 0),
          throwsA(isA<EditSourceException>()),
        );
        expect(player.voices, isEmpty);
      });
    });

    group('click', () {
      test('ticks on each beat, higher on the first of a bar', () async {
        final root = await temporaryFolder();
        final edit = gridEdit(['X']).readAs(bars: 2, beats: 2);
        final click = '${root.path}/clicks/click-$_rate.wav';
        openWith({
          ..._filesOf(edit),
          click: _at(200),
        }, documents: FakeDocumentStore(root: root.path));

        await edits.play(edit, fromColumn: 0, click: true);
        run(0, 1000);

        expect(
          [
            for (final (:source, :plan) in player.voices)
              if (source.path == click) (plan.at, plan.from),
          ],
          [
            (_at(0), _at(0)),
            (_at(1000), _at(100)),
            (_at(2000), _at(0)),
            (_at(3000), _at(100)),
          ],
        );
        final sound = Wav.recorded(click);
        expect((sound.sampleRate, sound.frames), (_rate, 200));
        expect(sound.samples.reduce(math.max), inInclusiveRange(0.2, 0.5));
      });

      test('leaves its file alone while it plays', () async {
        final root = await temporaryFolder();
        final edit = gridEdit(['XX']);
        final click = '${root.path}/clicks/click-$_rate.wav';
        openWith({
          ..._filesOf(edit),
          click: _at(200),
        }, documents: FakeDocumentStore(root: root.path));
        await edits.play(edit, fromColumn: 0, click: true);
        player.moveTo(_at(1000));
        // To see whether it is written again.
        File(click).writeAsStringSync('as it was');

        await edits.change(edit.mixTrack(0, level: 0.5), click: true);

        expect(player.ends, hasLength(1));
        expect(File(click).readAsStringSync(), 'as it was');
      });

      test('says when its file cannot be written', () async {
        final edit = gridEdit(['X']);
        final store = _MockDocumentStore();
        when(() => store.folder(any()))
            .thenThrow(const DocumentStoreException('clicks'));
        openWith(_filesOf(edit), documents: store);
        final refused = throwsA(isA<EditSourceException>());

        await expectLater(
          edits.play(edit, fromColumn: 0, click: true),
          refused,
        );
        when(() => store.folder(any())).thenAnswer((_) async => '/not/there');
        await expectLater(
          edits.play(edit, fromColumn: 0, click: true),
          refused,
        );

        // And has it when it can.
        final root = await temporaryFolder();
        when(() => store.folder(any())).thenAnswer((_) async => root.path);
        player.lengths['${root.path}/click-$_rate.wav'] = _at(200);
        await edits.play(edit, fromColumn: 0, click: true);
        expect(player.open, contains('${root.path}/click-$_rate.wav'));
      });
    });

    group('change', () {
      test('goes on where it is, without a gap', () async {
        final edit = gridEdit(['XX']);
        openWith(_filesOf(edit));
        await edits.play(edit, fromColumn: 0);
        player.moveTo(_at(1000));

        await edits.change(edit.mixTrack(0, level: 0.5));

        expect(player.ends, [_at(1300)]);
        final plan = heard().last;
        expect((plan.at, plan.from), (_at(1300), _at(1300)));
        // As long as the player takes to end the old ones.
        expect(plan.levels, [
          const VoiceLevel(Duration.zero, 0),
          const VoiceLevel(Duration(milliseconds: 20), 0.5),
          VoiceLevel(plan.length, 0.5),
        ]);
      });

      test('has the last of many that come at once', () async {
        final edit = gridEdit(['XX']);
        openWith(_filesOf(edit));
        await edits.play(edit, fromColumn: 0);
        player.moveTo(_at(1000));

        for (var step = 1; step <= 20; step++) {
          await edits.change(edit.mixTrack(0, level: step / 20));
        }
        expect(player.ends, hasLength(1));
        run(1000, 1700);
        await pumpEventQueue();

        expect(player.ends, hasLength(2));
        expect(heard().last.levels.last.gain, 1);
      });

      test('has the one that comes while files are opened', () async {
        final edit = gridEdit(['XX']);
        openWith(_filesOf(edit));
        await edits.play(edit, fromColumn: 0);
        player.moveTo(_at(1000));

        await [
          edits.change(edit.mixTrack(0, level: 0.2)),
          edits.change(edit.mixTrack(0, level: 0.3)),
        ].wait;

        expect(player.ends, hasLength(1));
        expect(heard().last.levels.last.gain, 0.3);
      });

      test('stays at the same sound when its start is trimmed', () async {
        TakeEdit from(int start) => TakeEdit(
          source: gridSource,
          sampleRate: _rate,
          frames: 10 * round,
          tracks: gridEdit(['X']).tracks,
          columns: [
            EditColumn(
              part: 0,
              name: '',
              start: start,
              length: 10 * round - start,
              cells: [EditCell(on: true, from: start)],
            ),
          ],
        );
        openWith(_filesOf(from(0)));
        await edits.play(from(0), fromColumn: .5);
        player.moveTo(_at(0));

        await edits.change(from(round));

        // Without a jump, 150 ms later.
        final plan = heard().last;
        expect((plan.at, plan.from), (_at(300), _at(5 * round + 300)));
      });

      test('starts and leaves a loop', () async {
        final edit = gridEdit(['XXXX']);
        openWith(_filesOf(edit));
        await edits.play(edit, fromColumn: 0);
        player.moveTo(_at(1000));

        await edits.change(edit, loop: const EditLoop(from: 2, to: 3));
        player.moveTo(_at(1300));
        expect(columns.last, 2);
        await edits.change(edit);
        player.moveTo(_at(1300 + round + 100));

        expect(columns.last, closeTo(3.025, 1e-9));
      });

      test('ends where the edit got shorter than that', () async {
        final edit = gridEdit(['XXXX'], parts: 'AAAB');
        openWith(_filesOf(edit));
        await edits.play(edit, fromColumn: 2);
        player.moveTo(_at(0));

        await edits.change(edit.cutPart(0));
        player.moveTo(_at(300));
        await pumpEventQueue();

        expect(columns, [2, null]);
      });

      test('goes on after the end when it comes just before it', () async {
        final edit = gridEdit(['X']);
        openWith(_filesOf(edit));
        await edits.play(edit, fromColumn: 0);
        player.moveTo(_at(round - 100));

        await edits.change(edit, loop: const EditLoop(from: 0, to: 1));
        player
          ..moveTo(_at(round + 100))
          ..moveTo(_at(round + 200));

        expect(columns, [0.975, 1, 0]);
      });

      test('does nothing while nothing plays', () async {
        final edit = gridEdit(['X']);
        openWith(_filesOf(edit));

        await edits.change(edit);
        await edits.play(edit, fromColumn: 0);
        await edits.stop();
        await edits.change(edit);

        expect(player.voices, isEmpty);
        expect(columns, [null]);
      });

      test('goes on as it was without a file', () async {
        final edit = gridEdit(['XX']);
        openWith(
          _filesOf(edit)..removeWhere((path, _) => path.contains('dry')),
        );
        final dry = edit.withCell(
          1,
          const EditCell(on: true, from: round, dry: true),
        );
        await edits.play(edit, fromColumn: 0);
        player.moveTo(_at(1000));

        await expectLater(
          edits.change(dry),
          throwsA(isA<EditSourceException>()),
        );
        expect(player.ends, isEmpty);

        // Also when it comes to it later.
        await edits.change(edit.mixTrack(0, level: 0.5));
        await edits.change(dry);
        player.moveTo(_at(1400));
        await pumpEventQueue();
        expect(player.ends, hasLength(1));
        expect(columns.last, 0.35);
      });
    });

    group('stop', () {
      test('ends what plays', () async {
        final edit = gridEdit(['X']);
        openWith(_filesOf(edit));
        await edits.play(edit, fromColumn: 0);

        await edits.stop();
        player.moveTo(_at(100));

        expect(player.voices, isEmpty);
        expect(columns, [null]);
      });

      test('comes before a start that still opens its files', () async {
        final edit = gridEdit(['X']);
        openWith(_filesOf(edit));

        final started = edits.play(edit, fromColumn: 0);
        await edits.stop();
        await started;

        expect(player.voices, isEmpty);
      });
    });

    test('render writes what play sounds', () async {
      final folder = await temporaryFolder();
      final random = math.Random(7);
      final edit = gridEdit(['XXXX', 'X.XX'], live: ['XXXX'], parts: 'ABAB')
          .fade((column: 1, track: 0), EditScope.here, EditFade.fadeOut)
          .setGain((column: 2, track: 0), EditScope.here, 0.3)
          .playBar((column: 2, track: 1), EditScope.here, bar: 1, source: 3)
          .bringIn((column: 1, track: 1), EditScope.here)
          .mixTrack(0, late: -37, pan: 0.4)
          .mixTrack(2, late: 55, level: 0.6)
          .playPartTwice(0)
          .cutPart(3);
      final here = TakeEdit(
        source: EditSource(takeId: 'take-1', folder: folder.path),
        sampleRate: _rate,
        frames: edit.frames,
        tracks: edit.tracks,
        columns: edit.columns,
      );
      final sounds = {
        for (final path in _filesOf(here).keys)
          path: [
            for (var frame = 0; frame < edit.frames; frame++)
              (random.nextDouble() - 0.5) / 4,
          ],
      };
      for (final MapEntry(key: path, value: samples) in sounds.entries) {
        writeWav(path, samples, sampleRate: _rate);
      }
      openWith(_filesOf(here));

      await edits.play(here, fromColumn: 0);
      // Up to where it ends by itself, which forgets the voices.
      run(0, here.length - 40);
      final played = List<double>.filled(here.length * 2, 0);
      int frameOf(Duration time) =>
          (time.inMicroseconds * _rate / Duration.microsecondsPerSecond)
              .round();
      for (final (:source, :plan) in player.voices) {
        final far = math.cos(plan.pan.abs() * math.pi / 2);
        final run = EditRun(
          at: frameOf(plan.at),
          from: frameOf(plan.from),
          length: frameOf(plan.length),
          levels: [
            for (final level in plan.levels)
              (at: frameOf(level.at), gain: level.gain),
          ],
        );
        for (var frame = 0; frame < run.length; frame++) {
          final sample =
              sounds[source.path]![run.from + frame] * run.gainAt(frame);
          final at = (run.at + frame) * 2;
          played[at] += sample * (plan.pan > 0 ? far : 1);
          played[at + 1] += sample * (plan.pan < 0 ? far : 1);
        }
      }

      final mixdown = await edits
          .render(here, to: folder.path, name: 'Song', kind: MixdownKind.song)
          .last;

      expectSamples(
        Wav.mixdown(mixdown.files.single).samples,
        played,
        slack: 1 / (1 << 15),
      );
      expect(File(mixdown.files.single).existsSync(), isTrue);
    });
  });
}
