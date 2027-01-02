@Tags(['fuzz'])
library;

import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/companion/application/loop_area.dart';
import 'package:segno/looper/model/owned_setting.dart';

import '../helpers/companion_rig.dart';
import '../helpers/full_disk.dart';

extension on CompanionRig {
  RecordingInfo get recording => shown(StateKeys.recording);

  /// Leaves Multi, where all tracks are as long.
  Future<void> free() async {
    final outcome = await runtime.record.setLooperMode(LooperMode.free);
    expect(outcome.isOk, isTrue);
  }
}

Matcher _refused(CommandReason reason) => equals(CommandAnswer.refused(reason));

const _done = CommandAnswer.ok();

void main() {
  group('$LoopArea, over the native engine', () {
    test('shows how a console records that nobody set', () async {
      final rig = await CompanionRig.boot();

      expect(
        rig.recording,
        isA<RecordingInfo>()
            .having((info) => info.ownTimings, 'ownTimings', isEmpty)
            .having((info) => info.countIn, 'countIn', 1)
            .having((info) => info.onSound, 'onSound', isFalse)
            .having((info) => info.overdubs, 'overdubs', isFalse)
            .having((info) => info.bars, 'bars', 0)
            .having((info) => info.ownBars, 'ownBars', isEmpty)
            .having((info) => info.fade, 'fade', 0)
            .having((info) => info.ownFades, 'ownFades', isEmpty),
      );
    });

    test('sets everything, for all tracks and for one, and it is the same '
        'after a restart', () async {
      final rig = await CompanionRig.boot();
      await rig.free();

      for (final command in const <Command>[
        SetTrackTiming(channel: 7, timing: RecordTiming.bar),
        SetTakeStart(countIn: 4, onSound: false),
        SetSecondPress(overdubs: true),
        SetLoopLength(bars: 4),
        // As long as it is played, whatever the others are.
        SetLoopLength(channel: 0, bars: 0),
        SetLayerFade(percent: 100),
        SetLayerFade(channel: 2, percent: 0),
      ]) {
        expect(await rig.run(command), _done, reason: '$command');
      }
      final set = rig.recording;
      expect(
        set,
        RecordingInfo(
          ownTimings: const {7: RecordTiming.bar},
          countIn: 4,
          onSound: false,
          overdubs: true,
          bars: 4,
          ownBars: const {0: 0},
          end: set.end,
          fade: 100,
          ownFades: const {2: 0},
        ),
      );
      await rig.close();

      final again = await CompanionRig.boot(
        store: rig.store,
        folder: rig.folder,
      );
      await again.until(() => again.recording == set, what: 'the settings');
    });

    test('takes what a track has of its own away', () async {
      final rig = await CompanionRig.boot();
      await rig.free();
      for (final command in const <Command>[
        SetTrackTiming(channel: 1, timing: RecordTiming.bar),
        SetLoopLength(channel: 1, bars: 2),
        SetLayerFade(channel: 1, percent: 30),
        SetTrackTiming(channel: 1, timing: null),
        SetLoopLength(channel: 1, bars: null),
        SetLayerFade(channel: 1, percent: null),
      ]) {
        expect(await rig.run(command), _done, reason: '$command');
      }

      expect(rig.recording.ownTimings, isEmpty);
      expect(rig.recording.ownBars, isEmpty);
      expect(rig.recording.ownFades, isEmpty);
    });

    test('a recording starts after a count or on the first sound', () async {
      final rig = await CompanionRig.boot();

      for (final (countIn, onSound) in const [
        (2, false),
        (0, true),
        (1, false),
        (0, false),
      ]) {
        expect(
          await rig.run(SetTakeStart(countIn: countIn, onSound: onSound)),
          _done,
        );
        expect(
          (rig.recording.countIn, rig.recording.onSound),
          (countIn, onSound),
        );
      }
    });

    test(
      'a track no longer waits for a sound once takes start at once',
      () async {
        final rig = await CompanionRig.boot();
        await rig.run(const SetTakeStart(countIn: 0, onSound: true));
        expect(rig.looper.record(), EngineResult.ok);
        bool waits() => rig.looper.state.tracks.first.pending;
        await rig.until(waits, what: 'the track that waits');

        expect(
          await rig.run(const SetTakeStart(countIn: 0, onSound: false)),
          _done,
        );

        await rig.until(() => !waits(), what: 'the end of the wait');
      },
    );

    for (final start in const [
      SetTakeStart(countIn: 0, onSound: false),
      SetTakeStart(countIn: 0, onSound: true),
    ]) {
      test('a count that runs ends with ${start.toJson()}', () async {
        final rig = await CompanionRig.boot();
        await rig.run(const SetTempo(30));
        await rig.run(const SetTakeStart(countIn: 4, onSound: false));
        expect(rig.looper.record(), EngineResult.ok);
        bool counts() => rig.looper.state.transport.countingIn;
        await rig.until(counts, what: 'the count');

        expect(await rig.run(start), _done);

        await rig.until(() => !counts(), what: 'the end of the count');
      });
    }

    test('a first loop ends by itself once there are a tempo and a click that '
        'is on', () async {
      final rig = await CompanionRig.boot();
      await rig.run(const SetLoopLength(bars: 4));
      await rig.run(const SetClickMode(ClickMode.off));
      expect(rig.recording.end, FirstLoopEnd.needsTempo);

      await rig.run(const SetTempo(120));
      await rig.until(
        () => rig.recording.end == FirstLoopEnd.needsClick,
        what: 'the tempo',
      );

      await rig.run(const SetClickMode(ClickMode.recFirst));
      expect(rig.recording.end, FirstLoopEnd.byItself);
    });

    test('a track has no length of its own in Multi, also when the mode '
        'changes while it waits', () async {
      final rig = await CompanionRig.boot();
      const own = SetLoopLength(channel: 1, bars: 8);
      expect(await rig.run(own), _refused(CommandReason.locked));

      await rig.free();
      final failures = <SettingOutcome>[];
      final failing = rig.runtime.record.owner.failures.listen(failures.add);
      addTearDown(failing.cancel);
      final switching = rig.runtime.record.setLooperMode(LooperMode.multi);
      expect(await rig.run(own), _refused(CommandReason.locked));

      expect((await switching).isOk, isTrue);
      expect(rig.recording.ownBars, isEmpty);
      expect(failures, isEmpty);
      expect(rig.log.errors, isEmpty);
    });

    test(
      'nothing but the fade of layers changes while a take records',
      () async {
        final rig = await CompanionRig.boot();
        await rig.startTake(0);
        final before = rig.recording;

        for (final command in const <Command>[
          SetTrackTiming(channel: 1, timing: RecordTiming.bar),
          SetTakeStart(countIn: 1, onSound: false),
          SetSecondPress(overdubs: true),
          SetLoopLength(bars: 4),
        ]) {
          expect(
            await rig.run(command),
            _refused(CommandReason.locked),
            reason: '$command',
          );
        }
        expect(rig.recording, before);
        expect(await rig.run(const SetLayerFade(percent: 20)), _done);
      },
    );

    test('a second press that cannot be saved stays as it was', () async {
      final disk = FullDisk();
      final rig = await CompanionRig.boot(store: disk);
      disk.full = true;

      expect(
        await rig.run(const SetSecondPress(overdubs: true)),
        const CommandAnswer.failed(CommandReason.notSaved),
      );
      expect(rig.recording.overdubs, isFalse);
      expect(rig.looper.state.transport.recDub, isFalse);

      disk.full = false;
      expect(await rig.run(const SetSecondPress(overdubs: true)), _done);
      expect(rig.recording.overdubs, isTrue);
    });

    test('two quick second presses that cannot be saved leave what is '
        'saved', () async {
      final disk = FullDisk();
      final rig = await CompanionRig.boot(store: disk);
      disk.full = true;

      final answers = await Future.wait([
        rig.run(const SetSecondPress(overdubs: true)),
        rig.run(const SetSecondPress(overdubs: false)),
      ]);

      expect(
        answers,
        everyElement(const CommandAnswer.failed(CommandReason.notSaved)),
      );
      expect(await rig.settings.loadRecDub(), isFalse);
      expect(rig.recording.overdubs, isFalse);
      expect(rig.looper.state.transport.recDub, isFalse);
    });

    test('a track that waits for a sound no longer does when the app turns '
        'that off', () async {
      final rig = await CompanionRig.boot();
      await rig.run(const SetTakeStart(countIn: 0, onSound: true));
      expect(rig.looper.record(), EngineResult.ok);
      await rig.until(
        () => rig.looper.state.tracks[0].pendingTrigger == ArmTrigger.sound,
        what: 'track that waits for a sound',
      );

      expect(
        await rig.run(const SetTakeStart(countIn: 0, onSound: false)),
        _done,
      );

      await rig.until(
        () => !rig.looper.state.tracks[0].pending,
        what: 'end of the wait',
      );
    });

    test('a first loop is no longer than the memory of a loop', () async {
      // A minute, in this rig.
      final rig = await CompanionRig.boot();
      await rig.run(const SetLoopLength(bars: 2));

      expect(
        await rig.run(const SetLoopLength(bars: 64)),
        _refused(CommandReason.noRoom),
      );

      expect(rig.recording.bars, 2);
    });

    for (final (command, reason) in const <(Command, CommandReason)>[
      (SetTrackTiming(channel: 8, timing: RecordTiming.bar), .notFound),
      (SetTakeStart(countIn: 3, onSound: false), .invalid),
      (SetTakeStart(countIn: 1, onSound: true), .invalid),
      (SetLoopLength(bars: 65), .invalid),
      (SetLoopLength(bars: -1), .invalid),
      (SetLoopLength(bars: null), .invalid),
      (SetLoopLength(channel: -1, bars: 4), .notFound),
      (SetLayerFade(percent: 101), .invalid),
      (SetLayerFade(percent: -1), .invalid),
      (SetLayerFade(percent: null), .invalid),
      (SetLayerFade(channel: 8, percent: 4), .notFound),
    ]) {
      test('refuses ${command.toJson()} as ${reason.name}', () async {
        final rig = await CompanionRig.boot();
        final before = rig.recording;

        expect(await rig.run(command), _refused(reason));

        expect(rig.recording, before);
      });
    }

    test('changes nothing while a session loads', () async {
      final rig = await CompanionRig.boot();
      final before = rig.recording;
      rig.runtime.fxPersistence.reserveSessionLoad();
      addTearDown(rig.runtime.fxPersistence.cancelSessionLoad);

      for (final command in const <Command>[
        SetTrackTiming(channel: 1, timing: RecordTiming.bar),
        SetTakeStart(countIn: 2, onSound: false),
        SetSecondPress(overdubs: true),
        SetLoopLength(bars: 4),
        SetLayerFade(percent: 20),
      ]) {
        expect(
          await rig.run(command),
          _refused(CommandReason.sessionBusy),
          reason: '$command',
        );
      }
      expect(rig.recording, before);
    });

    test('changes nothing while the console starts its audio', () async {
      final rig = await CompanionRig.boot();
      rig.locked = true;

      for (final command in const <Command>[
        SetSecondPress(overdubs: true),
        SetLayerFade(percent: 20),
      ]) {
        expect(await rig.run(command), _refused(CommandReason.notReady));
      }
    });
  });
}
