import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_soloud/flutter_soloud.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:take_player_client/take_player_client.dart';

import '../helpers/wav.dart';

class _MockSoLoud extends Mock implements SoLoud {
  // The plugin wants to see it overridden.
  @override
  void setInaudibleBehavior(SoundHandle handle, bool mustTick, bool kill) =>
      super.noSuchMethod(
        Invocation.method(#setInaudibleBehavior, [handle, mustTick, kill]),
      );
}

class _MockAudioSource extends Mock implements AudioSource;

/// A watch that shows [_now] since it was started.
class _Watch extends Fake implements Stopwatch {
  new(this._now);

  final Duration Function() _now;
  Duration _since = Duration.zero;

  @override
  bool isRunning = false;

  @override
  Duration get elapsed => _now() - _since;

  @override
  void reset() => _since = _now();

  @override
  void start() => isRunning = true;

  @override
  void stop() => isRunning = false;
}

const _second = Duration(seconds: 1);

/// How often the player looks what is heard.
const _tick = Duration(milliseconds: 16);

/// Where the engine's clock is when a test starts, and where the player's own
/// is zero after that.
const _now = Duration(seconds: 5);
const _zero = Duration(milliseconds: 5150);

/// How much later than planned the engine gives each frame.
const _frame = Duration(microseconds: 21);

Duration _ms(int milliseconds) => Duration(milliseconds: milliseconds);

void main() {
  group(SoLoudTakePlayer, () {
    late Directory folder;
    late _MockSoLoud engine;
    late SoLoudTakePlayer player;
    late Duration now;
    late _Watch watch;
    late String bass;
    late String keys;

    setUpAll(() {
      registerFallbackValue(Duration.zero);
      registerFallbackValue(LoadMode.disk);
      registerFallbackValue(_MockAudioSource());
      registerFallbackValue(const SoundHandle(0));
    });

    setUp(() {
      folder = Directory.systemTemp.createTempSync('player');
      bass = writeWav(folder, 'bass.wav', frames: 480000);
      keys = writeWav(folder, 'keys.wav', frames: 480000);
      engine = _MockSoLoud();
      now = _now;
      var handles = 0;
      when(() => engine.getEngineTime()).thenAnswer((_) => now);
      when(() => engine.getOutputLatency()).thenReturn(Duration.zero);
      when(() => engine.getHardwareOutputLatency()).thenReturn(Duration.zero);
      when(
        () => engine.init(
          sampleRate: any(named: 'sampleRate'),
          bufferSize: any(named: 'bufferSize'),
        ),
      ).thenAnswer((_) async {});
      when(() => engine.loadFile(any(), mode: any(named: 'mode')))
          .thenAnswer((_) async => _MockAudioSource());
      when(
        () => engine.playScheduled(any(), any(), volume: any(named: 'volume')),
      ).thenAnswer((_) => SoundHandle(++handles));
      when(() => engine.seek(any(), any())).thenAnswer((_) async {});
      when(() => engine.stop(any(), fadeOut: any(named: 'fadeOut')))
          .thenAnswer((_) async {});
      when(() => engine.isValidAudioSource(any())).thenReturn(true);
      when(() => engine.disposeSource(any())).thenAnswer((_) async {});
      watch = _Watch(() => now);
      player = SoLoudTakePlayer(engine: engine, watch: watch);
    });

    tearDown(() => folder.deleteSync(recursive: true));

    /// Files are read in real time, which stands still in a widget test.
    Future<PlayerSource> load(WidgetTester tester, String path) async =>
        (await tester.runAsync(() => player.load(path)))!;

    /// Lets the engine and the player go on for [time].
    Future<void> goOn(WidgetTester tester, Duration time) async {
      now += time;
      await tester.pump(time);
    }

    testWidgets('ends what plays for who claims it, and tells who '
        'did before', (tester) async {
      final lost = <String>[];
      void first() => lost.add('first');
      void second() => lost.add('second');
      final source = await load(tester, bass);
      await tester.runAsync(() => player.claim(first));
      player.schedule(source, _plan());

      await tester.runAsync(() => player.claim(first));
      expect(lost, isEmpty);
      verify(
        () => engine.stop(const SoundHandle(1), fadeOut: any(named: 'fadeOut')),
      ).called(1);

      await tester.runAsync(() => player.claim(second));
      expect(lost, ['first']);
    });

    group('load', () {
      test('runs at the rate of the file and reads it from the disk', () async {
        final source = await player.load(bass);

        expect(source, PlayerSource(path: bass, length: _second * 10));
        verifyInOrder([
          () => engine.init(sampleRate: 48000, bufferSize: 512),
          () => engine.setMaxActiveVoiceCount(64),
          () => engine.loadFile(bass, mode: LoadMode.disk),
        ]);
      });

      test('opens a file once until it is closed', () async {
        final [first, second] = await Future.wait([
          player.load(bass),
          player.load(bass),
        ]);
        expect(first, second);
        verify(() => engine.loadFile(bass, mode: LoadMode.disk)).called(1);

        await player.close(first);
        await player.load(bass);
        verify(() => engine.loadFile(bass, mode: LoadMode.disk)).called(1);
      });

      test('opens another file that is there now', () async {
        final short = await player.load(bass);
        writeWav(folder, 'bass.wav', frames: 960000);

        final whole = await player.load(bass);

        expect(whole.length, short.length * 2);
        verify(() => engine.disposeSource(any())).called(1);
        verify(() => engine.loadFile(bass, mode: LoadMode.disk)).called(2);
      });

      test('starts the engine again for another rate', () async {
        final other = writeWav(folder, 'b', frames: 960, sampleRate: 96000);
        final source = await player.load(bass);
        await player.load(keys);
        verify(() => engine.init(sampleRate: 48000, bufferSize: 512)).called(1);

        await player.load(other);
        verify(() => engine.init(sampleRate: 96000, bufferSize: 512)).called(1);

        // The engine closed the files of the rate before.
        player.schedule(source, _plan());
        verifyNever(
          () =>
              engine.playScheduled(any(), any(), volume: any(named: 'volume')),
        );
        await player.close(source);
        verifyNever(() => engine.disposeSource(any()));
      });

      test('throws for a file that it cannot play, and goes on', () async {
        final text = File('${folder.path}/notes.txt')..writeAsStringSync('A');
        final refused = throwsA(isA<TakePlayerException>());

        await expectLater(player.load('${folder.path}/none.wav'), refused);
        await expectLater(player.load(text.path), refused);

        expect(await player.load(bass), isA<PlayerSource>());
      });

      test('throws without a sound device, and tries again', () async {
        when(
          () => engine.init(
            sampleRate: any(named: 'sampleRate'),
            bufferSize: any(named: 'bufferSize'),
          ),
        ).thenThrow(const SoLoudBackendNotInitedException());
        await expectLater(
          player.load(bass),
          throwsA(
            isA<TakePlayerException>().having(
              (e) => '$e',
              'text',
              contains(bass),
            ),
          ),
        );

        when(
          () => engine.init(
            sampleRate: any(named: 'sampleRate'),
            bufferSize: any(named: 'bufferSize'),
          ),
        ).thenAnswer((_) async {});
        expect(await player.load(bass), isA<PlayerSource>());
      });
    });

    group('schedule', () {
      testWidgets('gives voices of one moment one time', (tester) async {
        final sources = [await load(tester, bass), await load(tester, keys)];
        for (final source in sources) {
          player.schedule(source, _plan(from: _second * 2));
          now += _ms(1);
        }

        verify(() => engine.playScheduled(any(), _zero, volume: 1)).called(2);
        verify(() => engine.seek(any(), _second * 2)).called(2);
        verify(() => engine.stopScheduled(any(), _zero + _second + _frame))
            .called(2);
        await tester.runAsync(player.stopAll);
      });

      testWidgets('places a voice as the console does', (tester) async {
        final source = await load(tester, bass);
        player
          ..schedule(source, _plan())
          ..schedule(source, _plan(pan: 0.5))
          ..schedule(source, _plan(pan: -0.5));

        final far = math.cos(math.pi / 4);
        verifyInOrder([
          () => engine.setPanAbsolute(const SoundHandle(1), 1, 1),
          () => engine.setPanAbsolute(const SoundHandle(2), far, 1),
          () => engine.setPanAbsolute(const SoundHandle(3), 1, far),
        ]);
        await tester.runAsync(player.stopAll);
      });

      testWidgets('starts a voice that rises early and unheard', (
        tester,
      ) async {
        final source = await load(tester, bass);
        player.schedule(
          source,
          _plan(
            from: _second,
            levels: [
              const VoiceLevel(Duration.zero, 0),
              VoiceLevel(_ms(10), 0.5),
            ],
          ),
        );

        verify(() => engine.playScheduled(any(), _zero - _ms(20), volume: 0))
            .called(1);
        verify(() => engine.seek(any(), _second - _ms(20))).called(1);
        // Without it, a voice at level 0 stands still.
        verify(() => engine.setInaudibleBehavior(any(), true, false)).called(1);
        verify(() => engine.fadeScheduled(any(), _zero, 0.5, _ms(10)))
            .called(1);
        await tester.runAsync(player.stopAll);
      });

      testWidgets('ends a voice that falls with the stop', (tester) async {
        final source = await load(tester, bass);
        player.schedule(
          source,
          _plan(
            levels: [
              const VoiceLevel(Duration.zero, 1),
              VoiceLevel(_ms(980), 1),
              const VoiceLevel(_second, 0),
            ],
          ),
        );

        verify(
          () => engine.stopScheduled(
            any(),
            _zero + _second + _frame,
            fadeOut: _ms(20),
          ),
        ).called(1);
        verifyNever(() => engine.fadeScheduled(any(), any(), any(), any()));
        await tester.runAsync(player.stopAll);
      });

      testWidgets('draws one line of the level after the other', (
        tester,
      ) async {
        final source = await load(tester, bass);
        player.schedule(
          source,
          _plan(
            length: _second * 4,
            levels: [
              const VoiceLevel(_second, 1),
              VoiceLevel(_second * 2, 0.5),
              VoiceLevel(_second * 3, 0.5),
              // A step, which the engine cannot do.
              VoiceLevel(_second * 3, 2),
              VoiceLevel(_second * 4, 1),
            ],
          ),
        );
        void drew(Duration at, double gain, Duration time) =>
            verify(() => engine.fadeScheduled(any(), at, gain, time)).called(1);

        drew(_zero + _second, 0.5, _second);
        await goOn(tester, _second * 2);
        verifyNoMoreFades(engine);

        await goOn(tester, _ms(200));
        drew(_zero + _second * 3, 2, _ms(5));

        // The last line follows at once, so it starts late and ends in time.
        await goOn(tester, _second);
        drew(_now + _ms(3200), 1, _ms(950));
        await tester.runAsync(player.stopAll);
      });

      testWidgets('jumps over a line whose time is over', (tester) async {
        final source = await load(tester, bass);
        player.schedule(
          source,
          _plan(
            length: _second * 4,
            levels: [
              const VoiceLevel(Duration.zero, 1),
              const VoiceLevel(_second, 0.5),
              VoiceLevel(_second * 2, 0.75),
              VoiceLevel(_second * 3, 0.25),
            ],
          ),
        );
        await goOn(tester, _ms(2650));

        verify(() => engine.setVolume(any(), 0.75)).called(1);
        verify(
          () => engine.fadeScheduled(any(), _now + _ms(2650), 0.25, _ms(500)),
        ).called(1);
        await tester.runAsync(player.stopAll);
      });

      testWidgets('starts a late voice as far in as the others are', (
        tester,
      ) async {
        final source = await load(tester, bass);
        player.schedule(source, _plan(length: _second * 4));
        await goOn(tester, _ms(1150));

        clearInteractions(engine);
        final late = VoicePlan(
          at: _ms(550),
          from: _second,
          length: _second,
          levels: const [VoiceLevel(Duration.zero, 0), VoiceLevel(_second, 1)],
        );
        player.schedule(source, late);

        // The clock is at 1.05 s when it can start: half of it is over.
        verify(
          () => engine.playScheduled(any(), _zero + _ms(1050), volume: 0.5),
        ).called(1);
        verify(() => engine.seek(any(), _ms(1500))).called(1);

        // All of this one is.
        player.schedule(source, _plan(length: _ms(500)));
        verifyNoMoreVoices(engine);
        await tester.runAsync(player.stopAll);
      });

      testWidgets('leaves out a voice that the engine refuses', (tester) async {
        final source = await load(tester, bass);
        when(
          () =>
              engine.playScheduled(any(), any(), volume: any(named: 'volume')),
        ).thenThrow(const SoLoudFileNotFoundException());

        player.schedule(source, _plan());

        verifyNever(() => engine.stopScheduled(any(), any()));
        await tester.runAsync(player.stopAll);
      });
    });

    group('position', () {
      testWidgets('is what is heard, from the first voice until it is '
          'stopped', (tester) async {
        when(() => engine.getOutputLatency()).thenReturn(_ms(10));
        when(() => engine.getHardwareOutputLatency()).thenReturn(_ms(40));
        final heard = <Duration>[];
        player.position.listen(heard.add);
        final source = await load(tester, bass);
        player.schedule(source, _plan());
        await tester.pump(_tick);
        expect(heard, [Duration.zero]);

        await goOn(tester, _ms(700));
        expect(heard.last, _ms(500));

        // No voice is left, and it goes on.
        await goOn(tester, _second);
        expect(heard.last, _ms(1500));
        verify(() => engine.setAudioDeviceIdleTimeout(null)).called(1);

        await tester.runAsync(player.stopAll);
        final count = heard.length;
        await goOn(tester, _second);
        expect(heard, hasLength(count));
        verify(() => engine.setAudioDeviceIdleTimeout(_ms(500))).called(1);
      });

      testWidgets('starts at zero again after a stop', (tester) async {
        final heard = <Duration>[];
        player.position.listen(heard.add);
        final source = await load(tester, bass);
        player.schedule(source, _plan());
        await tester.pump(_tick);
        await goOn(tester, _second);
        await tester.runAsync(player.stopAll);

        player.schedule(source, _plan());
        await tester.pump(_tick);

        expect(heard.last, Duration.zero);
        verify(
          () =>
              engine.playScheduled(any(), _now + _second + _ms(150), volume: 1),
        ).called(1);
        await tester.runAsync(player.stopAll);
      });
    });

    // A timer that is left makes a widget test fail.
    group('its timer', () {
      late List<Duration> heard;

      setUp(() {
        heard = [];
        player.position.listen(heard.add);
      });

      /// How often it looked during [ticks] of them.
      Future<int> looksIn(WidgetTester tester, int ticks) async {
        final before = heard.length;
        for (var i = 0; i < ticks; i++) {
          await goOn(tester, _tick);
        }
        return heard.length - before;
      }

      testWidgets('is one, whatever is planned and however often it '
          'starts', (tester) async {
        final source = await load(tester, bass);
        player
          ..schedule(source, _plan())
          ..schedule(source, _plan());
        expect(await looksIn(tester, 10), 10);

        for (var i = 0; i < 2; i++) {
          final stopped = player.stopAll();
          player.schedule(source, _plan());
          await tester.runAsync(() => stopped);
        }
        expect(await looksIn(tester, 10), 10);
        await tester.runAsync(player.stopAll);
      });

      testWidgets('needs no watch from outside', (tester) async {
        player = SoLoudTakePlayer(engine: engine);
        final source = await load(tester, bass);
        player
          ..position.listen(heard.add)
          ..schedule(source, _plan());
        await looksIn(tester, 10);

        expect(heard, hasLength(10));
        await tester.runAsync(player.stopAll);
      });

      testWidgets('ends with a stop, also a second one', (tester) async {
        final source = await load(tester, bass);
        player.schedule(source, _plan());
        expect(watch.isRunning, isTrue);
        await tester.runAsync(player.stopAll);
        await tester.runAsync(player.stopAll);

        expect(await looksIn(tester, 10), 0);
        expect(watch.isRunning, isFalse);
      });

      testWidgets('ends when who listens stops it at the end of a '
          'take', (tester) async {
        final source = await load(tester, bass);
        player.position
            .firstWhere((at) => at >= _second)
            .then((_) => player.stopAll())
            .ignore();
        player.schedule(source, _plan());
        await looksIn(tester, 100);

        expect(heard.last, greaterThanOrEqualTo(_second));
        expect(await looksIn(tester, 10), 0);
      });

      testWidgets('ends when another one claims the player', (tester) async {
        final source = await load(tester, bass);
        await tester.runAsync(() => player.claim(() {}));
        player.schedule(source, _plan());
        await tester.runAsync(() => player.claim(() {}));

        expect(await looksIn(tester, 10), 0);
      });

      testWidgets('ends when a file of another rate starts the engine '
          'again', (tester) async {
        final other = writeWav(folder, 'b', frames: 960, sampleRate: 96000);
        player.schedule(await load(tester, bass), _plan());
        await load(tester, other);

        expect(await looksIn(tester, 10), 0);
      });
    });

    group('endAt', () {
      testWidgets('fades what sounds and takes back what comes', (
        tester,
      ) async {
        final source = await load(tester, bass);
        player
          ..schedule(source, _plan(length: _second * 3))
          ..schedule(source, _plan())
          ..schedule(source, _plan(at: _second * 2))
          ..endAt(_second * 2);

        verify(
          () => engine.stopScheduled(
            const SoundHandle(1),
            _zero + _ms(2020),
            fadeOut: _ms(20),
          ),
        ).called(1);
        verifyNever(
          () => engine.stopScheduled(
            const SoundHandle(2),
            _zero + _ms(2020),
            fadeOut: any(named: 'fadeOut'),
          ),
        );
        verify(() => engine.stop(const SoundHandle(3))).called(1);
        await tester.runAsync(player.stopAll);
      });

      testWidgets('fades from now when the moment is over', (tester) async {
        final source = await load(tester, bass);
        player.schedule(source, _plan(length: _second * 3));
        await goOn(tester, _second);

        player.endAt(_ms(500));

        verify(
          () => engine.stopScheduled(any(), _now + _ms(1020), fadeOut: _ms(20)),
        ).called(1);
        await tester.runAsync(player.stopAll);
      });

      test('does nothing while nothing plays', () {
        player.endAt(_second);

        verifyZeroInteractions(engine);
      });
    });

    group('stopAll', () {
      testWidgets('fades every voice and keeps the files', (tester) async {
        final source = await load(tester, bass);
        // One voice ended a moment ago.
        when(() => engine.stop(const SoundHandle(2), fadeOut: _ms(20)))
            .thenAnswer(
              (_) async => throw const SoLoudSoundHandleNotFoundCppException(),
            );
        player
          ..schedule(source, _plan())
          ..schedule(source, _plan());

        await tester.runAsync(player.stopAll);

        verify(() => engine.stop(any(), fadeOut: _ms(20))).called(2);
        verifyNever(() => engine.disposeSource(any()));
      });
    });

    group('close', () {
      testWidgets('ends only the voices of the file', (tester) async {
        final source = await load(tester, bass);
        player
          ..schedule(source, _plan())
          ..schedule(await load(tester, keys), _plan());

        await tester.runAsync(() => player.close(source));

        verify(() => engine.stop(const SoundHandle(1), fadeOut: _ms(20)))
            .called(1);
        verifyNever(() => engine.stop(const SoundHandle(2), fadeOut: _ms(20)));
        verify(() => engine.disposeSource(any())).called(1);
        await tester.runAsync(player.stopAll);
      });
    });
  });
}

VoicePlan _plan({
  Duration at = Duration.zero,
  Duration from = Duration.zero,
  Duration length = _second,
  double pan = 0,
  List<VoiceLevel> levels = const [VoiceLevel(Duration.zero, 1)],
}) => VoicePlan(at: at, from: from, length: length, pan: pan, levels: levels);

void verifyNoMoreFades(SoLoud engine) =>
    verifyNever(() => engine.fadeScheduled(any(), any(), any(), any()));

void verifyNoMoreVoices(SoLoud engine) => verifyNever(
  () => engine.playScheduled(any(), any(), volume: any(named: 'volume')),
);
