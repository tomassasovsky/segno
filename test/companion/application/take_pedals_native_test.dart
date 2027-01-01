@Tags(['fuzz'])
library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart'
    show BuiltInEffect, FxPlacement, TrackEffectType;
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/companion/application/takes_area.dart';

import '../helpers/companion_rig.dart';

void main() {
  group('the pedals of a take, by $TakesArea over the native engine', () {
    late CompanionRig rig;

    setUp(() async => rig = await CompanionRig.boot());

    /// Ends the take and waits for its stems.
    Future<CaptureSummary> finished() async {
      await rig.performance.disarmAndFinalize();
      await rig.until(
        () => rig.performance.renderingTake == null,
        what: 'end of the stems',
      );
      return (await rig.performance.listCaptures()).first;
    }

    /// Records a take of a loop through a drive that is switched off halfway.
    Future<CaptureSummary> take() async {
      rig.looper.setTrackEffects(
        channel: 0,
        effects: [
          BuiltInEffect(type: TrackEffectType.drive, params: const [0.8, 0.3]),
        ],
      );
      await rig.record(0);
      expect(
        await rig.performance.arm(chains: rig.runtime.currentChains),
        EngineResult.ok,
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));
      rig.looper.setTrackEffectEnabled(channel: 0, index: 0, enabled: false);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      return await finished();
    }

    /// Puts [first], which is recorded, and a drive after it on the input. One
    /// on the track is off: with it the take has the track as it was heard.
    void play(BuiltInEffect first) {
      rig.looper
        ..setMonitorEffects(
          input: 0,
          effects: [
            first.copyWith(placement: FxPlacement.pre),
            BuiltInEffect(
              type: TrackEffectType.drive,
              params: const [0.2, 0.6],
            ),
          ],
        )
        ..setTrackEffects(
          channel: 0,
          effects: [BuiltInEffect(type: TrackEffectType.drive, enabled: false)],
        );
    }

    Future<RemadeReply> asked(String takeId, String name) async =>
        (await rig.bridge.remade(takeId, 'track:0', name, deviceId: 'tablet'))!;

    /// Waits for the sound [name] and reads its left channel.
    Future<Float32List> heard(String takeId, String name) async {
      var reply = await asked(takeId, name);
      final waited = Stopwatch()..start();
      while (reply.state != RemadeState.ready) {
        expect(reply.state, isIn([RemadeState.waiting, RemadeState.making]));
        if (waited.elapsed > const Duration(seconds: 10)) fail('no sound');
        await Future<void>.delayed(const Duration(milliseconds: 5));
        reply = await asked(takeId, name);
      }
      expect(reply.frames, reply.total);
      expect(reply.sampleRate, 48000);
      final piece = (await rig.bridge.remadePiece(
        takeId,
        'track:0',
        name,
        0,
        deviceId: 'tablet',
      ))!;
      // It is shorter than one piece.
      expect(piece.bytes, reply.total * 8);
      expect(
        await rig.bridge.remadePiece(
          takeId,
          'track:0',
          name,
          1,
          deviceId: 'tablet',
        ),
        isNull,
      );
      return _left(
        Uint8List.sublistView(
          File(piece.path).readAsBytesSync(),
          piece.start,
          piece.start + piece.bytes,
        ),
      );
    }

    /// That what is heard until the drive of a lane is switched off is the same
    /// when it stays on.
    Future<void> expectSameUntilPressed(CaptureSummary made) async {
      final id = made.takeId;
      final played = _left(
        Uint8List.sublistView(
          File('${made.path}/stems/heard/track0.wav').readAsBytesSync(),
          44,
        ),
      );
      final board = (await rig.bridge.takePedals(
        id,
        language: 'en',
      ))!.tracks['track:0']!;
      final [first, drive, _] = board.board.runs.single.pedals;
      final PedalPress(:frame, :slot, :on) = board.presses.single;
      expect((slot, on), (drive.slot, false));
      final stays = (await rig.bridge.setTakePedals(
        id,
        'track:0',
        PedalsAsk({
          'loop:0:0': [TakePedal(first.slot), TakePedal(drive.slot, on: true)],
        }),
        language: 'en',
      ))!;
      final driven = await heard(id, stays.sound!.played);
      expect(driven, hasLength(played.length));
      expect(
        played.take(frame).fold<double>(0, (most, v) => max(most, v.abs())),
        greaterThan(.01),
      );
      expect(_apart(driven, played, 0, frame - 512), lessThan(1e-6));
      expect(_apart(driven, played, frame, played.length), greaterThan(.01));
    }

    test('makes the sound of a drive that stays on, and of none', () async {
      final made = await take();
      final id = made.takeId;
      final played = _left(
        Uint8List.sublistView(
          File('${made.path}/stems/heard/track0.wav').readAsBytesSync(),
          44,
        ),
      );

      final board = (await rig.bridge.takePedals(
        id,
        language: 'en',
      ))!.tracks['track:0']!;
      final drive = board.board.runs.single.pedals.single;
      expect(drive.name, 'Drive');
      expect(board.knobs.pedals[drive.slot]!.on, isTrue);
      expect(board.sound, isNull);
      final PedalPress(:frame, :on) = board.presses.single;
      expect(on, isFalse);

      Future<TakeBoard> ask(List<TakePedal> pedals) async =>
          (await rig.bridge.setTakePedals(
            id,
            'track:0',
            PedalsAsk({'track:0': pedals}),
            language: 'en',
          ))!;

      final stays = await ask([TakePedal(drive.slot, on: true)]);
      expect(stays.presses, isEmpty);
      final driven = await heard(id, stays.sound!.played);
      expect(driven, hasLength(played.length));
      // The same until the foot pressed it, and another sound from there.
      expect(_apart(driven, played, 0, frame - 512), lessThan(1e-6));
      expect(
        _apart(driven, played, frame + 9600, played.length),
        greaterThan(.01),
      );

      final none = await ask([]);
      final clean = await heard(id, none.sound!.played);
      expect(_apart(clean, played, 0, frame - 512), greaterThan(.01));
      expect(
        _apart(clean, played, frame + 9600, played.length),
        lessThan(1e-3),
      );
      // Nothing was muted, so this one is the same.
      expect(
        _apart(await heard(id, none.sound!.unmuted), clean, 0, clean.length),
        0,
      );
    });

    test('plays the recording with the pedals that came with it', () async {
      play(
        BuiltInEffect(
          type: TrackEffectType.delay,
          params: const [0.05, 0.6, 0.8],
        ),
      );
      await rig.record(0);
      expect(
        await rig.performance.arm(chains: rig.runtime.currentChains),
        EngineResult.ok,
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));
      rig.looper.setLaneEffectEnabled(
        channel: 0,
        lane: 0,
        index: 1,
        enabled: false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));

      await expectSameUntilPressed(await finished());
    });

    test('puts the pedals of a cleared track on its recording once', () async {
      play(
        BuiltInEffect(type: TrackEffectType.drive, params: const [0.8, 0.3]),
      );
      expect(
        await rig.performance.arm(chains: rig.runtime.currentChains),
        EngineResult.ok,
      );
      await rig.record(0);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      rig.looper.setLaneEffectEnabled(
        channel: 0,
        lane: 0,
        index: 1,
        enabled: false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(rig.looper.clear(), EngineResult.ok);
      await rig.until(
        () => rig.looper.lastState.tracks[0].state == TrackState.empty,
        what: 'empty track',
      );

      await expectSameUntilPressed(await finished());
    });

    test('answers for what is not there', () async {
      final made = await take();
      final id = made.takeId;
      const none = PedalsAsk({'track:0': []});

      expect(await rig.bridge.takePedals('gone', language: 'en'), isNull);
      expect(
        await rig.bridge.setTakePedals('gone', 'track:0', none, language: 'en'),
        isNull,
      );
      expect(
        await rig.bridge.setTakePedals(id, 'track:5', none, language: 'en'),
        isNull,
      );
      expect((await asked(id, 'nobody')).state, RemadeState.unknown);
      expect(
        await rig.bridge.remade('gone', 'track:0', 'a', deviceId: 'tablet'),
        isNull,
      );
    });

    test('gives way to a recording', () async {
      final made = await take();
      final id = made.takeId;
      final board = (await rig.bridge.setTakePedals(
        id,
        'track:0',
        const PedalsAsk({'track:0': []}),
        language: 'en',
      ))!;
      expect(await rig.performance.arm(), EngineResult.ok);
      final name = board.sound!.played;
      expect((await asked(id, name)).state, RemadeState.waiting);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect((await asked(id, name)).state, RemadeState.waiting);
      await rig.performance.disarmAndFinalize();
      expect(await heard(id, name), isNotEmpty);
    });
  });
}

Float32List _left(Uint8List bytes) {
  final all = Float32List.sublistView(Uint8List.fromList(bytes));
  return Float32List.fromList([for (var i = 0; i < all.length; i += 2) all[i]]);
}

/// The most that [a] and [b] are apart between two frames.
double _apart(Float32List a, Float32List b, int from, int to) {
  var most = 0.0;
  for (var i = from; i < to; i++) {
    most = max(most, (a[i] - b[i]).abs());
  }
  return most;
}
