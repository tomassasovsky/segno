@Tags(['fuzz'])
library;

import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/appliance/power_off/cubit/power_cubit.dart';
import 'package:segno/appliance/power_off/power_gate.dart';
import 'package:segno/control/binding/control_value_target.dart';

import '../helpers/companion_rig.dart';

const _ok = CommandAnswer.ok();

final Matcher _okWithUndo = isA<CommandAnswer>()
    .having((answer) => answer.status, 'status', ResultStatus.ok)
    .having((answer) => answer.undo, 'undo', isNotNull);

/// A disk that fills up.
class _Disk extends FakeKeyValueStore {
  bool full = false;

  void _write() {
    if (full) throw StateError('no space');
  }

  @override
  Future<void> setString(String key, String value) async {
    _write();
    await super.setString(key, value);
  }

  @override
  Future<void> setBool(String key, {required bool value}) async {
    _write();
    await super.setBool(key, value: value);
  }

  @override
  Future<void> setDouble(String key, double value) async {
    _write();
    await super.setDouble(key, value);
  }
}

Matcher _refused(CommandReason reason) => equals(CommandAnswer.refused(reason));

void main() {
  group('the mix, over the native engine', () {
    test('a remote level is on the Mixer and survives a restart', () async {
      final rig = await CompanionRig.boot();
      expect(await rig.run(const SetTrackLevel(channel: 1, gain: .37)), _ok);
      expect(rig.track(1).gain, .37);
      await rig.until(
        // What the Mixer draws.
        () => rig.runtime.looper.state.tracks[1].volume == .37,
        what: 'level on the Mixer',
      );
      expect(await rig.run(const SetTrackPan(channel: 1, pan: -.5)), _ok);
      expect(await rig.run(const SetInputLevel(input: 1, gain: .6)), _ok);
      expect(await rig.run(const SetInputPan(input: 1, pan: .25)), _ok);
      await rig.close();

      final again = await CompanionRig.boot(
        store: rig.store,
        folder: rig.folder,
      );
      expect(again.track(1).gain, .37);
      expect(again.track(1).pan, -.5);
      expect(again.input(1).gain, .6);
      expect(again.input(1).pan, .25);
    });

    test('a drag ends on its last value while a controller sweeps another '
        'track', () async {
      final rig = await CompanionRig.boot();
      final mix = rig.runtime.mix;
      var sweeping = true;
      Future<void> sweep(int offset) async {
        for (var i = offset; sweeping; i++) {
          await mix.setControllerValues({
            const TrackVolumeTarget(0): (i % 50) / 50,
          });
        }
      }

      // Two of them, so that one always waits behind the other.
      final sweeps = [sweep(0), sweep(25)];
      final answers = <Future<CommandAnswer>>[];
      for (var i = 1; i <= 20; i++) {
        answers.add(rig.run(SetTrackLevel(channel: 1, gain: i / 10)));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      sweeping = false;
      final ended = await Future.wait(answers);
      await Future.wait(sweeps);

      expect(ended.last, _ok);
      expect(ended, everyElement(anyOf(_ok, _refused(CommandReason.replaced))));
      expect(ended, contains(_refused(CommandReason.replaced)));
      expect(rig.track(1).gain, 2);
      expect(mix.durableSnapshot.trackLevels[1], 2);
      expect(rig.notices, isEmpty);
    });

    test('mutes both inputs of a pair, or neither', () async {
      final rig = await CompanionRig.boot();
      expect(
        (await rig.runtime.mix.setInputPair(input: 0, paired: true)).isOk,
        isTrue,
      );
      expect(rig.input(0).pair, isTrue);
      expect(
        rig.bridge
            .view(boards: const {}, language: 'en', shelf: false)
            .containsKey(StateKeys.input(1)),
        isFalse,
      );

      rig.engine.refusedMute = 1;
      expect(
        await rig.run(const SetInputMute(input: 0, muted: true)),
        _refused(CommandReason.notReady),
      );
      expect(rig.looper.monitorMuted(0), isFalse);
      expect(rig.looper.monitorMuted(1), isFalse);
      expect(await rig.settings.loadMonitorMute(0), isFalse);

      rig.engine.refusedMute = null;
      expect(await rig.run(const SetInputMute(input: 0, muted: true)), _ok);
      expect(rig.input(0).muted, isTrue);
      expect(rig.looper.monitorMuted(1), isTrue);
      expect(await rig.settings.loadMonitorMute(0), isTrue);
      expect(await rig.settings.loadMonitorMute(1), isTrue);
    });

    test('a pair is turned as one, and pans by its balance', () async {
      final rig = await CompanionRig.boot();
      await rig.runtime.mix.setInputPair(input: 2, paired: true);

      expect(await rig.run(const SetInputLevel(input: 2, gain: .4)), _ok);
      expect(rig.looper.monitorVolume(2), .4);
      expect(rig.looper.monitorVolume(3), .4);
      expect(await rig.run(const SetInputPan(input: 2, pan: .5)), _ok);
      expect(rig.looper.mixSettingsSnapshot.inputSetup.balanceOf(2), .5);
      expect(rig.input(2).pan, .5);
      // The right side is no input of its own.
      expect(
        await rig.run(const SetInputLevel(input: 3, gain: .4)),
        _refused(CommandReason.notFound),
      );
    });

    test('records and stops recording an input to a track', () async {
      final rig = await CompanionRig.boot();
      await rig.runtime.mix.setInputPair(input: 2, paired: true);
      SetInputRecords records({required bool on}) =>
          SetInputRecords(input: 2, channel: 1, on: on);

      expect(await rig.run(records(on: true)), _ok);
      expect(rig.track(1).inputs, contains(2));
      expect(rig.track(1).inputs, isNot(contains(3)));
      expect(await rig.run(records(on: false)), _ok);
      expect(rig.track(1).inputs, isNot(contains(2)));
      expect(rig.notices, isEmpty);
    });

    test('has no room for more inputs than a track takes', () async {
      final rig = await CompanionRig.boot(inputs: kMaxLanes + 1);
      SetInputRecords records(int input) =>
          SetInputRecords(input: input, channel: 0, on: true);
      for (var input = 0; input < kMaxLanes; input++) {
        expect(await rig.run(records(input)), _ok);
      }
      expect(await rig.run(records(kMaxLanes)), _refused(CommandReason.noRoom));
      expect(rig.track(0).inputs, hasLength(kMaxLanes));
      expect(rig.notices, isEmpty);
    });

    test('says when something cannot be saved', () async {
      final disk = _Disk();
      final rig = await CompanionRig.boot(store: disk);
      disk.full = true;
      // Nothing changes when a level cannot be saved.
      expect(
        await rig.run(const SetTrackLevel(channel: 0, gain: .5)),
        const CommandAnswer.failed(CommandReason.notSaved),
      );
      expect(rig.track(0).gain, 1);
      // These are heard all the same.
      const unsaved = CommandAnswer.ok(reason: CommandReason.notSaved);
      expect(await rig.run(const SetInputMute(input: 0, muted: true)), unsaved);
      expect(rig.input(0).muted, isTrue);
      expect(await rig.run(const SetTempo(96)), unsaved);
      expect(rig.transport.bpm, 96);
      disk.full = false;
      expect(await rig.run(const SetInputMute(input: 0, muted: false)), _ok);
    });

    test('mutes a track before it answers', () async {
      final rig = await CompanionRig.boot();
      await rig.record(0);

      expect(await rig.run(const SetTrackMute(channel: 0, muted: true)), _ok);
      expect(rig.track(0).muted, isTrue);
      expect(rig.track(0).parked, isFalse);
      expect(rig.track(0).state, TrackState.playing);
      expect(await rig.run(const SetTrackMute(channel: 0, muted: false)), _ok);
      expect(rig.track(0).muted, isFalse);
    });

    test('does not mute a recording track, and the take goes on', () async {
      final rig = await CompanionRig.boot();
      await rig.startTake(0);

      expect(
        await rig.run(const SetTrackMute(channel: 0, muted: true)),
        _refused(CommandReason.wouldInterrupt),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(rig.track(0).state, TrackState.recording);
      expect(rig.track(0).muted, isFalse);
    });

    test('tells nobody at the console about a refused command', () async {
      final rig = await CompanionRig.boot();
      final refusals = <EngineResult>[];
      final heard = rig.looper.mixSettingsFailures.listen(refusals.add);
      addTearDown(heard.cancel);
      await rig.startTake(0);

      for (final (command, reason) in [
        (const SetTrackLevel(channel: 1, gain: 2.1), CommandReason.invalid),
        (
          const SetTrackLevel(channel: 1, gain: double.nan),
          CommandReason.invalid,
        ),
        (const SetTrackLevel(channel: 8, gain: 1), CommandReason.notFound),
        (const SetTrackPan(channel: 1, pan: -1.1), CommandReason.invalid),
        (const SetTrackMute(channel: -1, muted: true), CommandReason.notFound),
        (const SetInputLevel(input: 0, gain: 1.1), CommandReason.invalid),
        (const SetInputLevel(input: 4, gain: 1), CommandReason.notFound),
        (
          const SetInputPan(input: 0, pan: double.infinity),
          CommandReason.invalid,
        ),
        (const SetInputMute(input: 40, muted: true), CommandReason.notFound),
        // Its inputs are locked while it records.
        (
          const SetInputRecords(input: 1, channel: 0, on: true),
          CommandReason.locked,
        ),
        (
          const SetInputRecords(input: 9, channel: 1, on: true),
          CommandReason.notFound,
        ),
        (const SetTempo(29.9), CommandReason.invalid),
      ]) {
        expect(await rig.run(command), _refused(reason), reason: '$command');
      }
      expect(rig.notices, isEmpty);
      expect(refusals, isEmpty);
      expect(rig.log.lines, isEmpty);
    });

    test('sets the tempo until a take holds it', () async {
      final rig = await CompanionRig.boot();
      expect(await rig.run(const SetTempo(96)), _ok);
      expect(rig.transport.bpm, 96);
      expect(await rig.settings.loadTempoBpm(), 96);
      // As it was before the first one.
      expect(await rig.run(const SetTempo(0)), _ok);
      expect(rig.transport.bpm, 0);
      expect(await rig.settings.loadTempoBpm(), 0);
      expect(await rig.run(const SetTempo(96)), _ok);

      await rig.startTake(0);
      expect(rig.transport.tempoLocked, isTrue);
      expect(
        await rig.run(const SetTempo(120)),
        _refused(CommandReason.locked),
      );
      expect(rig.transport.bpm, 96);
      expect(rig.notices, isEmpty);
    });

    test('reads a loop as twice and as half its bars', () async {
      final rig = await CompanionRig.boot();
      expect(rig.transport.canHalve, isFalse);
      expect(rig.transport.canDouble, isFalse);
      expect(
        await rig.run(const ScaleLoopBars(twice: true)),
        _refused(CommandReason.notReady),
      );

      await rig.record(0, length: const Duration(seconds: 2));
      await rig.until(() => rig.transport.canDouble, what: 'tempo of the loop');
      final TransportInfo(:bpm, :loopBars) = rig.transport;

      expect(await rig.run(const ScaleLoopBars(twice: true)), _okWithUndo);
      expect(rig.transport.loopBars, loopBars * 2);
      expect(rig.transport.bpm, closeTo(bpm * 2, .01));
      expect(rig.transport.canHalve, isTrue);

      expect(await rig.run(const ScaleLoopBars(twice: false)), _okWithUndo);
      expect(rig.transport.loopBars, loopBars);
      expect(rig.transport.bpm, closeTo(bpm, .01));
    });

    test('two quick ones go by each other', () async {
      final rig = await CompanionRig.boot();
      await rig.record(0, length: const Duration(seconds: 2));
      await rig.until(() => rig.transport.canDouble, what: 'tempo of the loop');
      final TransportInfo(:bpm, :loopBars) = rig.transport;

      expect(
        await Future.wait([
          rig.run(const ScaleLoopBars(twice: true)),
          rig.run(const ScaleLoopBars(twice: false)),
        ]),
        [_okWithUndo, _okWithUndo],
      );
      expect(rig.transport.loopBars, loopBars);
      expect(rig.transport.bpm, closeTo(bpm, .01));
    });

    test('takes the bars back, but not those of another loop', () async {
      final rig = await CompanionRig.boot();
      await rig.record(0, length: const Duration(seconds: 2));
      await rig.until(() => rig.transport.canDouble, what: 'tempo of the loop');
      final TransportInfo(:bpm, :loopBars) = rig.transport;

      final done = await rig.run(const ScaleLoopBars(twice: true));
      expect(await rig.run(UndoEdit(done.undo!)), _ok);
      expect(rig.transport.loopBars, loopBars);
      expect(rig.transport.bpm, closeTo(bpm, .01));

      final twice = await rig.run(const ScaleLoopBars(twice: true));
      // Someone else reads it as half since.
      expect(await rig.run(const ScaleLoopBars(twice: false)), _okWithUndo);
      expect(
        await rig.run(UndoEdit(twice.undo!)),
        _refused(CommandReason.notFound),
      );
      expect(rig.transport.loopBars, loopBars);

      final old = await rig.run(const ScaleLoopBars(twice: true));
      rig.looper.clear();
      await rig.until(() => rig.transport.loopBars == 0, what: 'cleared loop');
      await rig.record(0, length: const Duration(seconds: 3));
      await rig.until(() => rig.transport.loopBars > 0, what: 'another loop');
      final another = rig.transport;
      expect(
        await rig.run(UndoEdit(old.undo!)),
        _refused(CommandReason.notFound),
      );
      expect(rig.transport.loopBars, another.loopBars);
      expect(rig.transport.bpm, another.bpm);
    });

    test('loops do not let go of their tempo', () async {
      final rig = await CompanionRig.boot();
      await rig.record(0, length: const Duration(seconds: 2));
      await rig.until(() => rig.transport.bpm > 0, what: 'tempo of the loop');
      final bpm = rig.transport.bpm;

      expect(await rig.run(const SetTempo(0)), _refused(CommandReason.locked));
      expect(rig.transport.bpm, bpm);
    });
  });

  test('takes no first tempo while the audio is stopped', () async {
    final rig = await CompanionRig.boot();
    rig.looper.stopEngine();
    // It could not be taken back.
    expect(
      await rig.run(const SetTempo(120)),
      _refused(CommandReason.notReady),
    );
    expect(await rig.settings.loadTempoBpm(), isNot(120));
  });

  group('Play and Stop, over the native engine', () {
    test('Stop leaves a first take alone', () async {
      final rig = await CompanionRig.boot();
      await rig.startTake(0);
      await rig.until(() => rig.transport.playing, what: 'take shown');
      expect(rig.transport.canStop, isFalse);

      expect(
        await rig.run(const Stop()),
        _refused(CommandReason.wouldInterrupt),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(rig.track(0).state, TrackState.recording);
    });

    test('Stop ends the loops beside a first take', () async {
      final rig = await CompanionRig.boot();
      await rig.record(0);
      await rig.startTake(1);
      await rig.until(
        () => rig.track(1).state == TrackState.recording,
        what: 'take shown',
      );
      expect(rig.transport.canStop, isTrue);

      expect(await rig.run(const Stop()), _ok);
      expect(rig.track(0).state, TrackState.stopped);
      expect(rig.track(1).state, TrackState.recording);
      expect(rig.transport.playing, isTrue);
      expect(rig.transport.canStop, isFalse);
    });

    test('Stop calls off a start that waits for the top of the loop', () async {
      final rig = await CompanionRig.boot();
      await rig.record(0, length: const Duration(milliseconds: 1500));
      await rig.record(1);
      expect(rig.looper.stopTrack(channel: 1), EngineResult.ok);
      await rig.until(
        () => rig.track(1).state == TrackState.stopped,
        what: 'track stopped',
      );
      expect(rig.looper.play(channel: 1, aligned: true), EngineResult.ok);
      expect(rig.looper.stopTrack(), EngineResult.ok);
      await rig.until(
        () =>
            rig.track(0).state == TrackState.stopped &&
            rig.looper.lastState.tracks[1].waitsToStart,
        what: 'start that waits alone',
      );
      expect(rig.transport.playing, isTrue);
      expect(rig.transport.canStop, isTrue);

      expect(await rig.run(const Stop()), _ok);
      expect(rig.looper.lastState.tracks[1].waitsToStart, isFalse);
      expect(rig.transport.playing, isFalse);
    });

    test('Stop reaches a start that waits since the last poll', () async {
      final rig = await CompanionRig.boot();
      await rig.record(0, length: const Duration(milliseconds: 1500));
      await rig.record(1);
      expect(rig.looper.stopTrack(channel: 1), EngineResult.ok);
      await rig.until(
        () => rig.track(1).state == TrackState.stopped,
        what: 'track stopped',
      );
      expect(rig.looper.play(channel: 1, aligned: true), EngineResult.ok);
      // The engine has it, and the console has not heard of it.
      rig.engine.pump(frames: 0);
      expect(rig.looper.state.tracks[1].waitsToStart, isTrue);
      expect(rig.looper.lastState.tracks[1].waitsToStart, isFalse);

      expect(await rig.run(const Stop()), _ok);
      expect(rig.looper.state.tracks[1].waitsToStart, isFalse);
      expect(rig.transport.playing, isFalse);
    });

    test('Stop ends a count-in', () async {
      final rig = await CompanionRig.boot();
      expect(await rig.run(const SetTempo(60)), _ok);
      expect(
        (await rig.runtime.tempo.recordStartControl.setCountInBars(1)).isOk,
        isTrue,
      );
      expect(rig.looper.record(), EngineResult.ok);
      await rig.until(() => rig.transport.countingIn, what: 'count-in');
      expect(rig.transport.playing, isTrue);
      expect(rig.transport.canStop, isTrue);

      expect(await rig.run(const Stop()), _ok);
      expect(rig.transport.countingIn, isFalse);
      expect(rig.transport.playing, isFalse);
      expect(rig.track(0).state, TrackState.empty);
    });

    test('stops the loops and brings them back', () async {
      final rig = await CompanionRig.boot();
      expect(await rig.run(const Play()), _refused(CommandReason.notReady));
      expect(await rig.run(const Stop()), _ok);
      await rig.record(0);

      expect(await rig.run(const Stop()), _ok);
      expect(rig.track(0).state, TrackState.stopped);
      expect(rig.transport.playing, isFalse);
      expect(rig.transport.canPlay, isTrue);

      rig.locked = true;
      expect(rig.transport.canPlay, isFalse);
      expect(await rig.run(const Play()), _refused(CommandReason.notReady));
      rig.locked = false;

      expect(await rig.run(const Play()), _ok);
      expect(rig.track(0).state, TrackState.playing);
      expect(rig.transport.canPlay, isFalse);
    });
  });

  group('edits that wait, over the native engine', () {
    Future<Completer<void>> hold(CompanionRig rig) async {
      final work = Completer<void>();
      unawaited(rig.runtime.mix.runExclusive(() => work.future));
      addTearDown(() {
        if (!work.isCompleted) work.complete();
      });
      expect(rig.runtime.mix.acceptingEdits, isFalse);
      return work;
    }

    test('only the newest edit of a control goes in', () async {
      final rig = await CompanionRig.boot();
      final work = await hold(rig);

      final first = rig.run(const SetTrackLevel(channel: 0, gain: .1));
      final pan = rig.run(const SetTrackPan(channel: 0, pan: .5));
      final last = rig.run(const SetTrackLevel(channel: 0, gain: .2));
      expect(await first, _refused(CommandReason.replaced));
      expect(rig.track(0).gain, 1);
      work.complete();
      expect(await last, _ok);
      expect(await pan, _ok);
      expect(rig.track(0).gain, .2);
      expect(rig.track(0).pan, .5);
      expect(rig.notices, isEmpty);
    });

    test('an edit that can no longer be done is refused', () async {
      final rig = await CompanionRig.boot();
      final work = await hold(rig);

      final records = rig.run(
        const SetInputRecords(input: 1, channel: 0, on: true),
      );
      await rig.startTake(0);
      work.complete();
      expect(await records, _refused(CommandReason.locked));
      expect(rig.notices, isEmpty);
    });

    test('one that breaks fails alone', () async {
      final rig = await CompanionRig.boot();
      var work = await hold(rig);
      // Once both have passed the check on arrival, and the mix owner is done
      // with its own work.
      unawaited(
        rig.runtime.mix.exclusiveSettled.then((_) => rig.engine.broken = true),
      );
      final records = rig.run(
        const SetInputRecords(input: 1, channel: 0, on: true),
      );
      final level = rig.run(const SetTrackLevel(channel: 0, gain: .1));
      work.complete();
      expect(await records, const CommandAnswer.failed());
      rig.engine.broken = false;
      await level;

      // And the ones after it still go in.
      work = await hold(rig);
      final later = rig.run(const SetTrackLevel(channel: 0, gain: .2));
      work.complete();
      expect(await later, _ok);
      expect(rig.track(0).gain, .2);
    });

    test('a session that loads refuses them at once', () async {
      final rig = await CompanionRig.boot();
      await hold(rig);

      final level = rig.run(const SetTrackLevel(channel: 0, gain: .1));
      rig.runtime.fxPersistence.reserveSessionLoad();
      addTearDown(rig.runtime.fxPersistence.cancelSessionLoad);
      expect(await level, _refused(CommandReason.sessionBusy));
      expect(rig.shown<RigInfo>(StateKeys.rig).busy, isTrue);
      for (final command in [
        const SetTrackLevel(channel: 0, gain: .1),
        const SetTrackMute(channel: 0, muted: true),
        const SetTempo(90),
        const Play(),
      ]) {
        expect(await rig.run(command), _refused(CommandReason.sessionBusy));
      }
    });

    test('are refused once the console shuts down', () async {
      final rig = await CompanionRig.boot();
      final work = await hold(rig);
      const edit = SetTrackLevel(channel: 0, gain: .1);
      final waiting = rig.run(edit);

      // The transport stops and the settings go to the disk.
      rig.runtime.power.shutDown(
        const PowerSnapshot(),
        save: () async => throw StateError('full'),
      );
      expect(rig.runtime.power.state.phase, PowerPhase.saving);
      expect(await rig.run(edit), _refused(CommandReason.notReady));
      work.complete();
      expect(await waiting, _refused(CommandReason.notReady));

      // It failed, and the player stays on.
      await rig.until(
        () => rig.runtime.power.state.phase == PowerPhase.saveFailed,
        what: 'failure',
      );
      rig.runtime.power.dismiss();
      expect(await rig.run(edit), _ok);
    });

    test('closing the bridge refuses them', () async {
      final rig = await CompanionRig.boot();
      await hold(rig);

      final level = rig.run(const SetTrackLevel(channel: 0, gain: .1));
      await rig.bridge.close();
      expect(await level, _refused(CommandReason.notReady));
    });
  });

  group('the live part, over the native engine', () {
    test('shows a loop, its level and where it is', () async {
      final rig = await CompanionRig.boot();
      expect(rig.bridge.anchors(), isNull);
      expect(rig.bridge.wave(0), isNull);
      const length = Duration(seconds: 1);
      await rig.record(0, length: length);
      await rig.until(
        () => rig.bridge.levels().tracks[0] > 0,
        what: 'level of the loop',
      );

      final playing = rig.bridge.anchors()!;
      final track = playing.tracks[0]!;
      expect(playing.tracks.keys, [0]);
      expect(track.running, isTrue);
      expect(track.reversed, isFalse);
      expect(track.lapMicros, closeTo(length.inMicroseconds, 200000));
      expect(playing.loop!.lapMicros, track.lapMicros);
      expect(playing.loop!.running, isTrue);

      final wave = rig.bridge.wave(0)!;
      expect(wave.peaks, isNotEmpty);
      // The input was at a half all along.
      expect(wave.peaks.reduce((a, b) => a > b ? a : b), closeTo(128, 8));

      expect(await rig.run(const Stop()), _ok);
      await rig.until(
        () => rig.bridge.anchors()?.tracks[0]?.running == false,
        what: 'anchor of the stop',
      );
      // Nothing moves, so nothing is said.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(rig.bridge.anchors(), isNull);
    });

    test('follows a reversed loop backwards', () async {
      final rig = await CompanionRig.boot();
      await rig.record(0, length: const Duration(seconds: 2));
      expect(await rig.looper.toggleReverse(channel: 0), EngineResult.ok);
      late LoopAnchor said;
      await rig.until(() {
        final anchor = rig.bridge.anchors()?.tracks[0];
        if (anchor == null || !anchor.reversed) return false;
        said = anchor;
        return true;
      }, what: 'anchor of the turn');

      final at = rig.looper.playhead.track(0);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final moved = (at - rig.looper.playhead.track(0)) % 1;
      // Down by some 5% of the round, and by far less than half of it.
      expect(moved, inExclusiveRange(0, .5));
      expect(said.positionAt(said.at + 100000), isNot(said.position));
      expect(
        (said.position - said.positionAt(said.at + 100000)) % 1,
        closeTo(.05, .02),
      );
    });

    test('hears an input', () async {
      final rig = await CompanionRig.boot();
      rig.sound = .5;
      await rig.until(
        () => rig.bridge.levels().inputs[1] == 128,
        what: 'level of the input',
      );
      expect(rig.bridge.levels().inputs.keys, [0, 1, 2, 3]);
    });
  });
}
