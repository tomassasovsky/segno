import 'package:flutter_test/flutter_test.dart';
import 'package:take_player_client/take_player_client.dart';
import 'package:take_player_client/testing.dart';

const _second = Duration(seconds: 1);

VoicePlan _plan() => const VoicePlan(
  at: Duration.zero,
  from: _second,
  length: _second,
  levels: [VoiceLevel(Duration.zero, 0), VoiceLevel(_second, 1)],
);

void main() {
  group(SoLoudTakePlayer, () {
    test('opens no file for now, and stays silent', () async {
      const source = PlayerSource(path: '/bass.wav', length: _second);
      final player = SoLoudTakePlayer()
        ..schedule(source, _plan())
        ..endAt(_second);

      await expectLater(
        player.load('/bass.wav'),
        throwsA(
          isA<TakePlayerException>().having(
            (e) => '$e',
            'text',
            contains('/bass.wav'),
          ),
        ),
      );
      await expectLater(player.position, emitsDone);
      await expectLater(player.stopAll(), completes);
      await expectLater(player.close(source), completes);
    });
  });

  group(VoicePlan, () {
    test('plays the file as it is unless told otherwise', () {
      const plan = VoicePlan(at: _second, from: _second, length: _second);

      expect(plan.pan, 0);
      expect(plan.levels, [VoiceLevel(Duration.zero, 1.toDouble())]);
      expect(plan, isNot(_plan()));
    });
  });

  group(FakeTakePlayer, () {
    late FakeTakePlayer player;

    setUp(() => player = FakeTakePlayer(lengths: const {'/bass.wav': _second}));

    test('remembers the voices until it is stopped', () async {
      final source = await player.load('/bass.wav');
      player.schedule(source, _plan());

      expect(player.voices, [
        (
          source: const PlayerSource(path: '/bass.wav', length: _second),
          plan: _plan(),
        ),
      ]);
      await player.stopAll();
      expect(player.voices, isEmpty);
      expect(player.stops, 1);
    });

    test('takes back what was planned from the moment it ends at', () async {
      final source = await player.load('/bass.wav');
      final heard = _plan();
      player
        ..schedule(source, heard)
        ..schedule(
          source,
          const VoicePlan(at: _second, from: Duration.zero, length: _second),
        )
        ..endAt(_second);

      expect(player.voices.single.plan, heard);
      expect(player.ends, [_second]);
    });

    test('keeps its files open until they are closed', () async {
      final source = await player.load('/bass.wav');
      player.schedule(source, _plan());
      await player.stopAll();
      expect(player.open, {'/bass.wav'});

      player.schedule(source, _plan());
      await player.close(source);
      expect(player.open, isEmpty);
      expect(player.voices, isEmpty);
    });

    test('opens only the files it was given', () {
      expect(player.load('/none.wav'), throwsA(isA<TakePlayerException>()));
    });

    test('says where the test moved its clock', () {
      expect(player.position, emits(_second));
      player.moveTo(_second);
    });
  });
}
