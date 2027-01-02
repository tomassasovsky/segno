@Tags(['fuzz'])
library;

import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:segno/looper/model/owned_setting.dart';

import '../helpers/companion_rig.dart';

extension on CompanionRig {
  FadeInfo get fade => shown(StateKeys.fade);

  List<TrackDirection> get directions =>
      shown<DirectionsInfo>(StateKeys.directions).tracks;
}

Matcher _refused(CommandReason reason) => equals(CommandAnswer.refused(reason));

const _done = CommandAnswer.ok();
const _forward = TrackDirection(reversed: false, canTurn: true);
const _backward = TrackDirection(reversed: true, canTurn: true);

void main() {
  group('the time of Fade, over the native engine', () {
    test('is one pass of the loop at first, on every track', () async {
      final rig = await CompanionRig.boot();

      expect(rig.fade, const FadeInfo(unit: FadeUnit.loops, time: 1, own: {}));
    });

    test('is set for all tracks or for one, in either unit, and is the same '
        'after a restart', () async {
      final rig = await CompanionRig.boot();

      for (final command in const <Command>[
        SetFadeTime(time: 2),
        SetFadeTime(channel: 7, time: .25),
        // The same as the others have, and still its own.
        SetFadeTime(channel: 0, time: 2),
      ]) {
        expect(await rig.run(command), _done);
      }
      const inLoops = FadeInfo(
        unit: FadeUnit.loops,
        time: 2,
        own: {0: 2, 7: .25},
      );
      expect(rig.fade, inLoops);

      expect(await rig.run(const SetFadeUnit(FadeUnit.seconds)), _done);
      expect(
        rig.fade,
        const FadeInfo(unit: FadeUnit.seconds, time: 4000, own: {}),
      );
      expect(await rig.run(const SetFadeTime(channel: 1, time: 30000)), _done);
      await rig.close();

      final again = await CompanionRig.boot(
        store: rig.store,
        folder: rig.folder,
      );
      expect(
        again.fade,
        const FadeInfo(unit: FadeUnit.seconds, time: 4000, own: {1: 30000}),
      );
      // Each unit keeps its own times.
      expect(await again.run(const SetFadeUnit(FadeUnit.loops)), _done);
      expect(again.fade, inLoops);
    });

    test('of one track goes back to that of all tracks', () async {
      final rig = await CompanionRig.boot();
      await rig.run(const SetFadeTime(channel: 3, time: 8));

      expect(await rig.run(const SetFadeTime(channel: 3, time: null)), _done);

      expect(rig.fade.own, isEmpty);
      expect(rig.fade.of(3), 1);
    });

    for (final (command, reason) in const <(Command, CommandReason)>[
      (SetFadeTime(time: 3), .invalid),
      (SetFadeTime(time: 4000), .invalid),
      (SetFadeTime(time: null), .invalid),
      (SetFadeTime(channel: 1, time: -1), .invalid),
      (SetFadeTime(channel: 8, time: 1), .notFound),
      (SetFadeTime(channel: -1, time: 1), .notFound),
    ]) {
      test('refuses ${command.toJson()} as ${reason.name}', () async {
        final rig = await CompanionRig.boot();
        final before = rig.fade;

        expect(await rig.run(command), _refused(reason));

        expect(rig.fade, before);
      });
    }

    test('that waits while the unit changes is one of the new unit, or is '
        'refused', () async {
      final rig = await CompanionRig.boot();
      final failures = <SettingOutcome>[];
      final failing = rig.runtime.fade.owner.failures.listen(failures.add);
      addTearDown(failing.cancel);

      final answers = await Future.wait([
        rig.run(const SetFadeUnit(FadeUnit.seconds)),
        rig.run(const SetFadeTime(time: 8)),
        rig.run(const SetFadeTime(channel: 2, time: 4500)),
      ]);

      expect(answers, [_done, _refused(CommandReason.invalid), _done]);
      expect(
        rig.fade,
        const FadeInfo(unit: FadeUnit.seconds, time: 4000, own: {2: 4500}),
      );
      expect(failures, isEmpty);
      expect(rig.log.errors, isEmpty);
    });
  });

  group('the direction of a track, over the native engine', () {
    test('is turned around and back, and shown before the answer', () async {
      final rig = await CompanionRig.boot();
      await rig.record(1);
      expect(rig.directions[1], _forward);

      expect(
        await rig.run(const SetTrackReversed(channel: 1, reversed: true)),
        _done,
      );
      expect(rig.directions[1], _backward);
      expect(
        await rig.run(const SetTrackReversed(channel: 1, reversed: false)),
        _done,
      );
      expect(rig.directions[1], _forward);
    });

    test('is the last one asked for, however quick', () async {
      final rig = await CompanionRig.boot();
      await rig.record(0);

      for (final (asked, left) in const [
        ([true, true], _backward),
        ([false, false, true, false], _forward),
      ]) {
        final answers = await Future.wait([
          for (final reversed in asked)
            rig.run(SetTrackReversed(channel: 0, reversed: reversed)),
        ]);

        expect(answers, everyElement(_done));
        expect(rig.directions[0], left);
      }
    });

    test('stays when a session loads before it has its turn', () async {
      final rig = await CompanionRig.boot();
      await rig.record(0);

      final turns = Future.wait([
        for (final reversed in [true, false])
          rig.run(SetTrackReversed(channel: 0, reversed: reversed)),
      ]);
      rig.runtime.fxPersistence.reserveSessionLoad();
      addTearDown(rig.runtime.fxPersistence.cancelSessionLoad);

      expect(await turns, everyElement(_refused(CommandReason.sessionBusy)));
      expect(rig.directions[0], _forward);
    });

    test('is none for an empty track, and stays while one records', () async {
      final rig = await CompanionRig.boot();
      expect(rig.directions, hasLength(8));
      expect(rig.directions[0].canTurn, isFalse);
      expect(
        await rig.run(const SetTrackReversed(channel: 0, reversed: true)),
        _refused(CommandReason.invalid),
      );
      expect(
        await rig.run(const SetTrackReversed(channel: 8, reversed: true)),
        _refused(CommandReason.notFound),
      );

      await rig.startTake(0);
      expect(rig.directions[0].canTurn, isFalse);
      expect(
        (await rig.run(const SetTrackReversed(channel: 0, reversed: true)))
            .status,
        ResultStatus.refused,
      );
      expect(rig.directions[0].reversed, isFalse);
    });
  });

  group('how the tracks play', () {
    const commands = <Command>[
      SetFadeTime(time: 2),
      SetFadeUnit(FadeUnit.seconds),
      SetTrackReversed(channel: 0, reversed: true),
    ];

    test('is not changed while a session loads', () async {
      final rig = await CompanionRig.boot();
      await rig.record(0);
      final before = (rig.fade, rig.directions[0]);
      rig.runtime.fxPersistence.reserveSessionLoad();
      addTearDown(rig.runtime.fxPersistence.cancelSessionLoad);

      for (final command in commands) {
        expect(
          await rig.run(command),
          _refused(CommandReason.sessionBusy),
          reason: command.kind,
        );
      }
      expect((rig.fade, rig.directions[0]), before);
    });

    test('is not changed while the console starts or shuts down', () async {
      final rig = await CompanionRig.boot();
      await rig.record(0);
      rig.locked = true;

      for (final command in commands) {
        expect(
          await rig.run(command),
          _refused(CommandReason.notReady),
          reason: command.kind,
        );
      }
    });

    test('is told to the app when the console changes it', () async {
      final rig = await CompanionRig.boot();
      await rig.record(0);
      Future<void> tells(Future<Object?> Function() change) async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        final told = rig.bridge.changes.first;
        await change();
        await told.timeout(const Duration(seconds: 2));
      }

      await tells(() => rig.runtime.fade.setOverride(2, 4));
      expect(rig.fade.own, {2: 4});
      await tells(() => rig.looper.toggleReverse(channel: 0));
      await rig.until(
        () => rig.directions[0].reversed,
        what: 'the turned track',
      );
    });
  });
}
