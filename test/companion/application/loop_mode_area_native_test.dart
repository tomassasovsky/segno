@Tags(['fuzz'])
library;

import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart'
    show EngineResult, LengthEdit, RenderTailRule, SelectedRender;
import 'package:segno/companion/application/loop_mode_area.dart';

import '../helpers/companion_rig.dart';
import '../helpers/full_disk.dart';

extension on CompanionRig {
  LoopModesInfo get modes => shown(StateKeys.loopModes);

  LooperMode get mode => shown<RigInfo>(StateKeys.rig).mode;

  List<TrackState> get two => [track(0).state, track(1).state];

  /// Two loops of other lengths play in Free.
  Future<void> playTwo() async {
    expect(await run(const SetLoopMode(LooperMode.free)), _done);
    await record(0, length: const Duration(milliseconds: 600));
    await record(1);
    await until(() => modes.lengths.length == 2, what: 'the lengths');
  }

  Future<void> stop() async {
    expect(await run(const Stop()), _done);
    await until(
      () => two.every((state) => state != TrackState.playing),
      what: 'the end of the loops',
    );
  }
}

const _done = CommandAnswer.ok();
const _interrupts = CommandAnswer.refused(CommandReason.wouldInterrupt);
const _locked = CommandAnswer.refused(CommandReason.locked);

void main() {
  group('$LoopModeArea over the native engine', () {
    test('switches to each mode, and it is the same after a restart', () async {
      final rig = await CompanionRig.boot();

      for (final mode in LooperMode.values.reversed) {
        expect(await rig.run(SetLoopMode(mode)), _done);
        expect(rig.mode, mode);
        expect(rig.modes.switches, {
          for (final other in LooperMode.values)
            if (other != mode) other: const ModeSwitch(),
        });
      }
      expect(await rig.run(const SetLoopMode(LooperMode.band)), _done);
      await rig.close();

      final again = await CompanionRig.boot(
        store: rig.store,
        folder: rig.folder,
      );
      await again.until(() => again.mode == LooperMode.band, what: 'the mode');
    });

    test('stops loops only when the player agreed', () async {
      final rig = await CompanionRig.boot();
      await rig.playTwo();
      const stops = ModeSwitch(stops: true);
      expect(rig.modes.switches[LooperMode.song], stops);

      expect(await rig.run(const SetLoopMode(LooperMode.song)), _interrupts);
      expect(rig.mode, LooperMode.free);
      expect(rig.two, everyElement(TrackState.playing));

      expect(
        await rig.run(const SetLoopMode(LooperMode.song, agreed: stops)),
        _done,
      );
      expect(rig.mode, LooperMode.song);
      await rig.until(
        () => rig.two.every((state) => state == TrackState.stopped),
        what: 'the end of the loops',
      );
    });

    test('clears only the loops that the player agreed to, and brings them '
        'back with the mode', () async {
      final rig = await CompanionRig.boot();
      await rig.playTwo();
      final needed = rig.modes.switches[LooperMode.multi]!;
      expect(needed.stops, isTrue);
      expect(needed.clears, hasLength(1));
      final cleared = needed.clears.single;

      for (final agreed in [
        const ModeSwitch(),
        const ModeSwitch(stops: true),
        ModeSwitch(stops: true, clears: {1 - cleared}),
        ModeSwitch(clears: needed.clears),
      ]) {
        expect(
          await rig.run(SetLoopMode(LooperMode.multi, agreed: agreed)),
          _interrupts,
          reason: '$agreed',
        );
      }
      expect(rig.two, everyElement(TrackState.playing));

      final answer = await rig.run(
        SetLoopMode(LooperMode.multi, agreed: needed),
      );
      expect(answer.status, ResultStatus.ok);
      expect(rig.mode, LooperMode.multi);
      expect(rig.modes.lengths.keys, [1 - cleared]);

      expect(await rig.run(UndoEdit(answer.undo!)), _done);
      expect(rig.mode, LooperMode.free);
      await rig.until(
        () => rig.modes.lengths.length == 2,
        what: 'the loop that was cleared',
      );
    });

    test('clears a loop once a change of its length is in, and brings that '
        'back', () async {
      final rig = await CompanionRig.boot();
      await rig.playTwo();
      final needed = rig.modes.switches[LooperMode.multi]!;
      final channel = needed.clears.single;
      final before = rig.looper.state.tracks[channel].lengthFrames;

      final edit = rig.looper.editLength(
        channel: channel,
        edit: LengthEdit.doubled,
      );
      final answer = await rig.run(
        SetLoopMode(LooperMode.multi, agreed: needed),
      );
      expect(await edit, EngineResult.ok);
      expect(answer.status, ResultStatus.ok);
      expect(rig.modes.lengths, hasLength(1));

      expect(await rig.run(UndoEdit(answer.undo!)), _done);
      await rig.until(
        () => rig.looper.state.tracks[channel].lengthFrames == before * 2,
        what: 'the longer loop',
      );
    });

    test('waits for a bounce that is on its way', () async {
      final rig = await CompanionRig.boot();
      await rig.playTwo();
      final bounce = rig.looper.bounce(
        const SelectedRender(sources: {0}, tails: RenderTailRule.cut),
        destination: 2,
        keepSources: true,
      );
      expect((await bounce.run!.outcome).landed, isTrue);
      await rig.until(() => rig.modes.lengths.length == 3, what: 'its loop');

      final undone = rig.looper.undoBounce(channel: 2);
      final answer = await rig.run(
        const SetLoopMode(
          LooperMode.multi,
          agreed: ModeSwitch(stops: true, clears: {0, 1, 2}),
        ),
      );
      expect(await undone, EngineResult.ok);
      expect(answer.status, ResultStatus.ok);
      expect(rig.modes.lengths, hasLength(1));

      expect(await rig.run(UndoEdit(answer.undo!)), _done);
      await rig.until(
        () => rig.modes.lengths.keys.toSet().containsAll({0, 1}),
        what: 'the loop that was cleared',
      );
    });

    test('brings nothing back while loops play, or after a later clear or '
        'take', () async {
      final rig = await CompanionRig.boot();
      await rig.playTwo();
      await rig.stop();
      final needed = rig.modes.switches[LooperMode.multi]!;
      expect(needed.stops, isFalse);
      final other = 1 - needed.clears.single;
      final answer = await rig.run(
        SetLoopMode(LooperMode.multi, agreed: needed),
      );
      final back = UndoEdit(answer.undo!);

      expect(await rig.run(const Play()), _done);
      await rig.until(
        () => rig.track(other).state == TrackState.playing,
        what: 'the other loop',
      );
      expect(await rig.run(back), _interrupts);
      expect(rig.mode, LooperMode.multi);

      expect(rig.looper.clear(channel: other), EngineResult.ok);
      await rig.until(() => rig.modes.lengths.isEmpty, what: 'the clear');
      expect(
        await rig.run(back),
        const CommandAnswer.refused(CommandReason.notFound),
      );
      expect(rig.mode, LooperMode.multi);
    });

    test('waits for the end of a take', () async {
      final rig = await CompanionRig.boot();
      await rig.startTake(0);

      expect(
        await rig.run(
          const SetLoopMode(
            LooperMode.free,
            agreed: ModeSwitch(stops: true, clears: {0}),
          ),
        ),
        _locked,
      );
      await rig.until(
        () => rig.track(0).state == TrackState.recording,
        what: 'the take on the phone',
      );
      expect(rig.modes.lengths, isEmpty);
    });

    for (final plays in const [true, false]) {
      test('a mode that cannot be saved clears nothing while loops '
          '${plays ? 'play' : 'are stopped'}', () async {
        final disk = FullDisk();
        final rig = await CompanionRig.boot(store: disk);
        await rig.playTwo();
        if (!plays) await rig.stop();
        disk.full = true;

        expect(
          await rig.run(
            SetLoopMode(
              LooperMode.multi,
              agreed: rig.modes.switches[LooperMode.multi]!,
            ),
          ),
          const CommandAnswer.failed(CommandReason.notSaved),
        );

        // The clear was on its way at first, with both loops still there.
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(rig.mode, LooperMode.free);
        expect(rig.modes.lengths, hasLength(2));
      });
    }

    test('a mode that cannot be saved leaves a later clear alone', () async {
      final disk = FullDisk();
      final rig = await CompanionRig.boot(store: disk);
      await rig.playTwo();
      await rig.stop();
      final needed = rig.modes.switches[LooperMode.multi]!;
      final other = {0, 1}.difference(needed.clears).single;
      final saved = Completer<void>();
      disk.ready = saved.future;

      final answer = rig.run(SetLoopMode(LooperMode.multi, agreed: needed));
      await rig.until(() => rig.modes.lengths.length == 1, what: 'the clear');
      expect(rig.looper.clear(channel: other), EngineResult.ok);
      await rig.until(() => rig.modes.lengths.isEmpty, what: 'the later clear');
      saved.completeError(StateError('no space'));

      expect(await answer, const CommandAnswer.failed(CommandReason.notSaved));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(rig.modes.lengths, isEmpty);
    });

    test('an undo brings back no other loop than the one it cleared', () async {
      final rig = await CompanionRig.boot();
      await rig.playTwo();
      await rig.stop();
      final needed = rig.modes.switches[LooperMode.multi]!;
      final channel = needed.clears.single;
      final answer = await rig.run(
        SetLoopMode(LooperMode.multi, agreed: needed),
      );

      await rig.record(channel);
      expect(rig.looper.clear(channel: channel), EngineResult.ok);
      await rig.until(() => rig.modes.lengths.length == 1, what: 'the clear');
      await rig.stop();

      expect(
        await rig.run(UndoEdit(answer.undo!)),
        const CommandAnswer.refused(CommandReason.notFound),
      );
      expect(rig.mode, LooperMode.multi);
      expect(rig.modes.lengths, hasLength(1));
    });

    test('leaves a count-in alone', () async {
      final rig = await CompanionRig.boot();
      expect(await rig.run(const SetTempo(30)), _done);
      expect(
        await rig.run(const SetTakeStart(countIn: 4, onSound: false)),
        _done,
      );
      bool counts() => rig.looper.state.transport.countingIn;
      expect(rig.looper.record(), EngineResult.ok);
      await rig.until(counts, what: 'count-in');

      expect(await rig.run(const SetLoopMode(LooperMode.free)), _locked);

      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(counts(), isTrue);
      expect(rig.mode, LooperMode.multi);
    });

    test('moves the timing to another recorded track', () async {
      final rig = await CompanionRig.boot();
      await rig.record(0);
      expect(rig.modes.sources, isEmpty);
      expect(
        await rig.run(const SetTimingSource(0)),
        const CommandAnswer.refused(CommandReason.notFound),
      );
      await rig.record(1);
      expect(
        await rig.run(
          const SetLoopMode(LooperMode.sync, agreed: ModeSwitch(stops: true)),
        ),
        _done,
      );
      expect(rig.modes.source, 0);
      expect(rig.modes.sources, {0: false, 1: false});

      expect(await rig.run(const Play()), _done);
      await rig.until(() => rig.modes.sources[1] ?? false, what: 'the loops');
      expect(await rig.run(const SetTimingSource(1)), _interrupts);
      expect(rig.modes.source, 0);

      expect(await rig.run(const SetTimingSource(1, stops: true)), _done);
      expect(rig.modes.source, 1);
      expect(
        await rig.run(const SetTimingSource(5)),
        const CommandAnswer.refused(CommandReason.notFound),
      );
      await rig.startTake(2);
      expect(await rig.run(const SetTimingSource(0, stops: true)), _locked);
    });

    test('has no timing source while the chosen track is empty', () async {
      final rig = await CompanionRig.boot();
      await rig.record(0);
      await rig.record(1);
      expect(
        await rig.run(
          const SetLoopMode(LooperMode.sync, agreed: ModeSwitch(stops: true)),
        ),
        _done,
      );
      expect(rig.modes.source, 0);

      expect(rig.looper.clear(), EngineResult.ok);
      await rig.until(() => rig.modes.sources.length == 1, what: 'the clear');
      expect(rig.modes.source, isNull);

      expect(await rig.run(const SetTimingSource(1)), _done);
      expect(rig.modes.source, 1);
    });

    test('marks the rhythm tracks, and they are the same after a '
        'restart', () async {
      final rig = await CompanionRig.boot();
      final first = rig.modes.rhythm;

      for (final channel in [1, 2]) {
        expect(
          await rig.run(SetRhythmTrack(channel: channel, rhythm: true)),
          _done,
        );
      }
      expect(
        await rig.run(const SetRhythmTrack(channel: 1, rhythm: false)),
        _done,
      );
      expect(rig.modes.rhythm, {
        ...first.difference({1}),
        2,
      });
      expect(
        await rig.run(const SetRhythmTrack(channel: 8, rhythm: true)),
        const CommandAnswer.refused(CommandReason.notFound),
      );
      final set = rig.modes.rhythm;
      await rig.close();

      final again = await CompanionRig.boot(
        store: rig.store,
        folder: rig.folder,
      );
      await again.until(
        () => again.modes.rhythm.containsAll(set),
        what: 'the rhythm tracks',
      );
    });

    test('a rhythm track that cannot be saved stays as it was', () async {
      final disk = FullDisk();
      final rig = await CompanionRig.boot(store: disk);
      final first = rig.modes.rhythm;
      disk.full = true;

      expect(
        await rig.run(const SetRhythmTrack(channel: 3, rhythm: true)),
        const CommandAnswer.failed(CommandReason.notSaved),
      );

      expect(rig.modes.rhythm, first);
    });
  });
}
