import 'dart:io';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/companion/application/takes_area.dart';
import 'package:segno/l10n/gen/app_localizations_en.dart';

import '../../helpers/test_log.dart';

class _MockLooperRepository extends Mock implements LooperRepository;

class _MockPerformanceRepository extends Mock implements PerformanceRepository;

void main() {
  group('$TakesArea', () {
    const track = TakeTrackPedals(
      channel: 2,
      lanes: [TakeLanePedals(lane: 0, input: 4, pedals: [])],
      own: [],
      ownLogged: true,
    );
    final l10n = AppLocalizationsEn();
    late PerformanceRepository performance;
    late CaptureSummary capture;
    late TakesArea area;

    setUp(() {
      final folder = Directory.systemTemp.createTempSync('takes-area');
      addTearDown(() => folder.deleteSync(recursive: true));
      capture = CaptureSummary(
        path: folder.path,
        name: 'take',
        durationFrames: 48000,
        sampleRate: 48000,
        parts: const [],
        takeId: 'take',
      );
      performance = _MockPerformanceRepository();
      when(performance.listCaptures).thenAnswer((_) async => [capture]);
      area = TakesArea(
        looper: _MockLooperRepository(),
        performance: performance,
        log: RecordingLog().sink,
      );
      addTearDown(area.close);
    });

    Future<Iterable<String>> tracks() async =>
        (await area.pedals('take', l10n))!.tracks.keys;

    test('reads the pedals of a take once', () async {
      when(() => performance.readPedals(capture))
          .thenAnswer((_) async => const [track]);

      expect(await tracks(), ['track:2']);
      expect(await tracks(), ['track:2']);
      expect(
        await area.setPedals('take', 'track:2', const PedalsAsk({}), l10n),
        isNotNull,
      );
      verify(() => performance.readPedals(capture)).called(1);
    });

    test('has those of an input that was recorded live', () async {
      when(() => performance.readPedals(capture)).thenAnswer(
        (_) async => const [track, TakeInputPedals(input: 2, pedals: [])],
      );

      expect(await tracks(), ['track:2', 'input:2']);
      final board = await area.setPedals(
        'take',
        'input:2',
        const PedalsAsk({}),
        l10n,
      );
      expect(board!.board.runs.single.chains, ['input:2']);
    });

    test('has the pedals of the take that is asked for', () async {
      final other = CaptureSummary(
        path: '${capture.path}-2',
        name: 'other',
        durationFrames: 48000,
        sampleRate: 48000,
        parts: const [],
        takeId: 'other',
      );
      when(performance.listCaptures).thenAnswer((_) async => [capture, other]);
      when(() => performance.readPedals(capture))
          .thenAnswer((_) async => const [track]);
      when(() => performance.readPedals(other)).thenAnswer(
        (_) async => const [
          TakeTrackPedals(channel: 5, lanes: [], own: [], ownLogged: true),
        ],
      );

      for (final (take, has) in [
        ('take', 'track:2'),
        ('other', 'track:5'),
        ('take', 'track:2'),
      ]) {
        expect((await area.pedals(take, l10n))!.tracks.keys, [has]);
      }
    });

    test('reads them again after they did not read', () async {
      final answers = [
        () async => throw const FileSystemException('busy'),
        () async => const <TakeSourcePedals>[],
        () async => const [track],
      ];
      when(() => performance.readPedals(capture))
          .thenAnswer((_) => answers.removeAt(0)());

      await expectLater(tracks(), throwsA(isA<FileSystemException>()));
      expect(await tracks(), isEmpty);
      expect(await tracks(), ['track:2']);
    });

    group('a remade sound', () {
      const rate = 48000;
      const total = 50 * rate;
      const recorded = TakeTrackPedals(
        channel: 2,
        lanes: [TakeLanePedals(lane: 0, input: 4, pedals: [])],
        own: [
          RecordedPedal(
            entry: {
              'type': 3,
              'params': [.1, .2, .3],
              'slotId': 'd',
            },
          ),
        ],
        ownLogged: true,
      );
      late RemadeSound sound;
      late RemadeNames names;
      final owners = <String>[];

      setUpAll(() {
        registerFallbackValue(TrackRemake(channel: 0));
        registerFallbackValue(
          const CaptureSummary(
            path: '',
            name: '',
            durationFrames: 0,
            sampleRate: rate,
            parts: [],
          ),
        );
      });

      setUp(() async {
        owners.clear();
        when(() => performance.readPedals(capture))
            .thenAnswer((_) async => const [recorded]);
        when(
          () =>
              performance.remadeSound(any(), any(), owner: any(named: 'owner')),
        ).thenAnswer((call) {
          owners.add(call.namedArguments[#owner] as String);
          return sound;
        });
        final board = await area.setPedals(
          'take',
          'track:2',
          const PedalsAsk({
            'track:2': [TakePedal('d', on: false)],
          }),
          l10n,
        );
        names = board!.sound!;
      });

      Future<RemadePiece?> piece(int number, {String? name}) =>
          area.remadePiece(
            'take',
            'track:2',
            name ?? names.played,
            number,
            deviceId: 'tablet',
          );

      test('comes in pieces of twenty seconds, the last one shorter', () async {
        sound = const RemadeSound(
          state: RemadeSoundState.ready,
          frames: total,
          total: total,
          file: '/cache/1.wav',
        );

        final pieces = [for (var i = 0; i < 4; i++) await piece(i)];
        expect(
          [for (final it in pieces) (it?.path, it?.start, it?.bytes)],
          [
            ('/cache/1.wav', 44, 20 * rate * 8),
            ('/cache/1.wav', 44 + 20 * rate * 8, 20 * rate * 8),
            ('/cache/1.wav', 44 + 40 * rate * 8, 10 * rate * 8),
            (null, null, null),
          ],
        );
      });

      test('has a piece once all of it is made', () async {
        sound = const RemadeSound(
          state: RemadeSoundState.making,
          frames: 40 * rate - 1,
          total: total,
          file: '/cache/1.wav',
        );

        expect(await piece(0), isNotNull);
        expect(await piece(1), isNull);
      });

      test('has no piece before it is begun, or with a name that nobody '
          'knows', () async {
        sound = const RemadeSound(
          state: RemadeSoundState.waiting,
          total: total,
        );

        expect(await piece(0), isNull);
        expect(owners, hasLength(1));
        expect(await piece(0, name: 'f' * 32), isNull);
        expect(owners, hasLength(1));
      });

      test('tells how far it is', () async {
        for (final (state, told) in [
          (RemadeSoundState.waiting, RemadeState.waiting),
          (RemadeSoundState.making, RemadeState.making),
          (RemadeSoundState.ready, RemadeState.ready),
          (RemadeSoundState.failed, RemadeState.failed),
          (RemadeSoundState.noRoom, RemadeState.noRoom),
        ]) {
          sound = RemadeSound(state: state, frames: 7, total: total);
          final reply = (await area.remade(
            'take',
            'track:2',
            names.played,
            deviceId: 'tablet',
          ))!;
          expect(
            (reply.state, reply.frames, reply.total, reply.sampleRate),
            (told, 7, total, 48000),
          );
        }
      });

      test('is asked for by the device, and without its mutes as by '
          'another', () async {
        sound = const RemadeSound(
          state: RemadeSoundState.waiting,
          total: total,
        );
        await piece(0);
        await piece(0, name: names.unmuted);

        expect(owners, hasLength(2));
        expect(owners.toSet(), hasLength(2));
        expect(owners.first, 'tablet');
      });
    });
  });
}
