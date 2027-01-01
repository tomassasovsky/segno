import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:test/test.dart';

import '../helpers/rig.dart';

const _anchors = Anchors(
  at: 0,
  tracks: {0: LoopAnchor(at: 0, position: 0, lapMicros: 8000000)},
);

void main() {
  /// The commands of one device, numbered.
  Do Function(Command command, {int? revision, int age}) player(Rig rig) {
    var id = 0;
    return (command, {revision, age = 0}) => Do(
      id: ++id,
      revision: revision ?? rig.console.revision,
      at: rig.now - age * 1000,
      command: command,
    );
  }

  group('A link', () {
    test('begins with the welcome and the whole state', () {
      inFakeTime((rig) {
        rig.start();
        final link = rig.online();
        final Welcome(:consoleName, :boot) = link.got.first as Welcome;
        expect(consoleName, 'Segno');
        expect(boot, isNotEmpty);
        expect(link.got[1], Snapshot(revision: 1, state: rig.console.state));
        expect(link.got, hasLength(2));
        expect(rig.state.connected, {link.deviceId});
      });
    });

    test('says which version the console speaks to another one', () {
      inFakeTime((rig) {
        rig.start();
        final link = rig.connect(rig.paired())
          ..say(
            const ClientHello(
              app: '2.0.0',
              language: 'en',
              protocol: kCompanionProtocolVersion + 1,
            ),
          );
        rig.wait(100);
        expect(link.got, [
          const ServerBye(
            ByeReason.wrongVersion,
            protocol: kCompanionProtocolVersion,
          ),
        ]);
        expect(link.isClosed, isTrue);
        expect(rig.state.connected, isEmpty);
      });
    });

    test('ends for what is not the protocol', () {
      const hello = ClientHello(app: '1.0.0', language: 'en');
      for (final (name, act) in <(String, void Function(FakeConnection))>[
        ('silence', (_) {}),
        ('a page before the hello', (c) => c.say(const Watch(.mix))),
        (
          'two hellos',
          (c) => c
            ..say(hello)
            ..say(hello),
        ),
        ('garbage', (c) => c.garble()),
      ]) {
        inFakeTime((rig) {
          rig.start();
          final link = rig.connect(rig.paired());
          act(link);
          rig.wait(3100);
          expect(link.got.last, const ServerBye(.badMessage), reason: name);
          expect(link.isClosed, isTrue, reason: name);
        });
      }
    });

    test('ends without a word when the device goes', () {
      for (final leave in <void Function(FakeConnection)>[
        (link) => link.say(const ClientBye()),
        (link) => link.hangUp(),
      ]) {
        inFakeTime((rig) {
          rig.start();
          final link = rig.online()..take();
          leave(link);
          rig.wait(100);
          expect(link.got, isEmpty);
          expect(link.isClosed, isTrue);
          expect(rig.state.connected, isEmpty);
          expect(rig.console.isWatched, isFalse);
        });
      }
    });

    test('of the same device takes the place of the older one', () {
      inFakeTime((rig) {
        rig.start();
        final older = rig.online();
        final newer = rig.online(deviceId: older.deviceId);
        expect(older.got.last, const ServerBye(ByeReason.replaced));
        expect(older.isClosed, isTrue);
        expect(newer.got, [isA<Welcome>(), isA<Snapshot>()]);
        expect(rig.state.connected, {newer.deviceId});
      });
    });

    test('is for four devices at once', () {
      inFakeTime((rig) {
        rig.start();
        final links = [
          for (final name in ['a', 'b', 'c', 'd'])
            rig.online(deviceId: rig.paired(name)),
        ];
        final fifth = rig.paired('e');
        expect(rig.requests.mayConnect(fifth), isFalse);
        expect(rig.requests.mayConnect(links.first.deviceId), isTrue);
        links.first.hangUp();
        rig.wait(100);
        expect(rig.requests.mayConnect(fifth), isTrue);
      });
    });

    test('that breaks is closed and logged', () {
      inFakeTime((rig) {
        rig.start();
        final link = rig.online()..breakDown();
        rig.wait(100);
        expect(link.isClosed, isTrue);
        expect(rig.state.connected, isEmpty);
        expect(rig.log.single, contains('broken pipe'));
      });
    });

    test('that does not close well takes nothing down', () {
      inFakeTime((rig) {
        rig.start();
        rig.online()
          ..closeFailure = Exception('reset')
          ..hangUp();
        rig.wait(100);
        expect(rig.state.connected, isEmpty);
        expect(rig.log.single, contains('reset'));
      });
    });

    test('ends when the console cannot be read, and logs it once', () {
      for (final change in [true, false]) {
        inFakeTime((rig) {
          rig.start();
          final link = rig.online();
          rig.console.failure = Exception('engine');
          // Either the state or the playheads are read first.
          if (change) rig.console.change();
          rig.wait(1000);
          expect(link.isClosed, isTrue);
          expect(rig.log, everyElement(contains('engine')));
          expect(rig.log, hasLength(lessThanOrEqualTo(2)));

          rig.console.failure = null;
          expect(rig.online(deviceId: link.deviceId).got, hasLength(2));
        });
      }
    });
  });

  group('The state', () {
    test('goes out as the keys that changed', () {
      inFakeTime((rig) {
        rig.start();
        final link = rig.online()..take();
        rig.console.state.remove(StateKeys.click);
        rig.console.change({StateKeys.track(1): track('Bass')});
        rig.wait(100);
        expect(link.take(), [
          Patch(
            revision: 1,
            state: {StateKeys.track(1): track('Bass'), StateKeys.click: null},
          ),
        ]);
      });
    });

    test('is not sent again when nothing changed, for 10 s', () {
      inFakeTime((rig) {
        rig.start();
        rig.console.waves[0] = wave(0, [1, 2]);
        final link = rig.online()..say(const Watch(CompanionPage.mix));
        rig
          ..wait(1000)
          ..console.nextAnchors = _anchors
          ..wait(100);
        link.take();
        for (var second = 0; second < 10; second++) {
          rig.console.change();
          link.say(ClockAsk(rig.now));
          rig.wait(1000);
        }
        expect(link.got, isEmpty);
      });
    });

    test('leaves at most every 33 ms, the last change included', () {
      inFakeTime((rig) {
        rig.start();
        final link = rig.online()..take();
        for (var i = 1; i <= 100; i++) {
          rig.console.change({StateKeys.click: click(i / 100)});
          rig.wait(1);
        }
        rig.wait(100);
        expect(link.got.length, inInclusiveRange(4, 5));
        expect(
          link.got.last,
          Patch(revision: 1, state: {StateKeys.click: click(1)}),
        );
      });
    });

    test('waits for a socket that takes nothing, and is then the newest', () {
      inFakeTime((rig) {
        rig.start();
        final link = rig.online()
          ..take()
          ..stall();
        for (var i = 1; i <= 50; i++) {
          rig.console.change({StateKeys.click: click(i / 50)});
          rig.wait(100);
        }
        expect(link.take(), hasLength(1));
        expect(rig.console.viewReads, lessThanOrEqualTo(4));

        link.release();
        rig.wait(100);
        expect(link.got, [
          Patch(revision: 1, state: {StateKeys.click: click(1)}),
        ]);
      });
    });

    test(
      'of a new session goes out in one patch, also when it is the same',
      () {
        inFakeTime((rig) {
          rig.start();
          final link = rig.online()..take();
          rig.console
            ..revision = 2
            ..change();
          rig.wait(100);
          expect(link.take(), [const Patch(revision: 2, state: {})]);
        });
      },
    );

    test('has the open board, and the shelf from the first Sounds on', () {
      inFakeTime((rig) {
        rig.start();
        final link = rig.online(language: 'es')
          ..take()
          ..say(const Watch(CompanionPage.sounds, board: 'track:0'));
        rig.wait(100);
        final patch = link.take().first as Patch;
        final board = patch.state[StateKeys.board('track:0')]! as BoardInfo;
        expect(board.sound.name, 'es');
        expect(patch.state.keys, contains(StateKeys.shelf));

        link.say(const Watch(CompanionPage.mix, board: 'nonsense'));
        rig.wait(100);
        expect(
          link.take().first,
          Patch(revision: 1, state: {StateKeys.board('track:0'): null}),
        );
      });
    });

    test('has the shelf for Takes too, where Edit adds pedals', () {
      inFakeTime((rig) {
        rig.start();
        final link = rig.online()
          ..take()
          ..say(const Watch(CompanionPage.takes));
        rig.wait(100);
        final patch = link.take().first as Patch;
        expect(patch.state.keys, contains(StateKeys.shelf));
      });
    });

    test('is whole for a second link, and each gets its own patches', () {
      inFakeTime((rig) {
        rig.start();
        final tablet = rig.online(deviceId: rig.paired());
        rig.console.change({StateKeys.click: click(0.5)});
        rig.wait(100);
        final phone = rig.online(deviceId: rig.paired('phone'));
        expect(phone.got, [
          isA<Welcome>(),
          Snapshot(revision: 1, state: rig.console.state),
        ]);
        tablet.take();
        phone.take();

        tablet.say(const Watch(CompanionPage.sounds, board: 'track:0'));
        rig.wait(100);
        expect(tablet.got, isNotEmpty);
        expect(phone.got, isEmpty);
      });
    });

    test('is logged when the console says no more', () {
      inFakeTime((rig) {
        rig
          ..start()
          ..online()
          ..console.breakChanges()
          ..wait(100);
        expect(rig.log.single, contains('changes'));
      });
    });
  });

  group('A command', () {
    test('gets its result after the state it caused', () {
      inFakeTime((rig) {
        rig.start();
        rig.console.onRun = (command) async {
          // The bridge's own wait before the state shows it.
          await Future<void>.delayed(const Duration(milliseconds: 5));
          final gain = (command as SetClickLevel).gain;
          rig.console.change({StateKeys.click: click(gain)});
          return const .ok();
        };
        final give = player(rig);
        final link = rig.online()..take();
        for (var i = 0; i < 20; i++) {
          link.say(give(SetClickLevel(i / 20)));
          rig.wait(7);
        }
        rig.wait(100);

        final shown = <double>[];
        for (final message in link.got) {
          switch (message) {
            case Patch(:final state):
              shown.add((state[StateKeys.click]! as ClickInfo).gain);
            case Result(:final id):
              expect(shown.last, greaterThanOrEqualTo((id - 1) / 20));
            case _:
              fail('$message');
          }
        }
        expect(link.answers, hasLength(20));
      });
    });

    test('gets its result also while the state before it waits', () {
      inFakeTime((rig) {
        rig.start();
        final give = player(rig);
        final link = rig.online()
          ..take()
          ..stall();
        // This patch is on its way when the command changes the state again.
        rig.console.change({StateKeys.click: click(0.1)});
        rig
          ..wait(50)
          ..console.onRun = (_) async {
            rig.console.change({StateKeys.click: click(0.2)});
            return const .ok();
          };
        link.say(give(const SetClickLevel(0.2)));
        rig.wait(50);
        link.release();
        rig.wait(100);
        expect(link.got, [
          Patch(revision: 1, state: {StateKeys.click: click(0.1)}),
          Patch(revision: 1, state: {StateKeys.click: click(0.2)}),
          const Result(id: 1, answer: CommandAnswer.ok()),
        ]);
      });
    });

    test('that comes too late never runs', () {
      inFakeTime((rig) {
        rig.start();
        const hit = HitPad(kit: 'kit', note: 36, velocity: 100);
        final give = player(rig);
        final link = rig.online()
          ..say(give(hit, age: 300))
          ..say(give(const Stop(), age: 1100))
          ..say(give(hit, age: 200))
          ..say(give(const Stop(), age: 900));
        rig.wait(100);
        const tooLate = CommandAnswer.refused(CommandReason.tooLate);
        expect(link.answers, {
          1: tooLate,
          2: tooLate,
          3: const CommandAnswer.ok(),
          4: const CommandAnswer.ok(),
        });
        expect(rig.console.ran, [hit, const Stop()]);
      });
    });

    test('for an older session never runs', () {
      inFakeTime((rig) {
        rig.start();
        final give = player(rig);
        final link = rig.online()..take();
        rig.console.revision = 2;
        link.say(give(const Play(), revision: 1));
        rig.wait(100);
        expect(rig.console.ran, isEmpty);
        expect(link.got, [
          const Patch(revision: 2, state: {}),
          const Result(
            id: 1,
            answer: CommandAnswer.refused(CommandReason.staleRevision),
          ),
        ]);
      });
    });

    test('that breaks is answered and logged', () {
      inFakeTime((rig) {
        rig.start();
        final give = player(rig);
        final link = rig.online();
        rig.console.onRun = (_) => throw StateError('engine');
        link.say(give(const Play()));
        rig.wait(100);
        expect(link.answers, {1: const CommandAnswer.failed()});
        expect(rig.log.single, allOf(contains('play'), contains('engine')));
      });
    });

    test('starts in its turn, and the 65th that waits stops the reading', () {
      inFakeTime((rig) {
        rig.start();
        final running = <Completer<CommandAnswer>>[];
        rig.console.onRun = (_) => (running..add(Completer())).last.future;
        final give = player(rig);
        final link = rig.online();
        for (var i = 0; i < 70; i++) {
          link.say(give(SetTempo(30.0 + i)));
        }
        rig.settle();
        expect(link.isUnread, isTrue);
        expect(rig.console.ran, [
          for (var i = 0; i < 64; i++) SetTempo(30.0 + i),
        ]);

        running[5].complete(const .ok());
        rig.wait(100);
        expect(rig.console.ran, hasLength(65));
        expect(link.isUnread, isTrue);

        for (final command in [...running]) {
          if (!command.isCompleted) command.complete(const .ok());
        }
        rig.wait(100);
        expect(link.isUnread, isFalse);
        expect(rig.console.ran, hasLength(70));
      });
    });

    test('also waits while the socket does not take the results', () {
      inFakeTime((rig) {
        rig.start();
        final give = player(rig);
        final link = rig.online()..stall();
        for (var i = 0; i < 70; i++) {
          link.say(give(const SetTempo(90)));
        }
        rig.wait(200);
        expect(link.isUnread, isTrue);
        expect(rig.console.ran, hasLength(64));
        link.release();
        rig.wait(200);
        expect(link.answers, hasLength(70));
      });
    });
  });

  group('Undo', () {
    /// Gives each effects switch a key, `u1` on.
    void withKeys(Rig rig) {
      var last = 0;
      rig.console.onRun = (command) async => switch (command) {
        SetEffectsOn() => .ok(undo: 'u${++last}'),
        _ => const .ok(),
      };
    }

    const change = SetEffectsOn(spot: 'track:0', on: false);
    const notFound = CommandAnswer.refused(CommandReason.notFound);

    test('takes a key of its own link, once', () {
      inFakeTime((rig) {
        rig.start();
        withKeys(rig);
        final give = player(rig);
        final link = rig.online()..say(give(change));
        rig.wait(100);
        link
          ..say(give(const UndoEdit('u1')))
          ..say(give(const UndoEdit('u9')));
        rig.wait(100);
        link.say(give(const UndoEdit('u1')));
        rig.wait(100);
        expect(link.answers, {
          1: const CommandAnswer.ok(undo: 'u1'),
          2: const CommandAnswer.ok(),
          3: notFound,
          4: notFound,
        });
        expect(rig.console.ran, [change, const UndoEdit('u1')]);
      });
    });

    test('ends with the link and with the session', () {
      inFakeTime((rig) {
        rig.start();
        withKeys(rig);
        final give = player(rig);
        final first = rig.online()..say(give(change));
        rig.wait(100);
        final link = rig.online(deviceId: first.deviceId)
          ..say(give(const UndoEdit('u1')))
          ..say(give(change));
        rig.wait(100);
        rig.console.revision = 2;
        link.say(give(const UndoEdit('u2')));
        rig.wait(100);
        expect(link.answers[2], notFound);
        expect(link.answers[4], notFound);
      });
    });

    test('goes 40 steps back', () {
      inFakeTime((rig) {
        rig.start();
        withKeys(rig);
        final give = player(rig);
        final link = rig.online();
        for (var i = 0; i < 41; i++) {
          link.say(give(change));
        }
        rig.wait(100);
        link
          ..say(give(const UndoEdit('u1')))
          ..say(give(const UndoEdit('u2')));
        rig.wait(100);
        expect(link.answers[42], notFound);
        expect(link.answers[43], const CommandAnswer.ok());
      });
    });
  });

  group('What lives', () {
    test('sends levels only while a page shows them', () {
      inFakeTime((rig) {
        rig.start();
        rig.console.level = const LiveLevels(tracks: [9], inputs: {0: 3});
        final link = rig.online()..take();
        rig.wait(500);
        expect(link.got, isEmpty);
        expect(rig.console.levelReads, 0);

        final meters = Meters(rig.console.level);
        for (final page in [CompanionPage.mix, CompanionPage.sounds]) {
          link.say(Watch(page));
          rig.wait(200);
          expect(link.take(), contains(meters), reason: '$page');
        }
        link.say(const Watch(CompanionPage.words));
        rig
          ..console.level = const LiveLevels(tracks: [90], inputs: {})
          ..wait(200);
        expect(link.got, isEmpty);
      });
    });

    test('drops the peak of the time that nobody looked', () {
      inFakeTime((rig) {
        rig.start();
        rig.console.level = const LiveLevels(tracks: [255], inputs: {});
        final link = rig.online()
          ..take()
          ..say(const Watch(CompanionPage.mix));
        rig.settle();
        while (rig.console.levelReads == 0) {
          rig.wait(1);
        }
        rig.console.level = const LiveLevels(tracks: [4], inputs: {});
        rig.wait(200);
        expect(link.got.whereType<Meters>(), [Meters(rig.console.level)]);
      });
    });

    test('sends the highest level when the socket was slow', () {
      inFakeTime((rig) {
        rig.start();
        final link = rig.online()..say(const Watch(CompanionPage.sounds));
        rig.wait(200);
        link
          ..take()
          ..stall();
        for (final level in const [
          LiveLevels(tracks: [10], inputs: {0: 1}),
          LiveLevels(tracks: [200], inputs: {0: 5}),
          LiveLevels(tracks: [20, 7], inputs: {0: 2, 32: 8}),
        ]) {
          rig.console.level = level;
          rig.wait(33);
        }
        link
          ..take()
          ..release();
        rig.wait(60);
        expect(
          link.got.first,
          const Meters(LiveLevels(tracks: [200, 7], inputs: {0: 5, 32: 8})),
        );
      });
    });

    test('tells each link where the playheads are, a new one too', () {
      inFakeTime((rig) {
        rig.start();
        rig.console.nextAnchors = _anchors;
        final first = rig.online();
        expect(first.take().last, _anchors);
        final second = rig.online(deviceId: rig.paired('phone'));
        expect(second.take().last, _anchors);
        rig.wait(500);
        expect(first.got, isEmpty);

        const moved = Anchors(at: 5, tracks: {});
        rig.console.nextAnchors = moved;
        rig.wait(100);
        expect(first.got, [moved]);
        expect(second.got, [moved]);
      });
    });

    test('draws every track for the Mix page, and then what changed', () {
      inFakeTime((rig) {
        rig.start();
        rig.console
          ..state[StateKeys.track(1)] = track('Bass')
          ..waves[0] = wave(0, [1, 2, 3]);
        final link = rig.online()..take();
        rig.wait(500);
        expect(link.got.whereType<Wave>(), isEmpty);

        link.say(const Watch(CompanionPage.mix));
        rig.wait(100);
        expect(link.take().whereType<Wave>(), [
          wave(0, [1, 2, 3]),
          wave(1, []),
        ]);

        // The loop is gone, and a take on the other track came.
        rig.console.waves
          ..remove(0)
          ..[1] = wave(1, [7]);
        rig.wait(300);
        expect(link.take().whereType<Wave>(), [
          wave(0, []),
          wave(1, [7]),
        ]);
        rig.wait(1000);
        expect(link.got.whereType<Wave>(), isEmpty);
      });
    });

    test('says that a track that is gone has no loop, and draws it '
        'again', () {
      inFakeTime((rig) {
        rig.start();
        rig.console.waves[0] = wave(0, [1]);
        final link = rig.online()..say(const Watch(CompanionPage.mix));
        rig.wait(100);
        rig.console.state.remove(StateKeys.track(0));
        rig.console.change();
        rig.wait(400);
        expect(link.take().whereType<Wave>().last, wave(0, []));
        rig.console.change({StateKeys.track(0): track('Drums')});
        rig.wait(400);
        expect(link.got.whereType<Wave>(), [
          wave(0, [1]),
        ]);
      });
    });
  });
}
