import 'dart:async';
import 'dart:developer';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/both_ends.dart';
import 'helpers/stage_console.dart';

void main() {
  group('$ConsoleRepository and a console', () {
    late BothEnds ends;
    late Device tablet;

    setUp(() async {
      ends = await BothEnds.start();
      tablet = await ends.linked('tablet');
    });

    StageConsole console() => ends.console;

    Future<void> connects(bool Function(Set<String> ids) ids) => until(
      () => ids(ends.repository.state.connected),
      what: 'the connected devices',
    );

    test('come together again after the network was gone, with what changed '
        'meanwhile, and a finger that never lifted sends nothing', () async {
      final hold = tablet.app.hold(
        back: const SetTrackLevel(channel: 0, gain: 1),
      )..turn(const SetTrackLevel(channel: 0, gain: .5));
      await until(() => console().gainOf(0) == .5, what: 'the fader moves');

      ends.network
        ..isDown = true
        ..cut();
      await tablet.reaches(ConsoleLinkStatus.connecting);
      await connects((ids) => ids.isEmpty);
      console().put(StateKeys.track(0), {'gain': .8});
      expect(await tablet.app.send(const Stop()), const CommandAnswer.failed());
      ends.network.isDown = false;
      await tablet.online();
      hold.turn(const SetTrackLevel(channel: 0, gain: .1));
      await hold.release();

      expect(console().ran, hasLength(1));
      expect(tablet.gainOf(0), .8);
      await ends.expectSame([tablet]);
      expect(
        await tablet.app.send(const SetTrackLevel(channel: 0, gain: .2)),
        const CommandAnswer.ok(),
      );
      await ends.expectSame([tablet]);
    });

    test('stay together over a stall of 4 s, and nothing that was sent into '
        'it acts too late', () async {
      final sentAt = <Command, int>{};
      final answers = <Future<CommandAnswer>>[];
      void give(Command command) {
        sentAt[command] = Timeline.now;
        answers.add(tablet.app.send(command));
      }

      var given = 0;
      final player = Timer.periodic(const Duration(milliseconds: 20), (_) {
        given++;
        give(SetTrackLevel(channel: given % 4, gain: given / 1000));
        give(HitPad(kit: 'kit-1', note: given, velocity: 100));
      });
      await until(() => console().ran.length > 10, what: 'it plays');
      ends.network.stall();
      await Future<void>.delayed(const Duration(milliseconds: 3300));
      final ranBefore = console().ran.length;
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(tablet.app.state.link, ConsoleLinkStatus.quiet);
      ends.network.release();
      await tablet.online();
      await until(
        () => console().ran.length > ranBefore + 10,
        what: 'it plays again',
      );
      player.cancel();
      final reasons = {
        for (final answer in await Future.wait(answers)) answer.reason,
      };

      expect(reasons, {null, CommandReason.tooLate, CommandReason.failed});
      // As far as two clocks can agree.
      const slack = 20000;
      for (final (:command, :at, revision: _) in console().ran) {
        expect(
          at - sentAt[command]!,
          lessThan((command is HitPad ? 250000 : 1000000) + slack),
        );
      }
      // The link itself held.
      expect(tablet.statuses, [
        ConsoleLinkStatus.connecting,
        ConsoleLinkStatus.online,
        ConsoleLinkStatus.quiet,
        ConsoleLinkStatus.online,
      ]);
      await ends.expectSame([tablet]);
    });

    test('find each other again while the console still has the link that '
        'died', () async {
      ends.network.stall();
      await tablet.reaches(ConsoleLinkStatus.connecting);
      await tablet.online();
      // What the old link still held arrives, and nobody is there.
      ends.network.release();
      await until(() => ends.network.wires == 1, what: 'the old link goes');

      expect(tablet.app.state.link, ConsoleLinkStatus.online);
      expect(ends.repository.state.connected, hasLength(1));
      await ends.expectSame([tablet]);
    });

    test('find each other again when the next connection breaks in the '
        'handshake', () async {
      ends.network
        ..cut()
        // The console's first answer in a handshake is longer.
        ..cutAfter = 100;
      await tablet.reaches(ConsoleLinkStatus.connecting);
      await tablet.online();

      expect(ends.network.cutAfter, isNull);
      expect(tablet.statuses, isNot(contains(ConsoleLinkStatus.refused)));
      await ends.expectSame([tablet]);
    });

    test('part for good when the console forgets the device, which can pair '
        'again', () async {
      final device = ends.repository.state.devices.single;
      await ends.repository.forget(device.id);
      await tablet.reaches(ConsoleLinkStatus.refused);

      expect(tablet.app.state.refusal, ConsoleRefusal.forgotten);
      expect(tablet.app.state.known, isEmpty);
      expect(tablet.tokens.tokens, isEmpty);
      await connects((ids) => ids.isEmpty);

      await Future<void>.delayed(const Duration(seconds: 1));
      await tablet.pair();
      await tablet.online();
      await ends.expectSame([tablet]);
    });

    test('say so when the device was forgotten while it was away', () async {
      ends.network
        ..isDown = true
        ..cut();
      await tablet.reaches(ConsoleLinkStatus.connecting);
      await ends.repository.forget(ends.repository.state.devices.single.id);
      ends.network.isDown = false;
      await tablet.reaches(ConsoleLinkStatus.refused);

      expect(tablet.app.state.refusal, ConsoleRefusal.forgotten);
    });

    test('do not talk in two versions, whichever is older', () async {
      final access = tablet.app.access!;
      final link = await tablet.client.open(
        access,
        hello: const ClientHello(app: '9', language: 'en', protocol: 9),
      );
      link.messages.listen(null);
      expect(
        await link.done,
        const LinkEnd(
          reason: ByeReason.wrongVersion,
          protocol: kCompanionProtocolVersion,
        ),
      );

      for (final (protocol, refusal) in [
        (kCompanionProtocolVersion + 1, ConsoleRefusal.appTooOld),
        (kCompanionProtocolVersion - 1, ConsoleRefusal.consoleTooOld),
      ]) {
        ends.server.protocol = protocol;
        await tablet.app.connect(ends.address);
        await tablet.reaches(ConsoleLinkStatus.refused);
        expect(tablet.app.state.refusal, refusal);
      }

      ends.server.protocol = kCompanionProtocolVersion;
      await tablet.app.connect(ends.address);
      await tablet.online();
      await ends.expectSame([tablet]);
    });

    test('keep one link when the same device runs the app twice, the one that '
        'the player chose last', () async {
      final first = tablet.app;
      final second = tablet.newApp();
      addTearDown(second.close);
      await second.load();
      await until(
        () => second.state.link == ConsoleLinkStatus.online,
        what: 'the second one is online',
      );
      await until(
        () => first.state.refusal == ConsoleRefusal.replaced,
        what: 'the first one stops',
      );
      expect(ends.repository.state.connected, hasLength(1));

      // It does not take the link back by itself.
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(first.state.link, ConsoleLinkStatus.refused);
      await first.connect(ends.address);
      await tablet.online();
      await until(
        () => second.state.refusal == ConsoleRefusal.replaced,
        what: 'the second one stops',
      );
      await ends.expectSame([tablet]);
    });

    test('say why when the console turns devices off, and go on when it lets '
        'them in again', () async {
      await ends.repository.setEnabled(enabled: false);
      await tablet.reaches(ConsoleLinkStatus.refused);
      expect(tablet.app.state.refusal, ConsoleRefusal.turnedOff);

      await ends.repository.setEnabled(enabled: true);
      await tablet.online();
      await ends.expectSame([tablet]);
    });

    test('start over with a console that was turned off and on, and has '
        'another song now', () async {
      final app = tablet.app;
      console().move(tracks: {0: .5});
      await until(() => app.clock.track(0) != null, what: 'a loop');
      final epoch = app.clock.epoch;
      await app.edit(
        const SetTrackLevel(channel: 0, gain: .5),
        back: const SetTrackLevel(channel: 0, gain: 1),
      );
      expect(await app.undoDepth.first, 1);

      // The numbers start again: only its start tells the two apart.
      final next = StageConsole()..state = StageConsole.songOf('B', tracks: 1);
      await ends.restart(next);
      await until(() => app.clock.epoch != epoch, what: 'the new start');
      await tablet.online();

      expect(app.clock.track(0), isNull);
      expect(await app.undoDepth.first, 0);
      await ends.expectSame([tablet]);
    });
  });
}
