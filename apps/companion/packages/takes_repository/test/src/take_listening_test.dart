import 'dart:async';
import 'dart:io';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:document_store_client/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_client/testing.dart';
import 'package:take_player_client/take_player_client.dart';
import 'package:take_player_client/testing.dart';
import 'package:takes_repository/takes_repository.dart';

import '../helpers/take_console.dart';

const _access = ConsoleAccess(
  address: ConsoleAddress('segno.local', 7346),
  consoleId: 'console-1',
  token: 'secret-token',
);

/// The mix of the take is in two parts, which meet here. It ends at [_end].
const _seam = Duration(microseconds: 4251250);
const _end = Duration(milliseconds: 6750);

const _voice = VoicePlan(at: Duration.zero, from: Duration.zero, length: _end);

const _quietBass = TakeBalance(tracks: {1: 0.5}, inputs: {0: 0});

Duration _ms(int milliseconds) => Duration(milliseconds: milliseconds);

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

void main() {
  group(TakesRepository, () {
    late Directory root;
    late TakeConsole console;
    late Map<String, Duration> lengths;
    late _SlowPlayer player;
    late TakesRepository takes;
    late List<Duration?> heard;

    setUp(() async {
      root = Directory.systemTemp.createTempSync('takes');
      console = await TakeConsole.at('${root.path}/console');
      lengths = {};
      player = _SlowPlayer(lengths: lengths);
      takes = TakesRepository(
        link: console,
        documents: FakeDocumentStore(root: '${root.path}/device'),
        player: player,
        sharing: FakeShareClient(),
      );
      heard = [];
      takes.position.listen(heard.add);
    });

    tearDown(() => root.deleteSync(recursive: true));

    Future<void> get({
      String id = 'take-1',
      TakeFiles files = TakeFiles.everyTrack,
    }) async {
      await takes.get(
        id,
        access: _access,
        files: files,
        name: 'Paper Lanterns',
        at: null,
      );
      final folder = '${root.path}/device/take-$id';
      lengths.addAll({
        '$folder/master-001.wav': _seam,
        '$folder/master-002.wav': _end - _seam,
        for (final name in [
          'input-0-001.wav',
          'stems/wet/track0-lane0.wav',
          'stems/wet/track1-lane0.wav',
        ])
          '$folder/$name': _end,
      });
    }

    /// The voices as the names of their files and their plans.
    Map<String, VoicePlan> plans() => {
      for (final (:source, :plan) in player.voices)
        source.path.split('/').last: plan,
    };

    group('listen', () {
      test('plays the parts of the mix without a gap', () async {
        await get(files: TakeFiles.mix);

        await takes.listen('take-1');

        expect(plans(), {
          'master-001.wav': const VoicePlan(
            at: Duration.zero,
            from: Duration.zero,
            length: _seam,
          ),
          'master-002.wav': VoicePlan(
            at: _seam,
            from: Duration.zero,
            length: _end - _seam,
          ),
        });
      });

      test('plays only the trim, and rises and falls at its cuts', () async {
        await get();
        // One second in until five.
        await takes.setTrim('take-1', const TakeStretch(from: 800, to: 4000));

        await takes.listen('take-1', from: _ms(500));

        final first = _seam - _ms(1500);
        final second = _ms(3500) - first;
        expect(plans(), {
          'master-001.wav': VoicePlan(
            at: Duration.zero,
            from: _ms(1500),
            length: first,
            levels: [
              const VoiceLevel(Duration.zero, 0),
              VoiceLevel(_ms(20), 1),
            ],
          ),
          'master-002.wav': VoicePlan(
            at: first,
            from: Duration.zero,
            length: second,
            levels: [
              const VoiceLevel(Duration.zero, 1),
              VoiceLevel(second - _ms(20), 1),
              VoiceLevel(second, 0),
            ],
          ),
        });
      });

      test('does not rise in what is too short for it', () async {
        await get();
        await takes.setTrim('take-1', const TakeStretch(from: 800, to: 824));

        await takes.listen('take-1');

        expect(plans()['master-001.wav']!.length, _ms(30));
        expect(plans()['master-001.wav']!.levels, [
          const VoiceLevel(Duration.zero, 1),
        ]);
      });

      test('plays each track and input as loud as the balance '
          'says', () async {
        await get();
        await takes.setBalance('take-1', _quietBass);

        await takes.listen('take-1');

        expect(plans(), {
          'track0-lane0.wav': const VoicePlan(
            at: Duration.zero,
            from: Duration.zero,
            length: _end,
          ),
          'track1-lane0.wav': const VoicePlan(
            at: Duration.zero,
            from: Duration.zero,
            length: _end,
            pan: -0.25,
            levels: [VoiceLevel(Duration.zero, 0.5)],
          ),
        });
      });

      test('plays a track with pedals of its own through them, where the file '
          'has it', () async {
        console = await TakeConsole.at(
          '${root.path}/pedals',
          bassHasPedals: true,
        );
        takes = TakesRepository(
          link: console,
          documents: FakeDocumentStore(root: '${root.path}/device'),
          player: player,
          sharing: FakeShareClient(),
        );
        await get();
        lengths['${root.path}/device/take-take-1/stems/heard/track1.wav'] =
            _end;
        await takes.setBalance('take-1', _quietBass);

        await takes.listen('take-1');

        expect(plans(), {
          'track0-lane0.wav': _voice,
          'track1.wav': const VoicePlan(
            at: Duration.zero,
            from: Duration.zero,
            length: _end,
            levels: [VoiceLevel(Duration.zero, 0.5)],
          ),
        });
      });

      test('plays the mix of a take without stems, balanced or '
          'not', () async {
        console.coming.add('stems/');
        await get();
        await takes.setBalance('take-1', _quietBass);

        await takes.listen('take-1');

        expect(plans().keys, ['master-001.wav', 'master-002.wav']);
      });

      test('plays the inputs when it cannot read the stems', () async {
        await get();
        await takes.setBalance('take-1', const TakeBalance(tracks: {0: 0}));
        final index = File('${root.path}/device/take-take-1/stems/stems.json');
        for (final text in ['{', '{}']) {
          index.writeAsStringSync(text);
          await takes.listen('take-1');
          expect(plans().keys, ['input-0-001.wav']);
        }
        index.deleteSync();
        await takes.listen('take-1');
        expect(plans().keys, ['input-0-001.wav']);
      });

      test('plays nothing of a take that is not here', () async {
        await takes.listen('take-1');
        await takes.setKept('take-1', kept: true);
        await takes.listen('take-1');

        expect(player.voices, isEmpty);
      });

      test('throws when a file cannot be played', () async {
        await get();
        lengths.clear();
        final refused = throwsA(isA<TakePlayerException>());
        await expectLater(takes.listen('take-1'), refused);

        Directory('${root.path}/device/take-take-1')
            .deleteSync(recursive: true);
        await expectLater(takes.listen('take-1'), refused);
        expect(player.voices, isEmpty);
      });

      test('says at once that it is over at the end', () async {
        await get();

        await takes.listen('take-1', from: _end);

        expect(heard, [null]);
        expect(player.voices, isEmpty);
      });

      test('plays the last of two that are asked for at once', () async {
        await get();
        await get(id: 'take-2');

        await Future.wait([takes.listen('take-1'), takes.listen('take-2')]);

        expect(player.voices, hasLength(2));
        expect(
          player.voices.map((voice) => voice.source.path),
          everyElement(contains('take-take-2')),
        );
      });

      test('leaves the files of the last one open when the one before it '
          'comes late', () async {
        await get();
        await get(id: 'take-2');
        final first = '${root.path}/device/take-take-1/master-001.wav';
        final wait = player.waits[first] = Completer();

        final late = takes.listen('take-1');
        // Until it waits for its file.
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await takes.listen('take-2');
        wait.complete();
        await late;

        expect(player.voices, hasLength(2));
        expect(
          player.voices.map((voice) => voice.source.path),
          everyElement(contains('take-take-2')),
        );
        // Nor does it open the rest of its own.
        expect(player.open.where((path) => path.contains('take-1')), [first]);
      });

      test('runs, unheard, when everything is turned down', () async {
        await get();
        await takes.setBalance(
          'take-1',
          const TakeBalance(tracks: {0: 0, 1: 0}, inputs: {0: 0}),
        );

        await takes.listen('take-1');

        final plan = player.voices.single.plan;
        expect(plan.at, Duration.zero);
        expect(plan.levels, [const VoiceLevel(Duration.zero, 0)]);
      });

      test('is over at once without a file that can be heard', () async {
        await get(files: TakeFiles.mix);
        for (final part in ['001', '002']) {
          File('${root.path}/device/take-take-1/master-$part.wav').deleteSync();
        }

        await takes.listen('take-1');

        expect(heard, [null]);
      });

      test('ends for who takes the player, and leaves it alone', () async {
        await get();
        await takes.listen('take-1');
        final source = player.voices.first.source;

        await player.claim(() {});
        player
          ..schedule(source, _voice)
          ..moveTo(_ms(1000))
          ..moveTo(_end);
        await pumpEventQueue();

        expect(heard, [null]);
        expect(player.voices, hasLength(1));
      });

      test('does not start when the player is taken before, and says that it '
          'is over', () async {
        await get();
        final first = '${root.path}/device/take-take-1/master-001.wav';
        final wait = player.waits[first] = Completer();
        final late = takes.listen('take-1');
        await Future<void>.delayed(const Duration(milliseconds: 100));

        await player.claim(() {});
        wait.complete();
        await late;

        expect(player.voices, isEmpty);
        expect(heard, [null]);
      });

      test('closes the files of the take before', () async {
        await get();
        await get(id: 'take-2');
        await takes.listen('take-1');

        await takes.listen('take-2');

        expect(player.open, hasLength(2));
        expect(player.open, everyElement(contains('take-take-2')));
      });
    });

    group('position', () {
      test('is in the trim, and null at its end', () async {
        await get();
        await takes.setTrim('take-1', const TakeStretch(from: 800, to: 4000));
        await takes.listen('take-1', from: _ms(500));

        player
          ..moveTo(Duration.zero)
          ..moveTo(_ms(3499))
          ..moveTo(_ms(3500))
          ..moveTo(_ms(3510));
        await pumpEventQueue();

        expect(heard, [_ms(500), _ms(3999), null]);
        expect(player.voices, isEmpty);
      });

      test('is null when it is paused, or trimmed while it plays', () async {
        await get();
        await takes.listen('take-1');
        await takes.pause();
        expect(heard, [null]);
        expect(player.voices, isEmpty);

        await takes.listen('take-1');
        await takes.setTrim('take-1', const TakeStretch(from: 0, to: 4000));
        expect(heard, [null, null]);
        expect(player.voices, isEmpty);
      });
    });

    test('leaves a player alone that plays something else', () async {
      await takes.pause();
      await takes.setTrim('take-1', const TakeStretch(from: 0, to: 4000));

      expect(player.stops, 0);
    });

    group('setBalance', () {
      test('changes what plays a moment later', () async {
        await get();
        await takes.listen('take-1');
        player.moveTo(_ms(1000));

        await takes.setBalance('take-1', _quietBass);

        expect(player.ends, [_ms(1150)]);
        final change = plans()..remove('master-001.wav');
        expect(change, {
          'track0-lane0.wav': VoicePlan(
            at: _ms(1150),
            from: _ms(1150),
            length: _end - _ms(1150),
            levels: [
              const VoiceLevel(Duration.zero, 0),
              VoiceLevel(_ms(20), 1),
            ],
          ),
          'track1-lane0.wav': VoicePlan(
            at: _ms(1150),
            from: _ms(1150),
            length: _end - _ms(1150),
            pan: -0.25,
            levels: [
              const VoiceLevel(Duration.zero, 0),
              VoiceLevel(_ms(20), 0.5),
            ],
          ),
        });
      });

      test('waits for the change before it is heard, and then takes the '
          'last', () async {
        await get();
        await takes.listen('take-1');
        player.moveTo(_ms(1000));
        await takes.setBalance('take-1', _quietBass);

        for (final gain in [0.4, 0.3, 0.2]) {
          player.moveTo(_ms(1100));
          await takes.setBalance('take-1', TakeBalance(tracks: {1: gain}));
        }
        expect(player.ends, hasLength(1));

        player.moveTo(_ms(1160));
        await _until(() => player.ends.length > 1);
        expect(player.ends.last, _ms(1310));
        expect(
          plans()['track1-lane0.wav']!.levels.last,
          VoiceLevel(_ms(20), 0.2),
        );

        player.moveTo(_ms(1400));
        await pumpEventQueue();
        expect(player.ends, hasLength(2));
      });

      test('leaves what plays when the tracks cannot be played', () async {
        await get();
        await takes.listen('take-1');
        lengths.clear();

        await takes.setBalance('take-1', _quietBass);

        expect(player.ends, isEmpty);
        expect(plans().keys, ['master-001.wav', 'master-002.wav']);
        expect((await takes.local.first).single.balance, _quietBass);
      });

      test('changes nothing of a take that was stopped before the files '
          'were open', () async {
        await get();
        await takes.listen('take-1');

        final change = takes.setBalance('take-1', _quietBass);
        await takes.pause();
        await change;

        expect(player.voices, isEmpty);
      });
    });

    test('gets and plays a take of the pretend console, track by '
        'track', () async {
      // The newest one, which keeps its pans in its log.
      const id = '5e60a7e0000000000000000000000003';
      final own = TakesRepository(
        link: PretendConsoleLinkClient(),
        documents: FakeDocumentStore(root: '${root.path}/tried'),
        player: player,
        sharing: FakeShareClient(),
      );
      const access = ConsoleAccess(
        address: ConsoleAddress.pretend,
        consoleId: 'pretend',
        token: 'pretend',
      );
      await own.get(
        id,
        access: access,
        files: TakeFiles.everyTrack,
        name: 'Rehearsal at home',
        at: null,
      );
      final folder = (await own.local.first).single.folder!;
      expect(folder.files, TakeFiles.everyTrack);
      expect(folder.frames, isPositive);
      expect(await own.peaks(id, access: access), hasLength(kPeakCount));

      await for (final file in Directory(folder.path).list(recursive: true)) {
        if (file.path.endsWith('.wav')) lengths[file.path] = _end;
      }
      await own.setBalance(id, _quietBass);
      await own.listen(id);

      expect(
        {for (final MapEntry(:key, :value) in plans().entries) key: value.pan},
        {
          'track0-lane0.wav': 0,
          'track1-lane0.wav': closeTo(-.25, .001),
          'track2-lane0.wav': closeTo(.5, .001),
        },
      );
    });
  });
}

Future<void> _until(bool Function() done) async {
  while (!done()) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}
