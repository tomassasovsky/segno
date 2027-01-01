import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:test/test.dart';

const _access = ConsoleAccess(
  address: ConsoleAddress.pretend,
  consoleId: 'pretend',
  token: 'token',
);

/// The keys of this take go through a tremolo and a reverb, and the tremolo is
/// switched twice.
const _take = '5e60a7e0000000000000000000000003';
const _keys = 'track:2';
const _tremolo = 'take-2-0';
const _reverb = 'take-2-1';

/// The pedals of the keys as the take has them.
const _asPlayed = PedalsAsk({
  'loop:2:0': [TakePedal(_tremolo), TakePedal(_reverb)],
  _keys: [],
});

void main() {
  group('The pedals of a take of the $PretendConsoleLinkClient', () {
    late int now;
    late PretendConsoleLinkClient client;

    setUp(() {
      now = 0;
      client = PretendConsoleLinkClient(now: () => now);
    });

    void wait(Duration time) => now += time.inMicroseconds;

    Future<TakeBoard> own({String language = 'en'}) async =>
        (await client.takePedals(
          _access,
          _take,
          language: language,
        )).tracks[_keys]!;

    Future<TakeBoard> change(
      PedalsAsk ask, {
      String take = _take,
      String track = _keys,
    }) => client.setTakePedals(
      _access,
      take,
      track: track,
      ask: ask,
      language: 'en',
    );

    /// The keys with [pedals] on the cable of their input.
    Future<TakeBoard> through(List<TakePedal> pedals) =>
        change(PedalsAsk({'loop:2:0': pedals, _keys: const []}));

    Future<RemadeReply> remade(String name) =>
        client.remade(_access, _take, track: _keys, name: name);

    Future<Uint8List> piece(String name, int piece) async => Uint8List.fromList(
      await client
          .remadePiece(_access, _take, track: _keys, name: name, piece: piece)
          .expand((bytes) => bytes)
          .toList(),
    );

    /// All of the sound [name], in two channels.
    Future<Float32List> soundOf(String name) async {
      await remade(name);
      wait(const Duration(minutes: 1));
      final bytes = BytesBuilder()
        ..add(await piece(name, 0))
        ..add(await piece(name, 1));
      return Uint8List.fromList(bytes.takeBytes()).buffer.asFloat32List();
    }

    List<PedalInfo> pedalsOf(TakeBoard board) => board.board.runs.single.pedals;

    group('are read', () {
      test('for every track, as the protocol writes them', () async {
        final reply = await client.takePedals(_access, _take, language: 'en');

        expect(reply.tracks.keys, ['track:0', 'track:1', _keys]);
        expect(
          TakePedalsReply.fromJson(
            CompanionCodec.decodeBody(CompanionCodec.encode(reply)),
          ),
          reply,
        );
        final TakeBoard(:board, :knobs, :presses, :sound) =
            reply.tracks[_keys]!;
        expect(board.runs.single.chains, ['loop:2:0', _keys]);
        expect(
          [for (final pedal in board.runs.single.pedals) pedal.look],
          ['Tremolo', 'Reverb'],
        );
        expect(knobs.pedals.keys, [_tremolo, _reverb]);
        expect([for (final press in presses) press.on], [false, true]);
        expect(sound, isNull);
      });

      test('in the language of the app', () async {
        expect(pedalsOf(await own(language: 'es')).first.name, 'Trémolo');
      });

      test('not of a take that is not there', () async {
        await expectLater(
          client.takePedals(_access, 'x', language: 'en'),
          throwsA(isA<NotFound>()),
        );
      });
    });

    group('are changed', () {
      test('and as they were again have the sound of the take', () async {
        expect(await change(_asPlayed), await own());
      });

      test('by a switch, which then stands still', () async {
        final board = await through(const [
          TakePedal(_tremolo, on: true),
          TakePedal(_reverb),
        ]);

        expect(board.knobs, (await own()).knobs);
        expect(board.presses, isEmpty);
        expect(board.sound, isNotNull);
      });

      test('by a knob, while the switches move on', () async {
        final board = await through(const [
          TakePedal(_tremolo),
          TakePedal(_reverb, values: {1: 0.9}),
        ]);

        expect(
          board.knobs.pedals[_reverb]!.values[1],
          const KnobValue(0.9, '90%'),
        );
        expect(board.presses, (await own()).presses);
      });

      test('by a pedal that goes, one that comes and one that moves', () async {
        final board = await change(
          const PedalsAsk({
            'loop:2:0': [TakePedal('new-1', look: 'Spring reverb')],
            _keys: [TakePedal(_reverb)],
          }),
        );

        expect(
          [for (final pedal in pedalsOf(board)) (pedal.slot, pedal.chain)],
          [('new-1', 'loop:2:0'), (_reverb, _keys)],
        );
        expect(board.knobs.pedals['new-1']!.on, isTrue);
        expect(board.presses, isEmpty);
      });

      test('and have the same names for the same pedals', () async {
        Future<RemadeNames> drive(String slot, double value) async =>
            (await through([
              TakePedal(slot, look: 'Overdrive', values: {0: value}),
            ])).sound!;

        final names = await drive('new-1', 0.5);
        expect(await drive('new-2', 0.5), names);
        expect(await drive('new-1', 0.6), isNot(names));
        expect(names.played, isNot(names.unmuted));
        expect(names.played, matches(RegExp(r'^[\w-]+$')));
      });

      test('not by what makes no sense', () async {
        for (final chains in <Map<String, List<TakePedal>>>[
          {'loop:2:0': const []},
          {'loop:2:0': const [], 'track:1': const []},
          {
            ..._asPlayed.chains,
            _keys: const [TakePedal(_reverb)],
          },
          {
            ..._asPlayed.chains,
            _keys: const [TakePedal('new-1')],
          },
          {
            ..._asPlayed.chains,
            _keys: const [TakePedal('new-1', look: 'Toaster')],
          },
          {
            'loop:2:0': const [
              TakePedal(_reverb, values: {1: 1.1}),
            ],
            _keys: const [],
          },
          {
            'loop:2:0': const [
              TakePedal(_reverb, values: {99: 0.5}),
            ],
            _keys: const [],
          },
        ]) {
          await expectLater(
            change(PedalsAsk(chains)),
            throwsA(isA<BadReply>()),
            reason: '$chains',
          );
        }
      });

      test('not on a track that is not there', () async {
        for (final (take, track) in [
          ('x', _keys),
          (_take, 'track:3'),
          (_take, 'input:0'),
          (_take, 'x'),
        ]) {
          await expectLater(
            change(_asPlayed, take: take, track: track),
            throwsA(isA<NotFound>()),
            reason: '$take $track',
          );
        }
      });
    });

    group('make a sound', () {
      const off = [
        TakePedal(_tremolo, on: false),
        TakePedal(_reverb, on: false),
      ];

      test('that becomes ready bit by bit', () async {
        final name = (await through(off)).sound!.played;

        final waiting = await remade(name);
        expect(waiting.state, RemadeState.waiting);
        expect(waiting.sampleRate, 24000);
        await expectLater(piece(name, 0), throwsA(isA<NotFound>()));

        wait(const Duration(seconds: 1));
        final making = await remade(name);
        expect(making.state, RemadeState.making);
        expect(making.frames, inExclusiveRange(0, 20 * 24000));
        await expectLater(piece(name, 0), throwsA(isA<NotFound>()));

        wait(const Duration(milliseconds: 1850));
        expect((await remade(name)).state, RemadeState.making);
        expect(await piece(name, 0), hasLength(20 * 24000 * 8));
        await expectLater(piece(name, 1), throwsA(isA<NotFound>()));

        wait(const Duration(seconds: 1));
        final RemadeReply(:state, :frames, :total) = await remade(name);
        expect(state, RemadeState.ready);
        expect(frames, total);
        expect(await piece(name, 1), hasLength((total - 20 * 24000) * 8));
        await expectLater(piece(name, 2), throwsA(isA<NotFound>()));
      });

      test('that is not known before its pedals are', () async {
        expect((await remade('5d41402a')).state, RemadeState.unknown);
        await expectLater(piece('5d41402a', 0), throwsA(isA<NotFound>()));
        await expectLater(
          client.remade(_access, 'x', track: _keys, name: 'a'),
          throwsA(isA<NotFound>()),
        );
      });

      test(
        'that is another one than the take has, within full scale',
        () async {
          final files = Directory.systemTemp.createTempSync('pretend');
          addTearDown(() => files.deleteSync(recursive: true));
          final listed = await client.takeFiles(_access, _take);
          final stem = listed.files.singleWhere(
            (file) => file.name == 'stems/wet/track2-lane0.wav',
          );
          await client
              .download(
                _access,
                takeId: _take,
                file: stem,
                to: '${files.path}/a.wav',
              )
              .drain<void>();
          final played = Uint8List.fromList(
            File('${files.path}/a.wav').readAsBytesSync().sublist(44),
          ).buffer.asFloat32List();

          final clean = await soundOf((await through(off)).sound!.played);

          // The keys are to the right, so that side is as loud as the stem.
          final right = [for (var i = 1; i < clean.length; i += 2) clean[i]];
          expect(right, hasLength(played.length));
          var apart = 0.0;
          for (var i = 0; i < right.length; i++) {
            apart = math.max(apart, (right[i] - played[i]).abs());
          }
          expect(apart, greaterThan(0.02));
          expect(
            clean.map((sample) => sample.abs()).reduce(math.max),
            lessThan(1),
          );
        },
      );

      test('that has the muted loop only without its mutes', () async {
        final RemadeNames(:played, :unmuted) = (await through(off)).sound!;
        // At 96 bpm the first loop begins after four beats and a half, and the
        // fifth of the others is the muted one.
        const beat = 24000 * 60 ~/ 96;
        const from = beat ~/ 2 + 4 * beat + 5 * 4 * beat;
        List<double> muted(Float32List sound) =>
            sound.sublist(from * 2, (from + 4 * beat) * 2);

        expect(muted(await soundOf(played)), everyElement(0));
        expect(muted(await soundOf(unmuted)), contains(greaterThan(0.1)));
      });

      test('that is another one for each kind of pedal', () async {
        final names = <String>{};
        final sounds = <int>{};
        for (final look in ['Amp', 'Echo', 'Chorus', 'Whammy', 'Wah']) {
          final name = (await through([TakePedal('new', look: look)]))
              .sound!
              .played;
          names.add(name);
          sounds.add(Object.hashAll(await soundOf(name)));
        }

        expect(names, hasLength(5));
        expect(sounds, hasLength(5));
      });

      test('that fails when the console is gone in the middle', () async {
        final name = (await through(off)).sound!.played;
        await remade(name);
        wait(const Duration(minutes: 1));

        final heard = client
            .remadePiece(_access, _take, track: _keys, name: name, piece: 0)
            .map((bytes) {
              client.silent = true;
              return bytes.length;
            });

        await expectLater(
          heard,
          emitsInOrder([64 * 1024, emitsError(isA<NoConsole>()), emitsDone]),
        );
      });
    });
  });
}
