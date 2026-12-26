@Tags(['engine'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_soloud/flutter_soloud.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:take_player_client/take_player_client.dart';

import '../helpers/paced_sound_device.dart';
import '../helpers/wav.dart';

/// The frames of 20 ms, in which the player fades.
const _fade = 960;

Duration _ms(int milliseconds) => Duration(milliseconds: milliseconds);

void main() {
  group('the audio engine', () {
    late Directory folder;
    late PacedSoundDevice device;
    late SoLoudTakePlayer player;
    late Timer screen;

    setUpAll(() async {
      final binding = TestWidgetsFlutterBinding.ensureInitialized();
      folder = Directory.systemTemp.createTempSync('engine');
      // Its plugin asks for a folder that this process has nobody to name.
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => folder.path,
      );
      device = await PacedSoundDevice.open(folder);
      // Nothing draws outside a widget test, and the player counts on it.
      final watch = Stopwatch()..start();
      screen = Timer.periodic(_ms(16), (_) {
        binding
          ..handleBeginFrame(watch.elapsed)
          ..handleDrawFrame();
      });
    });

    setUp(() => player = SoLoudTakePlayer());

    tearDownAll(() {
      screen.cancel();
      SoLoud.instance.deinit();
      device.close();
      folder.deleteSync(recursive: true);
    });

    /// What the engine mixes for [time], from the first frame that is not
    /// silent.
    Future<List<(double, double)>> hear(
      Duration time,
      void Function() start,
    ) async {
      final bytes = BytesBuilder();
      final mix = SoLoud.instance.startMixerOutputStream().listen(bytes.add);
      start();
      await Future<void>.delayed(time);
      SoLoud.instance.stopMixerOutputStream();
      await mix.cancel();
      await player.stopAll();
      return framesOf(bytes.takeBytes())
          .skipWhile((frame) => frame.$1 == 0 && frame.$2 == 0)
          .toList();
    }

    test('plays eight files of one moment on one frame', () async {
      // Each one has a hit of its own level two seconds in, so the level of the
      // sum says which of them are in it.
      final sources = [
        for (var i = 0; i < 8; i++)
          await player.load(
            writeWav(
              folder,
              'track$i.wav',
              frames: 48000 * 4,
              hits: {96000 + 100: 0.001 * (1 << i)},
              ownChunk: i.isEven,
            ),
          ),
      ];

      final heard = await hear(const Duration(seconds: 1), () {
        for (final source in sources) {
          player.schedule(
            source,
            const VoicePlan(
              at: Duration.zero,
              from: Duration(seconds: 2),
              length: Duration(seconds: 1),
            ),
          );
        }
      });

      final hits = heard.where((frame) => frame.$1.abs() > 0.0001);
      expect(hits, hasLength(1));
      expect(hits.single.$1, closeTo(0.255, 0.0001));
      expect(hits.single.$2, closeTo(0.255, 0.0001));
    });

    test('joins two files without a gap', () async {
      const hits = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6];
      final first = await player.load(
        writeWav(
          folder,
          'first.wav',
          frames: 24001,
          hits: {for (var i = 0; i < 3; i++) 23998 + i: hits[i]},
        ),
      );
      final second = await player.load(
        writeWav(
          folder,
          'second.wav',
          frames: 24000,
          hits: {for (var i = 0; i < 3; i++) i: hits[3 + i]},
        ),
      );

      final heard = await hear(const Duration(seconds: 1), () {
        player
          ..schedule(
            first,
            VoicePlan(
              at: Duration.zero,
              from: Duration.zero,
              length: first.length,
            ),
          )
          ..schedule(
            second,
            VoicePlan(
              at: first.length,
              from: Duration.zero,
              length: second.length,
            ),
          );
      });

      expect(heard.map((frame) => frame.$1).take(6), [
        for (final hit in hits) closeTo(hit, 0.0001),
      ]);
    });

    test('follows the levels of a voice without a step', () async {
      final source = await player.load(
        writeWav(folder, 'even.wav', frames: 48000 * 2, fill: 0.5),
      );
      final plan = VoicePlan(
        at: _ms(3),
        from: _ms(500),
        length: _ms(1000),
        pan: 1,
        levels: [
          const VoiceLevel(Duration.zero, 0),
          VoiceLevel(_ms(20), 1),
          VoiceLevel(_ms(300), 1),
          VoiceLevel(_ms(500), 0.4),
          VoiceLevel(_ms(980), 0.4),
          VoiceLevel(_ms(1000), 0),
        ],
      );

      final heard = await hear(_ms(1400), () => player.schedule(source, plan));

      // It starts inside a block, so its first line is up to a block early.
      final right = [for (final frame in heard) frame.$2];
      final biggest = [
        for (var i = 1; i < 47000; i++) (right[i] - right[i - 1]).abs(),
      ].reduce((a, b) => a > b ? a : b);
      expect(biggest, lessThan(0.005));
      expect(heard.map((frame) => frame.$1), everyElement(closeTo(0, 0.0001)));
      expect(right[200 * 48], closeTo(0.5, 0.001));
      expect(right[400 * 48], closeTo(0.35, 0.02));
      expect(right[800 * 48], closeTo(0.2, 0.001));
      expect(right.skip(1020 * 48), everyElement(0));
    });

    test('changes a level while it plays without a gap', () async {
      final source = await player.load(
        writeWav(folder, 'even.wav', frames: 48000 * 2, fill: 0.5),
      );
      VoicePlan plan({required int at, required List<VoiceLevel> levels}) =>
          VoicePlan(
            at: _ms(at),
            from: _ms(at),
            length: _ms(1500 - at),
            levels: levels,
          );

      final heard = await hear(_ms(1000), () {
        player.schedule(
          source,
          plan(at: 0, levels: const [VoiceLevel(Duration.zero, 1)]),
        );
        Timer(_ms(300), () {
          player
            ..endAt(_ms(301))
            ..schedule(
              source,
              plan(
                at: 301,
                levels: [
                  const VoiceLevel(Duration.zero, 0),
                  VoiceLevel(_ms(20), 1),
                ],
              ),
            );
        });
      });

      final change = heard.skip(300 * 48).take(3 * _fade).map((f) => f.$1);
      expect(change, everyElement(inInclusiveRange(0.35, 0.8)));
      expect(heard[400 * 48].$1, closeTo(0.5, 0.001));
    });

    test('says what is heard in small steps', () async {
      final source = await player.load(
        writeWav(folder, 'even.wav', frames: 48000 * 2, fill: 0.5),
      );
      final positions = <int>[];
      final sub = player.position.listen(
        (position) => positions.add(position.inMilliseconds),
      );

      await hear(
        _ms(1150),
        () => player.schedule(
          source,
          VoicePlan(at: Duration.zero, from: Duration.zero, length: _ms(300)),
        ),
      );
      await sub.cancel();

      expect(positions.last, inInclusiveRange(850, 1050));
      final moving = positions.skipWhile((position) => position < 100).toList();
      for (var i = 1; i < moving.length; i++) {
        expect(moving[i] - moving[i - 1], inInclusiveRange(0, 45));
      }
    });
  });
}
