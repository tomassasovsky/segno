import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/helpers.dart';

/// What every page is built and tried on: the app's own repository with the
/// pretend console behind it.
void main() {
  group('the pretend console', () {
    late ConsoleRepository console;

    setUp(() async {
      console = pretendConsole();
      final online = console.states.firstWhere(
        (state) => state.link == ConsoleLinkStatus.online,
      );
      await console.connect(ConsoleAddress.pretend);
      await online;
    });

    tearDown(() => console.close());

    test('is online with its whole state, and is not kept as a paired one', () {
      expect(console.state.console?.address, ConsoleAddress.pretend);
      expect(console.state.known, isEmpty);
      expect(console.value<RigInfo>(StateKeys.rig)?.trackCount, 8);
      expect(
        console.value<SessionsInfo>(StateKeys.sessions)?.currentName,
        'Paper Lanterns',
      );
      expect(console.clock.loop?.running, isTrue);
      expect(console.clock.roundTrip, isNotNull);
    });

    test('takes a drag as one step, and gives the old value back', () async {
      final key = StateKeys.track(1);
      double? gain() => console.value<TrackInfo>(key)?.gain;
      final old = gain()!;

      final hold = console.hold(back: SetTrackLevel(channel: 1, gain: old));
      for (final to in [0.5, 0.4, 0.3]) {
        hold.turn(SetTrackLevel(channel: 1, gain: to));
        expect(gain(), to);
      }
      expect(await hold.release(), const CommandAnswer.ok());
      expect(gain(), 0.3);
      expect(await console.undoDepth.first, 1);

      await console.undo();
      expect(gain(), old);
      expect(await console.undoDepth.first, 0);
    });

    test('sends levels and pictures to the mixer', () async {
      final levels = console.levels.first;
      console.show(CompanionPage.mix);

      expect((await levels).tracks, hasLength(8));
      while (console.clock.picture(1) == null) {
        await console.clock.changes.first;
      }
      expect(console.clock.picture(1), hasLength(kPeakCount));
      expect(console.clock.picture(4), isNull);
    });

    test('asks before a session ends the music, and then has its loops and no '
        'step to undo', () async {
      final sessions = console.value<SessionsInfo>(StateKeys.sessions)!;
      final next = sessions.items.firstWhere((item) => item.tracks == 0).id;
      console.show(CompanionPage.mix);
      await console.edit(
        const SetTrackMute(channel: 1, muted: true),
        back: const SetTrackMute(channel: 1, muted: false),
      );
      expect(await console.undoDepth.first, 1);
      final before = console.clock.epoch;

      expect(
        await console.send(OpenSession(next)),
        const CommandAnswer.refused(CommandReason.wouldInterrupt),
      );
      expect(
        await console.send(OpenSession(next, interrupt: true)),
        const CommandAnswer.ok(),
      );
      await console
          .watchValue<SessionsInfo>(StateKeys.sessions)
          .firstWhere((sessions) => sessions?.current == next);
      while (console.clock.picture(1) != null) {
        await console.clock.changes.first;
      }

      expect(console.clock.epoch, isNot(before));
      expect(console.clock.loop, isNull);
      expect(await console.undoDepth.first, 0);
    });
  });
}
