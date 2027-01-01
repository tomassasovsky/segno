import 'dart:async';

import 'package:companion/edit/cubit/pedal_sounds.dart';
import 'package:companion/edit/pedals/edit_pedals.dart';
import 'package:companion/edit/pedals/pedal_changes.dart';
import 'package:companion/edit/pedals/track_boards.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:takes_repository/takes_repository.dart';

import '../drawn_edit.dart';
import '../drawn_pedals.dart';
import '../scripted_edits.dart';

class _MockConsoleRepository extends Mock implements ConsoleRepository;

const _place = 'track:$guitar';

/// The boards of an older take, whose files leave out what some pedals of the
/// guitar do.
final Map<String, TakeBoard> _olderBoards = {
  ...drawnBoards,
  _place: TakeBoard(
    board: drawnBoards[_place]!.board,
    knobs: drawnBoards[_place]!.knobs,
    presses: drawnBoards[_place]!.presses,
    sound: const RemadeNames(played: 'old', unmuted: 'old-un'),
  ),
};

/// The sounds of the pedals of an edit, with everything they talk to. It names
/// the sounds in the edit as the app does.
class _Rig {
  new(this.async) {
    when(() => console.state).thenAnswer((_) => ConsoleState(link: link));
    when(() => console.states).thenAnswer((_) => _states.stream);
    when(() => console.watchValue<ShelfInfo>(StateKeys.shelf))
        .thenAnswer((_) => shelf.stream);
    when(() => console.access).thenReturn(
      const ConsoleAccess(
        address: ConsoleAddress.pretend,
        consoleId: 'pretend',
        token: 'token',
      ),
    );
  }

  final FakeAsync async;
  final ScriptedEdits edits = ScriptedEdits();
  final ScriptedTakes takes = ScriptedTakes()..boards = drawnBoards;
  final ConsoleRepository console = _MockConsoleRepository();
  final StreamController<ConsoleState> _states = StreamController.broadcast(
    sync: true,
  );
  final StreamController<ShelfInfo> shelf = StreamController.broadcast(
    sync: true,
  );
  ConsoleLinkStatus link = ConsoleLinkStatus.online;

  EditHistory history = EditHistory(drawnEdit());
  EditPedals shown = const EditPedals();

  /// Everything it showed, in order.
  final List<EditPedals> shows = [];
  int pieces = 0;
  final List<(RemadeStep, int)> troubles = [];
  bool _isHeld = false;

  late final PedalSounds sounds = PedalSounds(
    takeId: 'take-1',
    takes: takes,
    edits: edits,
    console: console,
    language: 'en',
    onShown: (pedals) => shows.add(shown = pedals),
    onAnswered: _name,
    onPiece: () => pieces++,
    onTrouble: (why, track) => troubles.add((why, track)),
  );

  void _name() {
    final named = sounds.named(history);
    if (named == history) return;
    history = named;
    if (!_isHeld) sounds.follow(history.edit, isHeld: false);
  }

  void open() {
    unawaited(sounds.open(history.edit));
    async.flushMicrotasks();
  }

  void linkIs(ConsoleLinkStatus status) {
    link = status;
    _states.add(ConsoleState(link: status));
    async.flushMicrotasks();
  }

  PedalChains get chains => shown.known.chainsOf(history.edit.tracks[guitar])!;

  /// The player changes the pedals of the guitar.
  void change(PedalChains Function(PedalChains chains) to) {
    step(history.change(history.edit.setPedals(guitar, to(chains))));
  }

  /// Goes on with [next], as the app does after each step.
  void step(EditHistory next) {
    history = sounds.named(next);
    sounds.follow(history.edit, isHeld: _isHeld = false);
    async.flushMicrotasks();
  }

  /// The finger is at [setting] of the mix of the chorus.
  void turn(double setting) {
    sounds.follow(
      history.edit.setPedals(guitar, chains.turned(chorus, 2, setting)),
      isHeld: _isHeld = true,
    );
    async.flushMicrotasks();
  }

  void wait([int milliseconds = 500]) =>
      async.elapse(Duration(milliseconds: milliseconds));

  RemadeSound? get sound => history.edit.tracks[guitar].pedals?.sound;
}

final String chorus = slotOf(guitar, 'Chorus');
final String delay = slotOf(guitar, 'Delay');

void main() {
  group(PedalSounds, () {
    void inFakeTime(void Function(_Rig rig) body) => fakeAsync((async) {
      final rig = _Rig(async);
      body(rig);
      unawaited(rig.sounds.close());
      async.flushMicrotasks();
      expect(async.pendingTimers, isEmpty);
    });

    group('open', () {
      test('shows the pedals of the take, and keeps them on the device', () {
        inFakeTime((rig) {
          rig.open();
          expect(rig.shown.isConnected, isTrue);
          expect(rig.shown.known.taken, drawnBoards);
          expect(rig.takes.known.taken, drawnBoards);
          expect(rig.shown.coming, isEmpty);
          rig.wait();
          expect(rig.takes.told, isEmpty);
          expect(rig.takes.fetches, isEmpty);
        });
      });

      test('keeps the sounds that the edit still has, and only those', () {
        inFakeTime((rig) {
          const sound = RemadeSound(played: 'a', unmuted: 'b');
          rig.history = EditHistory(
            drawnEdit().setPedals(guitar, {_place: const []}).nameSound(
              guitar,
              {_place: const []},
              sound,
            ),
          );
          unawaited(rig.sounds.open(rig.history.edit));
          rig.async.flushMicrotasks();
          expect(rig.takes.kept, [
            {'a', 'b'},
          ]);
        });
      });

      test('shows what the device kept while no console is there', () {
        inFakeTime((rig) {
          rig
            ..link = ConsoleLinkStatus.searching
            ..takes.known = KnownPedals(taken: drawnBoards)
            ..open();
          expect(rig.shown.isConnected, isFalse);
          expect(rig.shown.isLoading, isFalse);
          expect(rig.shown.known.taken, drawnBoards);
        });
      });

      test('asks again while the console does not have the take', () {
        inFakeTime((rig) {
          rig
            ..takes.boards = null
            ..open();
          expect(rig.shown.isConnected, isFalse);
          expect(rig.shown.isLoading, isFalse);
          rig
            ..takes.boards = drawnBoards
            ..wait(5000);
          expect(rig.shown.isConnected, isTrue);
        });
      });

      test('has the shelf of the console', () {
        inFakeTime((rig) {
          rig.open();
          expect(rig.shown.shelf, isNull);
          rig.shelf.add(drawnShelf);
          expect(rig.shown.shelf, drawnShelf);
        });
      });

      test('gives an older take the sound that its files leave out', () {
        inFakeTime((rig) {
          rig
            ..takes.boards = _olderBoards
            ..open();
          expect(rig.sound?.played, 'old');
          expect(rig.history.canUndo, isFalse);
          rig.wait();
          expect(rig.takes.told, isEmpty);
          expect(rig.takes.fetches.single.name, 'old');
        });
      });
    });

    test('an older take sounds as it did without the console too', () {
      inFakeTime((rig) {
        rig
          ..link = ConsoleLinkStatus.searching
          ..takes.known = KnownPedals(taken: _olderBoards)
          ..open();
        expect(rig.sound?.played, 'old');
        expect(rig.history.canUndo, isFalse);
      });
    });

    test('a step while it still opens leaves what the device keeps', () {
      inFakeTime((rig) {
        rig.takes.known = KnownPedals(taken: drawnBoards);
        rig.link = ConsoleLinkStatus.searching;
        unawaited(rig.sounds.open(rig.history.edit));
        rig.step(
          rig.history.change(rig.history.edit.mixTrack(guitar, muted: true)),
        );
        expect(rig.takes.known.taken, drawnBoards);
        expect(rig.shown.known.taken, drawnBoards);
      });
    });

    group('follow', () {
      test('tells the console a change at once, and names its sound', () {
        inFakeTime((rig) {
          rig
            ..open()
            ..change((chains) => chains.switched(delay, on: false));
          expect(rig.takes.told.single.track, _place);
          expect(rig.sound, isNotNull);
          expect(rig.shown.known.changed.keys, [_place]);
          expect(rig.shown.coming[guitar]!.played, hasLength(7));
        });
      });

      test('gets the sound once the pedals stayed as they are', () {
        inFakeTime((rig) {
          rig
            ..open()
            ..change((chains) => chains.switched(delay, on: false))
            ..wait(400)
            ..change((chains) => chains.switched(chorus, on: false))
            ..wait(400);
          expect(rig.takes.fetches, isEmpty);
          rig.wait(100);
          expect(rig.takes.fetches.single.name, rig.sound!.played);
        });
      });

      test('gets both sounds when a muted square is brought in', () {
        inFakeTime((rig) {
          rig.open();
          final keys = rig.shown.known.chainsOf(rig.history.edit.tracks[3])!;
          rig
            ..step(
              rig.history.change(
                rig.history.edit
                    .setPedals(3, keys.without(slotOf(3, 'Reverb')))
                    .bringIn((column: 5, track: 3), EditScope.here),
              ),
            )
            ..wait();
          expect(rig.takes.fetches, hasLength(2));
          expect(rig.shown.coming[3]!.total, 14);
        });
      });

      test('stops a sound that nobody needs any more', () {
        inFakeTime((rig) {
          rig
            ..open()
            ..change((chains) => chains.switched(delay, on: false))
            ..wait()
            ..change((chains) => chains.switched(chorus, on: false));
          expect(rig.takes.fetches.single.isStopped, isTrue);
          rig.wait();
          expect(rig.takes.fetches.last.isStopped, isFalse);
        });
      });

      test('needs nothing for what is taken back', () {
        inFakeTime((rig) {
          rig
            ..open()
            ..change((chains) => chains.switched(delay, on: false))
            ..step(rig.history.undo())
            ..wait();
          expect(rig.shown.coming, isEmpty);
          expect(rig.takes.fetches, isEmpty);
          rig
            ..step(rig.history.redo())
            ..wait();
          // It remembers the answer.
          expect(rig.takes.told, hasLength(1));
          expect(rig.takes.fetches, hasLength(1));
        });
      });

      test('asks at most ten times a second while a finger turns', () {
        inFakeTime((rig) {
          rig.open();
          for (var step = 1; step <= 50; step++) {
            rig
              ..turn(.5 + step / 125)
              ..wait(20);
          }
          expect(rig.takes.told.length, inInclusiveRange(9, 11));
          expect(rig.takes.fetches, isEmpty);
          final board = rig.shown.known.changed[_place]!.board;
          expect(board.knobs.pedals[chorus]!.values[2]!.text, '90%');
          rig.wait(100);
        });
      });

      test('gets what was turned to once the finger lets go', () {
        inFakeTime((rig) {
          rig
            ..open()
            ..turn(.8)
            ..wait(1000)
            ..change((chains) => chains.turned(chorus, 2, .8));
          // It was told that already.
          expect(rig.takes.told, hasLength(1));
          expect(rig.sound, isNotNull);
          rig.wait();
          expect(rig.takes.fetches.single.name, rig.sound!.played);
        });
      });
    });

    group('a sound on its way', () {
      void begin(_Rig rig) => rig
        ..open()
        ..change((chains) => chains.switched(delay, on: false))
        ..wait();

      test('says how much of it is here', () {
        inFakeTime((rig) {
          begin(rig);
          final fetch = rig.takes.fetches.single;
          rig.edits.here[fetch.name] = {0, 1, 2};
          fetch.at(RemadeStep.coming, here: 3);
          rig.async.flushMicrotasks();
          expect(rig.pieces, 1);
          expect(rig.shown.coming[guitar]!.progress, closeTo(3 / 7, 1e-9));

          rig.edits.here[fetch.name] = {for (var i = 0; i < 7; i++) i};
          fetch.at(RemadeStep.whole, here: 7);
          rig.async.flushMicrotasks();
          expect(rig.shown.coming, isEmpty);
          rig.wait();
          expect(rig.takes.fetches, hasLength(1));
        });
      });

      test('comes from where the music is', () {
        inFakeTime((rig) {
          rig
            ..open()
            ..sounds.hear(4)
            ..change((chains) => chains.switched(delay, on: false))
            ..wait();
          expect(rig.takes.fetches.single.frame, 4 * round);
          rig.sounds.hear(7.5);
          expect(rig.takes.fetches.single.frame, 7 * round + round ~/ 2);
        });
      });

      test('waits while the console records', () {
        inFakeTime((rig) {
          begin(rig);
          rig.takes.fetches.single.at(RemadeStep.recording);
          expect(rig.shown.coming[guitar]!.isWaiting, isTrue);
          rig.takes.fetches.single.at(RemadeStep.coming);
          expect(rig.shown.coming[guitar]!.isWaiting, isFalse);
        });
      });

      test('is asked for again when the console forgot it, once', () {
        inFakeTime((rig) {
          begin(rig);
          rig.takes.fetches.single.at(RemadeStep.unknown);
          rig.wait();
          expect(rig.takes.told, hasLength(2));
          expect(rig.takes.fetches, hasLength(2));
          expect(rig.troubles, isEmpty);

          rig.takes.fetches.last.at(RemadeStep.unknown);
          rig.wait(10000);
          expect(rig.takes.fetches, hasLength(2));
          expect(rig.troubles, [(RemadeStep.unknown, guitar)]);
        });
      });

      test('is asked for again each time the console forgot it on the way', () {
        inFakeTime((rig) {
          begin(rig);
          for (var time = 1; time <= 3; time++) {
            rig.takes.fetches.last
              ..at(RemadeStep.coming)
              ..at(RemadeStep.unknown);
            rig.wait();
            expect(rig.takes.fetches, hasLength(1 + time));
          }
          expect(rig.troubles, isEmpty);
        });
      });

      test('is asked for again when the console forgot it while a finger '
          'turned', () {
        inFakeTime((rig) {
          begin(rig);
          final step = rig.history;
          rig.turn(.8);
          rig.takes.fetches.single.at(RemadeStep.unknown);
          rig
            ..wait(1000)
            ..change((chains) => chains.turned(chorus, 2, .8))
            ..step(rig.history.undo())
            ..wait();
          expect(rig.history.edit, step.edit);
          final told = rig.takes.told;
          expect(told, hasLength(3));
          expect(told.last.chains, told.first.chains);
          expect(rig.takes.fetches.last.name, rig.sound!.played);
          expect(rig.takes.fetches.last.isStopped, isFalse);
          expect(rig.troubles, isEmpty);
        });
      });

      test('is on its way without a break from the change on', () {
        inFakeTime((rig) {
          rig.open();
          final late = Completer<void>();
          rig
            ..takes.onAsked = (() => late.future)
            ..change((chains) => chains.switched(delay, on: false));
          expect(rig.shown.coming.keys, [guitar]);
          rig.shows.clear();
          late.complete();
          rig.wait();
          expect(rig.sound, isNotNull);
          expect(rig.shows, isNotEmpty);
          expect(
            rig.shows.map((shown) => shown.coming.keys.toList()),
            everyElement([guitar]),
          );
        });
      });

      for (final step in [
        RemadeStep.failed,
        RemadeStep.noRoomOnConsole,
        RemadeStep.noRoomHere,
      ]) {
        test('says once that it does not come: ${step.name}', () {
          inFakeTime((rig) {
            begin(rig);
            rig.takes.fetches.single.at(step);
            rig.wait(10000);
            expect(rig.troubles, [(step, guitar)]);
            expect(rig.takes.fetches, hasLength(1));
            expect(rig.shown.coming, isEmpty);

            // Another change is another try.
            rig
              ..change((chains) => chains.switched(delay, on: true))
              ..change((chains) => chains.switched(delay, on: false))
              ..wait();
            expect(rig.takes.fetches, hasLength(2));
          });
        });
      }

      test('goes on when the link comes back', () {
        inFakeTime((rig) {
          begin(rig);
          rig.linkIs(ConsoleLinkStatus.lost);
          expect(rig.takes.fetches.single.isStopped, isTrue);
          expect(rig.shown.isConnected, isFalse);
          expect(rig.shown.coming[guitar]!.isWaiting, isTrue);
          rig.wait(10000);
          expect(rig.takes.fetches, hasLength(1));

          rig
            ..linkIs(ConsoleLinkStatus.online)
            ..wait();
          // It can be another console, or one that started again.
          expect(rig.takes.told, hasLength(2));
          expect(rig.takes.fetches, hasLength(2));
          expect(rig.shown.coming[guitar]!.isWaiting, isFalse);
        });
      });

      test('goes on while the console is only quiet', () {
        inFakeTime((rig) {
          begin(rig);
          rig.linkIs(ConsoleLinkStatus.quiet);
          expect(rig.shown.isConnected, isTrue);
          expect(rig.takes.fetches.single.isStopped, isFalse);
        });
      });

      test('ends when the take is closed', () {
        inFakeTime((rig) {
          begin(rig);
          unawaited(rig.sounds.close());
          rig.async.flushMicrotasks();
          expect(rig.takes.fetches.single.isStopped, isTrue);
        });
      });
    });

    test('gets the sound of a setting that the finger passed before', () {
      inFakeTime((rig) {
        rig
          ..open()
          ..turn(1)
          ..wait(200)
          ..turn(.9)
          ..wait(200)
          ..turn(1)
          ..wait(200)
          ..change((chains) => chains.turned(chorus, 2, 1))
          ..wait();
        expect(rig.takes.told, hasLength(2));
        expect(rig.sound, isNotNull);
        expect(rig.takes.fetches.single.name, rig.sound!.played);
        // This device keeps what it stays at.
        expect(rig.takes.known, rig.shown.known);
      });
    });

    test('names the sound of a step whose answer comes while a finger '
        'turns', () {
      inFakeTime((rig) {
        final answers = <Completer<void>>[];
        rig
          ..open()
          ..takes.onAsked = (() => (answers..add(Completer())).last.future)
          ..change((chains) => chains.switched(delay, on: false));
        final step = rig.history;
        rig.turn(.8);
        answers.first.complete();
        rig.wait(200);
        answers.last.complete();
        rig
          ..wait(200)
          ..change((chains) => chains.turned(chorus, 2, .8))
          ..step(rig.history.undo())
          ..wait();
        expect(
          rig.history.edit.tracks[guitar].pedals!.chains,
          step.edit.tracks[guitar].pedals!.chains,
        );
        expect(rig.sound, isNotNull);
        expect(rig.takes.fetches.single.name, rig.sound!.played);
      });
    });

    test('shows no late answer about what was taken back', () {
      inFakeTime((rig) {
        rig
          ..open()
          ..change((chains) => chains.switched(delay, on: false));
        final shown = rig.shown.known.changed[_place];
        final late = Completer<void>();
        rig
          ..takes.onAsked = (() => late.future)
          ..change((chains) => chains.turned(chorus, 2, .9))
          ..step(rig.history.undo());
        late.complete();
        rig.async.flushMicrotasks();
        expect(rig.takes.told, hasLength(2));
        expect(rig.shown.known.changed[_place], shown);
        expect(rig.takes.known.changed[_place], shown);
      });
    });

    test('says so when what was refused under the finger stays', () {
      inFakeTime((rig) {
        rig
          ..takes.answer = ((_, _) => throw const PedalsRefusedException())
          ..open()
          ..turn(.8)
          ..wait();
        expect(rig.troubles, isEmpty);
        rig
          ..change((chains) => chains.turned(chorus, 2, .8))
          ..wait(10000);
        expect(rig.troubles, [(RemadeStep.failed, guitar)]);
        expect(rig.takes.told, hasLength(2));
      });
    });

    test('locks the pedals when the take is gone and the link is not', () {
      inFakeTime((rig) {
        rig
          ..open()
          ..change((chains) => chains.switched(delay, on: false))
          ..wait()
          ..takes.boards = null;
        rig.takes.fetches.single.at(RemadeStep.notConnected);
        rig.wait(5000);
        expect(rig.shown.isConnected, isFalse);
        rig
          ..takes.boards = drawnBoards
          ..wait(6000);
        expect(rig.shown.isConnected, isTrue);
        expect(rig.takes.fetches, hasLength(2));
      });
    });

    test('locks the pedals when the console refuses them because the take is '
        'gone', () {
      inFakeTime((rig) {
        rig
          ..open()
          ..takes.boards = null
          ..takes.answer = ((_, _) => throw const PedalsRefusedException())
          ..change((chains) => chains.switched(delay, on: false));
        expect(rig.shown.isConnected, isFalse);
        expect(rig.shown.coming[guitar]!.isWaiting, isTrue);
        rig
          ..takes.boards = drawnBoards
          ..takes.answer = answeredBoard
          ..wait(6000);
        expect(rig.shown.isConnected, isTrue);
        expect(rig.takes.fetches.single.name, rig.sound!.played);
        expect(rig.troubles, isEmpty);
      });
    });

    test('an answer about the take from before a lost link says nothing', () {
      inFakeTime((rig) {
        final late = Completer<void>();
        rig
          ..takes.boards = null
          ..takes.onPedals = (() => late.future)
          ..open()
          ..linkIs(ConsoleLinkStatus.lost)
          ..takes.boards = drawnBoards
          ..takes.onPedals = null
          ..linkIs(ConsoleLinkStatus.online);
        expect(rig.shown.isConnected, isTrue);
        late.complete();
        rig.async.flushMicrotasks();
        expect(rig.shown.isConnected, isTrue);
      });
    });

    test('tells a new link at once what an old one never answered', () {
      inFakeTime((rig) {
        final late = Completer<void>();
        rig
          ..open()
          ..takes.onAsked = (() => late.future)
          ..change((chains) => chains.switched(delay, on: false))
          ..linkIs(ConsoleLinkStatus.lost)
          ..takes.onAsked = null
          ..linkIs(ConsoleLinkStatus.online);
        expect(rig.takes.told, hasLength(2));
        expect(rig.sound, isNotNull);
        rig.takes.answer = (_, _) => null;
        late.complete();
        rig.wait(6000);
        expect(rig.takes.told, hasLength(2));
        expect(rig.takes.fetches, hasLength(1));
      });
    });

    test('says so when the console refuses the pedals, and asks once', () {
      inFakeTime((rig) {
        rig
          ..takes.answer = ((_, _) => throw const PedalsRefusedException())
          ..open()
          ..change((chains) => chains.switched(delay, on: false))
          ..wait(10000);
        expect(rig.troubles, [(RemadeStep.failed, guitar)]);
        expect(rig.takes.told, hasLength(1));
        expect(rig.shown.isConnected, isTrue);
        expect(rig.shown.coming, isEmpty);
      });
    });

    test('asks again in a moment when the console could not be asked', () {
      inFakeTime((rig) {
        rig
          ..takes.answer = ((_, _) => null)
          ..open()
          ..change((chains) => chains.switched(delay, on: false))
          ..wait(4000);
        expect(rig.takes.told, hasLength(1));
        expect(rig.troubles, isEmpty);
        rig
          ..takes.answer = answeredBoard
          ..wait(2000);
        expect(rig.takes.told, hasLength(2));
        expect(rig.takes.fetches.single.name, rig.sound!.played);
      });
    });

    test('knows when the pedals are as they were played again', () {
      inFakeTime((rig) {
        rig
          ..open()
          ..change((chains) => chains.switched(delay, on: false))
          ..change((_) => drawnBoards[_place]!.board.chains)
          ..wait();
        expect(rig.history.edit.tracks[guitar].pedals, isNull);
        expect(rig.shown.coming, isEmpty);
        expect(rig.takes.fetches, isEmpty);
      });
    });
  });
}
