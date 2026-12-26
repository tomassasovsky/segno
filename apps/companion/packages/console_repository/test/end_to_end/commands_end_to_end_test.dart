import 'dart:async';
import 'dart:developer';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../../../packages/companion_protocol/test/helpers/examples.dart';
import 'helpers/both_ends.dart';
import 'helpers/stage_console.dart';

void main() {
  group('$ConsoleRepository and a console', () {
    late BothEnds ends;

    setUp(() async => ends = await BothEnds.start());

    StageConsole console() => ends.console;

    test('pair a tablet and a phone in one visit, and both show the same, in '
        'all that a console can have', () async {
      final tablet = await ends.linked('tablet');
      // The console takes one try a second.
      await Future<void>.delayed(const Duration(seconds: 1));
      final phone = await ends.linked('phone');
      expect(ends.repository.state.connected, hasLength(2));

      for (final device in [tablet, phone]) {
        device.show(CompanionPage.sounds, board: 'track:0');
      }
      await ends.expectSame([tablet, phone]);
      expect(tablet.shown.keys, containsAll(stateExamples.keys));

      console().state
        ..remove(StateKeys.input(1))
        ..remove(StateKeys.instruments);
      console().put(StateKeys.click, {'gain': .25});
      await ends.expectSame([tablet, phone]);

      phone.show(CompanionPage.sounds, board: 'input:0');
      await until(
        () => phone.app.value<BoardInfo>(StateKeys.board('track:0')) == null,
        what: 'the board that nobody looks at goes',
      );
      await ends.expectSame([tablet, phone]);
    });

    test('draw the loops at the same place, on clocks of their own, and the '
        'levels and pictures of the tracks', () async {
      final picture = Uint8List.fromList([0, 64, 255]);
      console()
        ..waves[2] = Wave(channel: 2, peaks: picture)
        ..level = const LiveLevels(tracks: [9, 0, 80], inputs: {1: 7})
        ..move(tracks: {2: .75});
      final started = Timeline.now;
      final tablet = await ends.linked('tablet');
      final levels = tablet.app.levels.first;
      tablet.show(CompanionPage.mix);

      expect(await levels, console().level);
      final clock = tablet.app.clock;
      await until(() => clock.picture(2) != null, what: 'the picture');
      expect(clock.picture(2), picture);
      final drawn = clock.track(2)!.positionAt(clock.now);
      final real = (.75 + (Timeline.now - started) / 2000000) % 1;
      final apart = (drawn - real).abs();
      expect(apart < .5 ? apart : 1 - apart, lessThan(.02));

      console().load(StageConsole.songOf('Second', tracks: 2));
      await until(() => clock.picture(2) == null, what: 'no picture');
      await until(() => clock.track(2) == null, what: 'no loop');
    });

    test('pass on every kind of command as it was given, and answer it after '
        'the state it caused', () async {
      console().state = StageConsole.songOf('First', tracks: 5);
      final tablet = await ends.linked('tablet');
      tablet.show(CompanionPage.sounds, board: 'track:0');
      await ends.expectSame([tablet]);

      for (final command in commandExamples) {
        final before = {...console().state};
        final answer = await tablet.app.send(command);

        // Compared at once: nothing else may come first.
        if (command is! OpenSession) {
          expect(
            tablet.shown,
            console().view(boards: {'track:0'}, language: 'es', shelf: true),
            reason: command.kind,
          );
        }
        if (command is UndoEdit) {
          // This link was never given that key.
          expect(answer, const CommandAnswer.refused(CommandReason.notFound));
          continue;
        }
        expect(answer.status, ResultStatus.ok, reason: command.kind);
        expect(console().ran.last.command, command);
        if (answer.undo != null) {
          await tablet.app.undo();
          expect(console().state, before, reason: 'undo of ${command.kind}');
        }
      }
      await ends.expectSame([tablet]);
      expect(tablet.refusals, [CommandReason.notFound]);
    });

    test('keep the order of 1000 commands and lose none', () async {
      final tablet = await ends.linked('tablet');
      final given = [
        for (var i = 0; i < 1000; i++)
          switch (i % 5) {
            0 => SetTrackLevel(channel: i % 4, gain: i / 1000),
            1 => SetTrackPan(channel: i % 4, pan: i / 1000),
            2 => SetTrackMute(channel: i % 4, muted: i.isEven),
            3 => SetTempo(60 + i / 10),
            _ => SetClickLevel(i / 1000),
          },
      ];

      final answers = <CommandAnswer>[];
      // More at once than the console takes before it stops to read.
      for (var i = 0; i < given.length; i += 100) {
        answers.addAll(
          await Future.wait(given.sublist(i, i + 100).map(tablet.app.send)),
        );
      }

      expect(answers, everyElement(const CommandAnswer.ok()));
      expect([for (final ran in console().ran) ran.command], given);
      await ends.expectSame([tablet]);
    });

    test('leave the new song alone while a finger still holds a fader of the '
        'old one', () async {
      final tablet = await ends.linked('tablet');
      final hold = tablet.app.hold(
        back: const SetTrackLevel(channel: 0, gain: 1),
      );
      var turns = 0;
      final finger = Timer.periodic(
        const Duration(milliseconds: 5),
        (_) => hold.turn(SetTrackLevel(channel: 0, gain: ++turns / 1000)),
      );
      await until(() => console().ran.length > 3, what: 'the fader moves');
      console().load(StageConsole.songOf('Second', tracks: 2));
      await until(() => hold.ended, what: 'the hold ends');
      final then = turns;
      await until(() => turns > then + 20, what: 'the finger goes on');
      finger.cancel();
      await hold.release();

      expect(console().ran.map((ran) => ran.revision).toSet(), {1});
      expect(console().gainOf(0), 1);
      expect(await tablet.app.undoDepth.first, 0);
      await ends.expectSame([tablet]);

      final next = tablet.app.hold(
        back: const SetTrackLevel(channel: 0, gain: 1),
      )..turn(const SetTrackLevel(channel: 0, gain: .5));
      expect(await next.release(), const CommandAnswer.ok());
      expect(tablet.gainOf(0), .5);
    });

    test('agree on a fader that two devices move, and undo leaves alone what '
        'the other one did', () async {
      final tablet = await ends.linked('tablet');
      await Future<void>.delayed(const Duration(seconds: 1));
      final phone = await ends.linked('phone');

      Future<void> drag(ConsoleRepository app, {required double to}) async {
        final hold = app.hold(back: const SetTrackLevel(channel: 0, gain: 1));
        for (var i = 1; i <= 40; i++) {
          hold.turn(SetTrackLevel(channel: 0, gain: to * i / 40));
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect((await hold.release())?.status, ResultStatus.ok);
      }

      await Future.wait([drag(tablet.app, to: .4), drag(phone.app, to: 1.6)]);
      await ends.expectSame([tablet, phone]);

      await drag(tablet.app, to: .3);
      await drag(phone.app, to: 1.2);
      await ends.expectSame([tablet, phone]);
      final ran = console().ran.length;
      await tablet.app.undo();
      expect(console().ran, hasLength(ran));
      await phone.app.undo();
      expect(console().gainOf(0), 1);
      await ends.expectSame([tablet, phone]);
    });
  });
}
