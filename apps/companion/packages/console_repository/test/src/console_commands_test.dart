import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/scripted_console.dart';

const _track = 'track/0';
const _ok = CommandAnswer.ok();

SetTrackLevel _level(double gain) => SetTrackLevel(channel: 0, gain: gain);

void main() {
  double? gain(Rig rig) => rig.app.value<TrackInfo>(_track)?.gain;
  double? bpm(Rig rig) =>
      rig.app.value<TransportInfo>(StateKeys.transport)?.bpm;

  /// The console does [command], or the newest one, and answers it.
  void obey(Rig rig, StateValue after, {String key = _track, Do? command}) {
    final done = command ?? rig.console.commands.last;
    rig.console
      ..patch({key: after})
      ..answer(_ok, command: done);
  }

  int depth(Rig rig) {
    late int depth;
    final sub = rig.app.undoDepth.listen((steps) => depth = steps);
    rig.async.flushMicrotasks();
    unawaited(sub.cancel());
    return depth;
  }

  group('send', () {
    test('stamps the number, the session and the time of the console', () {
      inFakeTime((rig) {
        rig.link();
        rig.console.patch(const {}, revision: 7);

        unawaited(rig.app.send(const Stop()));
        final at = rig.now + ahead;
        rig.wait(20);
        unawaited(rig.app.send(const Play()));

        expect(rig.console.commands, [
          Do(id: 1, revision: 7, at: at, command: const Stop()),
          Do(id: 2, revision: 7, at: at + 20000, command: const Play()),
        ]);

        // Each link counts from 1.
        rig.console.link.end();
        rig.wait(700);
        unawaited(rig.app.send(const Stop()));
        expect(rig.console.commands.single.id, 1);
      });
    });

    test('gives each command its own answer', () {
      inFakeTime((rig) {
        rig.link();
        CommandAnswer? first;
        CommandAnswer? second;
        unawaited(rig.app.send(const Play()).then((it) => first = it));
        unawaited(rig.app.send(const Stop()).then((it) => second = it));
        final [play, stop] = rig.console.commands;

        rig.console.answer(_ok, command: stop);
        expect((first, second), (null, _ok));
        const refused = CommandAnswer.refused(CommandReason.notReady);
        rig.console
          ..answer(refused, command: play)
          // Nobody waits for this one any more.
          ..answer(_ok, command: play);
        expect((first, second), (refused, _ok));
      });
    });

    test('sends nothing before it knows the time of the console', () {
      inFakeTime((rig) {
        rig.console.delay = 200;
        unawaited(rig.app.load());
        rig.wait(199);
        expect(rig.app.value<TrackInfo>(_track), isNotNull);
        expect(rig.app.state.link, ConsoleLinkStatus.connecting);

        expect(
          rig.resultOf(rig.app.send(const Stop())),
          const CommandAnswer.failed(),
        );
        rig.wait(1);

        expect(rig.console.commands, isEmpty);
        expect(rig.app.state.link, ConsoleLinkStatus.online);
        unawaited(rig.app.send(const Stop()));
        expect(rig.console.commands, hasLength(1));
      });
    });

    test('sends nothing later that it could not send at once', () {
      inFakeTime((rig) {
        expect(
          rig.resultOf(rig.app.send(const Stop())),
          const CommandAnswer.failed(),
        );
        rig.link();
        expect(rig.console.commands, isEmpty);
        expect(rig.refusals, [CommandReason.failed]);
      });
    });

    test('answers what was on its way when the link ends, once', () {
      inFakeTime((rig) {
        rig.link();
        CommandAnswer? answer;
        unawaited(rig.app.send(const Stop()).then((it) => answer = it));

        rig.console.link.end();
        rig.wait(1000);

        expect(answer, const CommandAnswer.failed());
        expect(rig.refusals, [CommandReason.failed]);
        expect(rig.console.links, hasLength(2));
        expect(rig.console.commands, isEmpty);
      });
    });

    test('measures the time again after an answer that it was too late', () {
      inFakeTime((rig) {
        rig.link();
        unawaited(rig.app.send(const Stop()));
        final asked = rig.console.link.sent.whereType<ClockAsk>().length;

        rig.console.answer(const CommandAnswer.refused(CommandReason.tooLate));
        rig.wait(351);

        expect(
          rig.console.link.sent.whereType<ClockAsk>(),
          hasLength(asked + 8),
        );
        expect(rig.refusals, [CommandReason.tooLate]);
      });
    });
  });

  group('refusals', () {
    test('has no replaced value, and no question to the player', () {
      inFakeTime((rig) {
        rig.link();
        for (final (command, reason) in const <(Command, CommandReason)>[
          (Stop(), CommandReason.replaced),
          (OpenSession('a'), CommandReason.wouldInterrupt),
          (OpenSession('a'), CommandReason.sessionBusy),
          (Stop(), CommandReason.wouldInterrupt),
        ]) {
          unawaited(rig.app.send(command));
          rig.console.answer(CommandAnswer.refused(reason));
        }
        unawaited(rig.app.send(const Stop()));
        rig.console.answer(const CommandAnswer.ok(reason: .notSaved));

        expect(rig.refusals, [
          CommandReason.sessionBusy,
          CommandReason.wouldInterrupt,
        ]);
      });
    });
  });

  group('hold', () {
    test('sends 25 values a second, and always the last', () {
      inFakeTime((rig) {
        rig.link();
        final hold = rig.app.hold(back: _level(1));

        for (var step = 1; step <= 100; step++) {
          hold.turn(_level(step / 100));
          rig.wait(10);
        }
        unawaited(hold.release());
        rig.wait(40);

        final commands = rig.console.commands;
        expect(commands, hasLength(inInclusiveRange(25, 27)));
        expect(commands.first.command, _level(0.01));
        expect(commands.last.command, _level(1));
        // The time of the finger, not that of the message.
        expect(commands.last.at, lessThan(rig.now + ahead - 40000));
      });
    });

    test('sends a value once that the finger stays on', () {
      inFakeTime((rig) {
        rig.link();
        final hold = rig.app.hold(back: _level(1));

        for (var step = 0; step < 20; step++) {
          hold.turn(_level(0));
          rig.wait(10);
        }

        expect(rig.console.commands, hasLength(1));
        unawaited(hold.release());
      });
    });

    test('keeps the value of the finger until the last answer', () {
      inFakeTime((rig) {
        final heard = <double?>[];
        final sub = rig.app
            .watchValue<TrackInfo>(_track)
            .map((track) => track?.gain)
            .distinct()
            .listen(heard.add);
        rig.link();
        final hold = rig.app.hold(back: _level(1))..turn(_level(0.5));
        rig.console.patch({_track: trackOf(gain: 0.9, pan: 0.3)});
        expect(gain(rig), 0.5);
        expect(rig.app.value<TrackInfo>(_track)?.pan, 0.3);

        hold.turn(_level(0.25));
        rig.wait(40);
        CommandAnswer? answer;
        unawaited(hold.release().then((it) => answer = it));
        final [first, last] = rig.console.commands;
        obey(rig, trackOf(gain: 0.5), command: first);
        expect(gain(rig), 0.25);
        expect(answer, isNull);

        obey(rig, trackOf(gain: 0.25), command: last);

        expect(answer, _ok);
        expect(gain(rig), 0.25);
        rig.console.patch({_track: trackOf(gain: 0.7)});
        expect(gain(rig), 0.7);
        rig.wait(0);
        // Not once the console's older value in between.
        expect(heard, [null, 1, 0.5, 0.25, 0.7]);
        unawaited(sub.cancel());
      });
    });

    test("shows the console's newest text of a knob that it turns", () {
      inFakeTime((rig) {
        const spot = 'track:0';
        final key = StateKeys.knobs(spot);
        rig.console.state[StateKeys.board(spot)] = boardOfTrack;
        rig.console.state[key] = knobsOf(0.2, text: '200 ms');
        rig.link();
        SetKnob knob(double setting) =>
            SetKnob(chain: 'loop:0:0', slot: 'a', index: 0, setting: setting);

        final hold = rig.app.hold(back: knob(0.2))..turn(knob(0.4));
        expect(rig.app.value<KnobsInfo>(key), knobsOf(0.4, text: '200 ms'));
        rig.console.patch({key: knobsOf(0.3)});
        expect(rig.app.value<KnobsInfo>(key), knobsOf(0.4));

        unawaited(hold.release());
        obey(rig, knobsOf(0.4, text: '400 ms'), key: key);
        expect(rig.app.value<KnobsInfo>(key), knobsOf(0.4, text: '400 ms'));
        unawaited(rig.app.undo());
        rig.async.flushMicrotasks();
        expect(rig.console.commands.last.command, knob(0.2));
      });
    });

    test('of a fade shows no time that a new unit does not have', () {
      inFakeTime((rig) {
        FadeInfo? shown() => rig.app.value<FadeInfo>(StateKeys.fade);
        rig.console.state[StateKeys.fade] = fadeOf(
          unit: FadeUnit.seconds,
          time: 4000,
        );
        rig.link();
        final hold = rig.app.hold(
          back: const SetFadeTime(channel: 1, time: null),
        )..turn(const SetFadeTime(channel: 1, time: 3000));
        expect(shown()?.of(1), 3000);

        rig.console.patch({StateKeys.fade: fadeOf()});

        expect(shown(), fadeOf());
        unawaited(hold.release());
      });
    });

    test(
      'gives the control back when the console refuses, and says it once',
      () {
        inFakeTime((rig) {
          rig.link();
          final hold = rig.app.hold(back: const SetTempo(100))
            ..turn(const SetTempo(110));
          const refused = CommandAnswer.refused(CommandReason.locked);
          rig.console.answer(refused);
          rig.wait(40);
          hold.turn(const SetTempo(120));
          expect(bpm(rig), 120);
          unawaited(hold.release());
          rig.console.answer(refused);

          expect(bpm(rig), 100);
          expect(rig.refusals, [CommandReason.locked]);
          expect(depth(rig), 0);
        });
      },
    );

    test('lets go of only its own control', () {
      inFakeTime((rig) {
        rig.link();
        final level = rig.app.hold(back: _level(1))..turn(_level(0.5));
        final pan = rig.app.hold(back: const SetTrackPan(channel: 0, pan: 0))
          ..turn(const SetTrackPan(channel: 0, pan: -1));
        unawaited(level.release());
        obey(rig, trackOf(gain: 0.5), command: rig.console.commands.first);

        rig.console.patch({_track: trackOf(gain: 0.6, pan: 0.2)});

        expect(rig.app.value<TrackInfo>(_track), trackOf(gain: 0.6, pan: -1));
        unawaited(pan.release());
      });
    });

    test('of two fingers on one control shows the one that moved last', () {
      inFakeTime((rig) {
        rig.link();
        final one = rig.app.hold(back: _level(1))..turn(_level(0.5));
        final two = rig.app.hold(back: _level(1))..turn(_level(0.7));
        expect(gain(rig), 0.7);
        one.turn(_level(0.4));
        expect(gain(rig), 0.4);
        unawaited(one.release());
        unawaited(two.release());
      });
    });

    test('of a touch that turned nothing changes nothing', () {
      inFakeTime((rig) {
        rig.link();
        final hold = rig.app.hold(back: _level(1));
        CommandAnswer? answer = _ok;
        unawaited(hold.release().then((it) => answer = it));
        rig.async.flushMicrotasks();
        hold.turn(_level(0));

        expect(answer, isNull);
        expect(gain(rig), 1);
        expect(rig.console.commands, isEmpty);
        expect(depth(rig), 0);
      });
    });

    test('ends at a new session until the finger lifts', () {
      inFakeTime((rig) {
        rig.link();
        final hold = rig.app.hold(back: _level(1))
          ..turn(_level(0.5))
          ..turn(_level(0.4));
        expect(hold.ended, isFalse);

        rig.console.patch({_track: trackOf(gain: 0.8)}, revision: 2);
        expect(hold.ended, isTrue);
        expect(gain(rig), 0.8);
        hold.turn(_level(0.3));
        rig.wait(200);

        expect(gain(rig), 0.8);
        expect(rig.console.commands, hasLength(1));
        rig.console.answer(_ok);
        unawaited(hold.release());
        rig.async.flushMicrotasks();
        expect(depth(rig), 0);

        final next = rig.app.hold(back: _level(0.8))..turn(_level(0.2));
        expect(rig.console.commands.last.revision, 2);
        expect(rig.console.commands.last.command, _level(0.2));
        unawaited(next.release());
      });
    });

    test('ends at a lost link until the finger lifts', () {
      inFakeTime((rig) {
        rig.link();
        final hold = rig.app.hold(back: _level(1))..turn(_level(0.5));
        rig.console.link.end();
        rig.async.flushMicrotasks();
        expect(hold.ended, isTrue);
        expect(gain(rig), 1);

        hold.turn(_level(0.4));
        rig.wait(700);
        expect(rig.app.state.link, ConsoleLinkStatus.online);
        hold.turn(_level(0.3));
        rig.wait(200);

        expect(rig.console.commands, isEmpty);
        expect(gain(rig), 1);
        expect(rig.resultOf(hold.release()), const CommandAnswer.failed());
        expect(rig.refusals, [CommandReason.failed]);
      });
    });

    test('that starts without a link stays ended over a new one', () {
      inFakeTime((rig) {
        final hold = rig.app.hold(back: _level(1))..turn(_level(0.5));
        expect(hold.ended, isTrue);
        rig.link();

        hold.turn(_level(0.4));

        expect(rig.console.commands, isEmpty);
        expect(rig.refusals, [CommandReason.failed]);
        unawaited(hold.release());
      });
    });

    test('sends nothing while the console is quiet, and goes on after', () {
      inFakeTime((rig) {
        rig.link();
        final hold = rig.app.hold(back: _level(1));
        rig.console.answersClock = false;
        rig.wait(3600);
        expect(rig.app.state.link, ConsoleLinkStatus.quiet);
        hold
          ..turn(_level(0.5))
          ..turn(_level(0.4));
        expect(rig.console.commands, isEmpty);
        expect(gain(rig), 1);

        rig.console.answersClock = true;
        rig.wait(1100);
        expect(rig.refusals, [CommandReason.failed]);
        hold.turn(_level(0.3));
        expect(hold.ended, isFalse);
        expect(rig.console.commands.single.command, _level(0.3));
        unawaited(hold.release());
      });
    });
  });

  group('switchTrackMute', () {
    for (final (name, before, muted, steps) in [
      ('mutes a track, as one step to undo', trackOf(), true, 1),
      ('brings a muted track in, as one step', trackOf(muted: true), false, 1),
      (
        'mutes a track that Stop silenced, with no step to undo',
        trackOf(muted: true, parked: true),
        true,
        0,
      ),
    ]) {
      test(name, () {
        inFakeTime((rig) {
          rig
            ..link()
            ..console.patch({_track: before});
          unawaited(rig.app.switchTrackMute(0));
          expect(
            rig.console.commands.single.command,
            SetTrackMute(channel: 0, muted: muted),
          );
          rig.console.answer(_ok);
          expect(depth(rig), steps);
        });
      });
    }

    for (final state in [
      TrackState.empty,
      TrackState.recording,
      TrackState.overdubbing,
    ]) {
      test('sends nothing for a track that is ${state.name}', () {
        inFakeTime((rig) {
          rig
            ..link()
            ..console.patch({_track: trackOf(state: state)});
          unawaited(rig.app.switchTrackMute(0));
          expect(rig.console.commands, isEmpty);
        });
      });
    }

    test('sends nothing for a track that is gone', () {
      inFakeTime((rig) {
        rig.link();
        unawaited(rig.app.switchTrackMute(9));
        expect(rig.console.commands, isEmpty);
      });
    });
  });

  group('undo', () {
    test('takes a whole gesture back in one step', () {
      inFakeTime((rig) {
        final depths = <int>[];
        rig.link();
        final sub = rig.app.undoDepth.listen(depths.add);
        final hold = rig.app.hold(back: _level(1));
        for (final value in [0.9, 0.8, 0.7]) {
          hold.turn(_level(value));
          rig.wait(40);
          obey(rig, trackOf(gain: value));
        }
        unawaited(hold.release());
        rig.async.flushMicrotasks();
        expect(depths, [0, 1]);

        unawaited(rig.app.undo());
        rig.async.flushMicrotasks();

        expect(rig.console.commands.last.command, _level(1));
        expect(depths, [0, 1, 0]);
        obey(rig, trackOf());
        unawaited(rig.app.undo());
        rig.async.flushMicrotasks();
        expect(rig.console.commands, hasLength(4));
        unawaited(sub.cancel());
      });
    });

    test('takes back what was just tapped, while more taps could follow', () {
      inFakeTime((rig) {
        rig.link();
        unawaited(rig.app.edit(_level(0.5), back: _level(1)));
        obey(rig, trackOf(gain: 0.5));
        final hold = rig.app.hold(back: const SetTempo(100), isTaps: true)
          ..turn(const SetTempo(101));

        unawaited(rig.app.undo());
        rig.async.flushMicrotasks();
        // Its answer is still on the way, and the next tap is another go.
        expect(rig.console.commands.last.command, const SetTempo(101));
        expect(hold.ended, isTrue);
        obey(rig, transportOf(bpm: 101), key: StateKeys.transport);

        expect(rig.console.commands.last.command, const SetTempo(100));
        expect(depth(rig), 1);
      });
    });

    test('leaves a control alone that a finger is on', () {
      inFakeTime((rig) {
        rig.link();
        unawaited(rig.app.edit(const SetTempo(120), back: const SetTempo(100)));
        obey(rig, transportOf(bpm: 120), key: StateKeys.transport);
        final hold = rig.app.hold(back: _level(1))..turn(_level(0.5));
        obey(rig, trackOf(gain: 0.5));

        unawaited(rig.app.undo());
        rig.async.flushMicrotasks();
        expect(rig.console.commands.last.command, const SetTempo(100));
        expect(hold.ended, isFalse);

        rig.wait(40);
        hold.turn(_level(0.3));
        expect(rig.console.commands.last.command, _level(0.3));
        unawaited(hold.release());
      });
    });

    test('uses the key of the console where it gives one', () {
      inFakeTime((rig) {
        rig.link();
        unawaited(rig.app.send(const RemovePedal(chain: 'track:0', slot: 'a')));
        rig.console.answer(const CommandAnswer.ok(undo: 'key-1'));

        unawaited(rig.app.undo());
        rig.async.flushMicrotasks();
        expect(rig.console.commands.last.command, const UndoEdit('key-1'));

        // Taking it back is no step itself.
        rig.console.answer(const CommandAnswer.ok(undo: 'key-2'));
        expect(depth(rig), 0);
      });
    });

    test('has no step for what the console did not do', () {
      inFakeTime((rig) {
        rig.link();
        unawaited(rig.app.edit(_level(0.5), back: _level(1)));
        rig.console.answer(const CommandAnswer.refused(CommandReason.locked));

        expect(depth(rig), 0);
      });
    });

    test('has no step for a tap that needs none', () {
      inFakeTime((rig) {
        rig.link();
        unawaited(rig.app.send(const Stop()));
        rig.console.answer(_ok);

        expect(depth(rig), 0);
      });
    });

    test('takes two steps back one after the other', () {
      inFakeTime((rig) {
        rig.link();
        for (final (from, to) in [(1.0, 0.5), (0.5, 0.2)]) {
          unawaited(rig.app.edit(_level(to), back: _level(from)));
          obey(rig, trackOf(gain: to));
        }

        // Both before the console did the first.
        unawaited(rig.app.undo());
        unawaited(rig.app.undo());
        rig.async.flushMicrotasks();
        expect(rig.console.commands, hasLength(3));
        obey(rig, trackOf(gain: 0.5));

        expect(rig.console.commands.last.command, _level(1));
      });
    });

    test('goes past a step whose control someone else moved', () {
      inFakeTime((rig) {
        rig.link();
        unawaited(rig.app.edit(const SetTempo(120), back: const SetTempo(100)));
        obey(rig, transportOf(bpm: 120), key: StateKeys.transport);
        unawaited(rig.app.edit(_level(0.5), back: _level(1)));
        obey(rig, trackOf(gain: 0.5));
        rig.console.patch({_track: trackOf(gain: 0.6)});

        unawaited(rig.app.undo());
        rig.async.flushMicrotasks();

        expect(rig.console.commands.last.command, const SetTempo(100));
        expect(depth(rig), 0);
      });
    });

    test('keeps the last 40 steps', () {
      inFakeTime((rig) {
        rig.link();
        for (var step = 0; step < 45; step++) {
          unawaited(rig.app.send(const AddKit('a')));
          rig.console.answer(CommandAnswer.ok(undo: '$step'));
        }
        expect(depth(rig), 40);

        for (var step = 0; step < 41; step++) {
          unawaited(rig.app.undo());
          rig.async.flushMicrotasks();
          rig.console.answer(_ok);
        }

        expect(rig.console.commands.last.command, const UndoEdit('5'));
      });
    });

    test('says when the console refuses it', () {
      inFakeTime((rig) {
        rig.link();
        unawaited(rig.app.send(const AddKit('a')));
        rig.console.answer(const CommandAnswer.ok(undo: 'key'));
        unawaited(rig.app.undo());
        rig.async.flushMicrotasks();

        rig.console.answer(const CommandAnswer.refused(CommandReason.notFound));

        expect(rig.refusals, [CommandReason.notFound]);
      });
    });

    test('keeps its steps while the console is quiet', () {
      inFakeTime((rig) {
        rig.link();
        unawaited(rig.app.edit(_level(0.5), back: _level(1)));
        obey(rig, trackOf(gain: 0.5));
        rig.console.answersClock = false;
        rig.wait(3600);
        expect(rig.app.state.link, ConsoleLinkStatus.quiet);

        unawaited(rig.app.undo());
        rig.async.flushMicrotasks();

        expect(rig.refusals, [CommandReason.failed]);
        expect(rig.console.commands, hasLength(1));
        expect(depth(rig), 1);
      });
    });

    test('has no steps after a new session, or over a new link', () {
      for (final startOver in <void Function(Rig)>[
        (rig) => rig.console.patch(const {}, revision: 2),
        (rig) => rig.console.link.end(),
      ]) {
        inFakeTime((rig) {
          rig.link();
          unawaited(rig.app.edit(_level(0.5), back: _level(1)));
          obey(rig, trackOf(gain: 0.5));
          expect(depth(rig), 1);

          startOver(rig);
          rig.wait(700);

          expect(depth(rig), 0);
          expect(rig.app.state.link, ConsoleLinkStatus.online);
        });
      }
    });

    test('has no step for an answer that came after a new session', () {
      inFakeTime((rig) {
        rig.link();
        unawaited(rig.app.edit(_level(0.5), back: _level(1)));
        rig.console
          ..patch(const {}, revision: 2)
          ..answer(_ok);

        expect(depth(rig), 0);
      });
    });

    for (final command in const [OpenSession('b'), UnknownCommand('later')]) {
      test(
        'of ${command.kind}, which no value shows, sends what was given',
        () {
          inFakeTime((rig) {
            rig.link();
            unawaited(rig.app.edit(command, back: const OpenSession('a')));
            rig.console.answer(_ok);

            unawaited(rig.app.undo());
            rig.async.flushMicrotasks();

            expect(rig.console.commands.last.command, const OpenSession('a'));
          });
        },
      );
    }

    const input = 'input/1';
    const output = 'output/1';
    for (final (command, back, key, before, after)
        in <(Command, Command, String, StateValue, StateValue)>[
          (_level(0.5), _level(1), _track, trackOf(), trackOf(gain: 0.5)),
          (
            const SetTrackPan(channel: 0, pan: 1),
            const SetTrackPan(channel: 0, pan: 0),
            _track,
            trackOf(),
            trackOf(pan: 1),
          ),
          (
            const SetTrackMute(channel: 0, muted: true),
            const SetTrackMute(channel: 0, muted: false),
            _track,
            trackOf(),
            trackOf(muted: true),
          ),
          (
            const SetInputRecords(input: 1, channel: 0, on: true),
            const SetInputRecords(input: 1, channel: 0, on: false),
            _track,
            trackOf(),
            trackOf(inputs: const [1]),
          ),
          (
            const SetInputLevel(input: 1, gain: 0.5),
            const SetInputLevel(input: 1, gain: 1),
            input,
            inputOf(),
            inputOf(gain: 0.5),
          ),
          (
            const SetInputPan(input: 1, pan: -1),
            const SetInputPan(input: 1, pan: 0),
            input,
            inputOf(),
            inputOf(pan: -1),
          ),
          (
            const SetInputMute(input: 1, muted: true),
            const SetInputMute(input: 1, muted: false),
            input,
            inputOf(),
            inputOf(muted: true),
          ),
          (
            const SetInputHeard(input: 1, heard: InputHeard.auto),
            const SetInputHeard(input: 1, heard: InputHeard.on),
            input,
            inputOf(),
            inputOf(heard: InputHeard.auto),
          ),
          (
            const SetMonitorThrough(channel: 1, mode: MonitorThrough.armed),
            const SetMonitorThrough(channel: 1, mode: MonitorThrough.off),
            StateKeys.listen,
            listenOf(),
            listenOf(through: MonitorThrough.armed),
          ),
          (
            const SetTrackSolo(channel: 1, solo: true),
            const SetTrackSolo(channel: 1, solo: false),
            StateKeys.listen,
            listenOf(),
            listenOf(solo: true),
          ),
          (
            const SetOutputLevel(output: 1, gain: 0.5),
            const SetOutputLevel(output: 1, gain: 1),
            output,
            outputOf(),
            outputOf(gain: 0.5),
          ),
          (
            const SetOutputPan(output: 1, pan: -1),
            const SetOutputPan(output: 1, pan: 0),
            output,
            outputOf(),
            outputOf(pan: -1),
          ),
          (
            const SetOutputMute(output: 1, muted: true),
            const SetOutputMute(output: 1, muted: false),
            output,
            outputOf(),
            outputOf(muted: true),
          ),
          (
            const SetOutputMono(output: 1, mono: true),
            const SetOutputMono(output: 1, mono: false),
            output,
            outputOf(),
            outputOf(mono: true),
          ),
          (
            const SetBackingLevel(2),
            const SetBackingLevel(1),
            StateKeys.backing,
            const BackingInfo(gain: 1, pan: 0),
            const BackingInfo(gain: 2, pan: 0),
          ),
          (
            const SetBackingPan(1),
            const SetBackingPan(0),
            StateKeys.backing,
            const BackingInfo(gain: 1, pan: 0),
            const BackingInfo(gain: 1, pan: 1),
          ),
          (
            const SetClickPan(1),
            const SetClickPan(0),
            StateKeys.clickPan,
            const ClickPanInfo(pan: 0),
            const ClickPanInfo(pan: 1),
          ),
          (
            const SetFadeTime(time: 2),
            const SetFadeTime(time: 1),
            StateKeys.fade,
            fadeOf(),
            fadeOf(time: 2),
          ),
          (
            const SetFadeTime(channel: 1, time: 2),
            const SetFadeTime(channel: 1, time: null),
            StateKeys.fade,
            fadeOf(own: {0: 4}),
            fadeOf(own: {0: 4, 1: 2}),
          ),
          (
            const SetFadeUnit(FadeUnit.seconds),
            const SetFadeUnit(FadeUnit.loops),
            StateKeys.fade,
            fadeOf(),
            fadeOf(unit: FadeUnit.seconds),
          ),
          (
            const SetTrackReversed(channel: 1, reversed: true),
            const SetTrackReversed(channel: 1, reversed: false),
            StateKeys.directions,
            directionsOf(),
            directionsOf(reversed: true),
          ),
          (
            const SetTempo(90),
            const SetTempo(100),
            StateKeys.transport,
            transportOf(),
            transportOf(bpm: 90),
          ),
          (
            const SetSignature(numerator: 7, denominator: 8),
            const SetSignature(numerator: 4, denominator: 4),
            StateKeys.transport,
            transportOf(),
            transportOf(numerator: 7, denominator: 8),
          ),
          (
            const SetClickMode(ClickMode.playRec),
            const SetClickMode(ClickMode.off),
            StateKeys.click,
            clickOf(),
            clickOf(mode: ClickMode.playRec),
          ),
          (
            const SetClickLevel(2),
            const SetClickLevel(1),
            StateKeys.click,
            clickOf(),
            clickOf(gain: 2),
          ),
          (
            const SetRecordTiming(RecordTiming.bar),
            const SetRecordTiming(RecordTiming.immediately),
            StateKeys.click,
            clickOf(),
            clickOf(timing: RecordTiming.bar),
          ),
          (
            const SetTrackTiming(channel: 1, timing: RecordTiming.bar),
            const SetTrackTiming(channel: 1, timing: null),
            StateKeys.recording,
            recordingOf(),
            recordingOf(ownTimings: const {1: RecordTiming.bar}),
          ),
          (
            const SetTakeStart(countIn: 2, onSound: false),
            const SetTakeStart(countIn: 0, onSound: true),
            StateKeys.recording,
            recordingOf(onSound: true),
            recordingOf(countIn: 2),
          ),
          (
            const SetSecondPress(overdubs: true),
            const SetSecondPress(overdubs: false),
            StateKeys.recording,
            recordingOf(),
            recordingOf(overdubs: true),
          ),
          (
            const SetLoopLength(bars: 8),
            const SetLoopLength(bars: 0),
            StateKeys.recording,
            recordingOf(),
            recordingOf(bars: 8),
          ),
          (
            const SetLoopLength(channel: 1, bars: 0),
            const SetLoopLength(channel: 1, bars: null),
            StateKeys.recording,
            recordingOf(),
            recordingOf(ownBars: const {1: 0}),
          ),
          (
            const SetLayerFade(percent: 30),
            const SetLayerFade(percent: 0),
            StateKeys.recording,
            recordingOf(),
            recordingOf(fade: 30),
          ),
          (
            const SetLayerFade(channel: 1, percent: 30),
            const SetLayerFade(channel: 1, percent: null),
            StateKeys.recording,
            recordingOf(ownFades: const {2: 5}),
            recordingOf(ownFades: const {1: 30, 2: 5}),
          ),
          (
            const SetTrackStart(TrackStart.aligned),
            const SetTrackStart(TrackStart.immediate),
            StateKeys.playback,
            playbackOf(),
            playbackOf(start: TrackStart.aligned),
          ),
          (
            const SetTrackStop(TrackStop.fade),
            const SetTrackStop(TrackStop.now),
            StateKeys.playback,
            playbackOf(),
            playbackOf(stop: TrackStop.fade),
          ),
          (
            const SetStopInTracks(StopInTracks.stop),
            const SetStopInTracks(StopInTracks.mute),
            StateKeys.playback,
            playbackOf(),
            playbackOf(stopInTracks: StopInTracks.stop),
          ),
          (
            const SetPlaysOnce(once: true),
            const SetPlaysOnce(once: false),
            StateKeys.playback,
            playbackOf(),
            playbackOf(once: true),
          ),
          (
            const SetPlaysOnce(channel: 1, once: false),
            const SetPlaysOnce(channel: 1, once: null),
            StateKeys.playback,
            playbackOf(),
            playbackOf(ownOnce: const {1: false}),
          ),
          (
            const SetFollowsTempo(follows: false),
            const SetFollowsTempo(follows: true),
            StateKeys.playback,
            playbackOf(),
            playbackOf(follows: false),
          ),
          (
            const SetFollowsTempo(channel: 1, follows: true),
            const SetFollowsTempo(channel: 1, follows: null),
            StateKeys.playback,
            playbackOf(),
            playbackOf(ownFollows: const {1: true}),
          ),
          (
            const SetPitchMode(pitch: PitchMode.followsSpeed),
            const SetPitchMode(pitch: PitchMode.unchanged),
            StateKeys.playback,
            playbackOf(),
            playbackOf(pitch: PitchMode.followsSpeed),
          ),
          (
            const SetPitchMode(channel: 1, pitch: PitchMode.unchanged),
            const SetPitchMode(channel: 1, pitch: null),
            StateKeys.playback,
            playbackOf(),
            playbackOf(ownPitches: const {1: PitchMode.unchanged}),
          ),
          (
            const SetQuantize(
              quantize: LoopQuantize(LoopQuantizeNote.off, amount: 50),
            ),
            const SetQuantize(quantize: LoopQuantize.off),
            StateKeys.playback,
            playbackOf(),
            playbackOf(
              quantize: const LoopQuantize(LoopQuantizeNote.off, amount: 50),
            ),
          ),
          (
            const SetQuantize(channel: 1, quantize: LoopQuantize.off),
            const SetQuantize(channel: 1, quantize: null),
            StateKeys.playback,
            playbackOf(
              ownQuantizes: const {2: LoopQuantize(LoopQuantizeNote.quarter)},
            ),
            playbackOf(
              ownQuantizes: const {
                1: LoopQuantize.off,
                2: LoopQuantize(LoopQuantizeNote.quarter),
              },
            ),
          ),
          (
            const SetLoopMode(LooperMode.sync),
            const SetLoopMode(LooperMode.multi),
            StateKeys.rig,
            rigIn(LooperMode.multi),
            rigIn(LooperMode.sync),
          ),
          (
            const SetTimingSource(1),
            const SetTimingSource(0),
            StateKeys.loopModes,
            modesOf(source: 0),
            modesOf(source: 1),
          ),
          (
            const SetRhythmTrack(channel: 1, rhythm: true),
            const SetRhythmTrack(channel: 1, rhythm: false),
            StateKeys.loopModes,
            modesOf(),
            modesOf(rhythm: const {1}),
          ),
          (
            const SetKitSound(kit: 'kit-1', sound: 'b'),
            const SetKitSound(kit: 'kit-1', sound: 'a'),
            StateKeys.instruments,
            kitsOf('a'),
            kitsOf('b'),
          ),
        ]) {
      test('of ${command.kind} leaves alone what someone else did', () {
        for (final othersMoved in [false, true]) {
          inFakeTime((rig) {
            rig.console.state[key] = before;
            rig.link();
            unawaited(rig.app.edit(command, back: back));
            obey(rig, after, key: key);
            if (othersMoved) rig.console.patch({key: before});

            unawaited(rig.app.undo());
            rig.async.flushMicrotasks();

            expect(
              rig.console.commands.last.command,
              othersMoved ? command : back,
            );
          });
        }
      });

      if (command
          case SetTrackLevel() ||
              SetTrackPan() ||
              SetInputLevel() ||
              SetInputPan() ||
              SetOutputLevel() ||
              SetOutputPan() ||
              SetBackingLevel() ||
              SetBackingPan() ||
              SetClickPan() ||
              SetFadeTime() ||
              SetLayerFade() ||
              SetQuantize() ||
              SetTempo() ||
              SetClickLevel()) {
        test('of ${command.kind}: a finger on it has its value at once', () {
          inFakeTime((rig) {
            rig.console.state[key] = before;
            rig.link();

            final hold = rig.app.hold(back: back)..turn(command);
            expect(rig.app.value(key), after);

            rig.console.patch(const {}, revision: 2);
            expect(rig.app.value(key), before);
            unawaited(hold.release());
          });
        });
      }
    }

    test('a finger on how far notes move leaves the note to others', () {
      inFakeTime((rig) {
        rig.console.state[StateKeys.playback] = playbackOf(
          quantize: const LoopQuantize(LoopQuantizeNote.quarter),
        );
        rig.link();
        final hold =
            rig.app.hold(
              back: const SetQuantize(
                quantize: LoopQuantize(LoopQuantizeNote.quarter),
              ),
            )..turn(
              const SetQuantize(
                quantize: LoopQuantize(LoopQuantizeNote.quarter, amount: 60),
              ),
            );

        rig.console.patch({
          StateKeys.playback: playbackOf(
            quantize: const LoopQuantize(LoopQuantizeNote.eighth),
          ),
        });

        expect(
          rig.app.value<PlaybackInfo>(StateKeys.playback)?.quantize,
          const LoopQuantize(LoopQuantizeNote.eighth, amount: 60),
        );
        unawaited(hold.release());
      });
    });
  });
}
