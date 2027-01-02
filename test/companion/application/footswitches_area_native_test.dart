@Tags(['fuzz'])
library;

import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart'
    show FxAddress, FxStage;
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/application/footswitch_edits.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/binding/fx_footswitches.dart';
import 'package:segno/control/binding/pedal_binding.dart';

import '../helpers/companion_rig.dart';
import '../helpers/full_disk.dart';

const _ok = CommandAnswer.ok();
final Matcher _isDone = isA<CommandAnswer>()
    .having((answer) => answer.status, 'status', ResultStatus.ok)
    .having((answer) => answer.undo, 'undo', isNotNull);

Matcher _refused(CommandReason reason) => equals(CommandAnswer.refused(reason));

/// A drive that takes everything but the footswitches once it is [full], those
/// of the console or those on the CTRL jacks. It takes them once it is [ready].
class _NoBindings extends FakeKeyValueStore {
  new({this._key = 'pedal.bindings'});

  final String _key;
  bool full = false;
  Future<void> ready = Future.value();

  @override
  Future<void> setString(String key, String value) async {
    if (full && key == _key) throw StateError('no space');
    if (key == _key) await ready;
    await super.setString(key, value);
  }
}

extension on CompanionRig {
  FootswitchesInfo switches({String language = 'en'}) =>
      shown(StateKeys.footswitches, language: language);

  /// The names of those that turn the pedal at [slot] in [chain], or all of it.
  List<String> turning(String chain, {String? slot}) => [
    for (final each in switches().turning(chain, slot: slot)) each.name,
  ];

  /// Puts [chain], or the pedal at [slot] in it, on the switch [to].
  Future<CommandAnswer> put(String chain, String? to, {String? slot}) =>
      run(SetFootswitch(chain: chain, slot: slot, to: to));

  /// Adds a pedal to the first input and answers its slot.
  Future<String> addPedal() async {
    expect(
      await run(const AddPedal(chain: 'input:0', index: 0, look: 'Reverb')),
      _isDone,
    );
    final board = shown<BoardInfo>(
      StateKeys.board('input:0'),
      boards: {'input:0'},
    );
    return board.runs.single.pedals.single.slot;
  }

  /// Plugs a footswitch with [buttons] buttons into the first CTRL jack.
  Future<void> plugIn({int buttons = 1}) async {
    await runtime.control.changePedalSetup(
      (setup) => setup.copyWith(
        external: setup.external.withJack(
          PedalCtrlJack.ctrl1,
          ExternalJackSetup(
            type: buttons == 1
                ? ExternalJackType.singleSwitch
                : ExternalJackType.dualSwitch,
          ),
        ),
      ),
    );
    link
      ..hello()
      ..emit(
        const CtrlMessage(
          jack: PedalCtrlJack.ctrl1,
          kind: PedalCtrlKind.switchPedal,
          value: 0,
        ),
      );
    await until(
      () => switches().switches.any(
        (each) => each.id.startsWith('ctrl1') && each.plugged,
      ),
      what: 'footswitch on CTRL 1',
    );
  }
}

void main() {
  group('the footswitches of FX mode, over the native engine', () {
    test('turn their own tracks at first, and Clear turns nothing', () async {
      final rig = await CompanionRig.boot();

      final console = [
        for (final each in rig.switches().switches)
          if (each.id.startsWith('console')) each,
      ];
      expect(console.map((each) => each.name), [
        for (var number = 1; number <= 8; number++) '$number',
        'Clear',
      ]);
      expect(console.every((each) => each.plugged), isTrue);
      for (var channel = 0; channel < 8; channel++) {
        expect(rig.turning('track:$channel'), ['${channel + 1}']);
      }
      expect(console.last.turns, isEmpty);
    });

    test('a switch is taken from what had it, and is the same after a '
        'restart', () async {
      final rig = await CompanionRig.boot();
      final slot = await rig.addPedal();

      expect(await rig.put('input:0', 'console:2', slot: slot), _isDone);
      expect(rig.turning('input:0', slot: slot), ['3']);
      expect(rig.turning('track:2'), isEmpty);

      expect(await rig.put('output:0', 'console:2'), _isDone);
      expect(rig.turning('output:0'), ['3']);
      expect(rig.turning('input:0', slot: slot), isEmpty);
      await rig.close();

      final again = await CompanionRig.boot(
        store: rig.store,
        folder: rig.folder,
      );
      expect(again.turning('output:0'), ['3']);
      expect(await again.put('output:0', null), _isDone);
      expect(again.turning('output:0'), isEmpty);
      // Freed, it turns its own track again.
      expect(again.turning('track:2'), ['3']);
    });

    test('a whole track takes another beside its own, and goes back to its '
        'own', () async {
      final rig = await CompanionRig.boot();

      expect(await rig.put('track:0', 'console:4'), _isDone);
      expect(rig.turning('track:0'), ['1', '5']);

      expect(await rig.put('track:0', 'console:0'), _isDone);
      expect(rig.turning('track:0'), ['1']);
      expect(rig.turning('track:4'), ['5']);
    });

    test('one on a CTRL jack is offered while it is plugged in', () async {
      final rig = await CompanionRig.boot();
      bool offered() => rig.switches().switches.any(
        (each) => each.id.startsWith('ctrl1') && each.plugged,
      );
      expect(offered(), isFalse);

      await rig.plugIn(buttons: 2);
      final buttons = [
        for (final each in rig.switches().switches)
          if (each.plugged && each.id.startsWith('ctrl')) each.name,
      ];
      expect(buttons, ['CTRL 1 · Button 1', 'CTRL 1 · Button 2']);

      expect(await rig.put('input:0', 'ctrl1:1'), _isDone);
      expect(rig.turning('input:0'), ['CTRL 1 · Button 2']);

      rig.link.emit(
        const CtrlMessage(
          jack: PedalCtrlJack.ctrl1,
          kind: PedalCtrlKind.none,
          value: 0,
        ),
      );
      await rig.until(() => !offered(), what: 'empty jack');
      // It still turns it once it is plugged in again.
      expect(rig.turning('input:0'), ['CTRL 1 · Button 2']);
    });

    test('a switch that is plugged in tells the phones', () async {
      final rig = await CompanionRig.boot();
      final told = rig.bridge.changes.first;

      await rig.plugIn();

      await expectLater(told, completes);
    });

    test('a change is taken back on both, the switch that had it '
        'included', () async {
      final rig = await CompanionRig.boot();
      await rig.plugIn();
      await rig.put('output:0', 'console:2');
      await rig.put('input:0', 'ctrl1:0');

      final answer = await rig.put('input:0', 'console:2');
      expect(rig.turning('input:0'), ['3']);
      expect(rig.turning('output:0'), isEmpty);

      expect(await rig.run(UndoEdit(answer.undo!)), _ok);
      expect(rig.turning('input:0'), ['CTRL 1']);
      expect(rig.turning('output:0'), ['3']);
    });

    group('a swapped pedal', () {
      Future<(String, CommandAnswer)> swap(
        CompanionRig rig,
        String slot,
      ) async {
        final answer = await rig.run(
          SwapPedal(chain: 'input:0', slot: slot, look: 'Delay'),
        );
        final board = rig.shown<BoardInfo>(
          StateKeys.board('input:0'),
          boards: {'input:0'},
        );
        return (board.runs.single.pedals.single.slot, answer);
      }

      test('hands its footswitch on, and has it again once it is '
          'back', () async {
        final rig = await CompanionRig.boot();
        await rig.plugIn();
        for (final (on, name) in [('console:2', '3'), ('ctrl1:0', 'CTRL 1')]) {
          final old = await rig.addPedal();
          await rig.put('input:0', on, slot: old);

          final (slot, answer) = await swap(rig, old);
          expect(answer, _isDone);
          expect(slot, isNot(old));
          expect(rig.turning('input:0', slot: slot), [name]);
          expect(rig.turning('input:0', slot: old), isEmpty);

          expect(await rig.run(UndoEdit(answer.undo!)), _ok);
          expect(rig.turning('input:0', slot: old), [name]);
          await rig.run(RemovePedal(chain: 'input:0', slot: old));
        }
      });

      test('stays when its footswitch cannot be saved', () async {
        final disk = _NoBindings();
        final rig = await CompanionRig.boot(store: disk);
        final old = await rig.addPedal();
        await rig.put('input:0', 'console:2', slot: old);

        disk.full = true;
        final (slot, answer) = await swap(rig, old);

        expect(answer, const CommandAnswer.failed(CommandReason.notSaved));
        expect(slot, old);
        expect(rig.turning('input:0', slot: old), ['3']);
      });

      test('comes back only with its footswitch, and then at the next '
          'try', () async {
        final disk = _NoBindings();
        final rig = await CompanionRig.boot(store: disk);
        final old = await rig.addPedal();
        await rig.put('input:0', 'console:2', slot: old);
        final (slot, swapped) = await swap(rig, old);

        disk.full = true;
        expect(
          await rig.run(UndoEdit(swapped.undo!)),
          const CommandAnswer.failed(CommandReason.notSaved),
        );
        expect(rig.turning('input:0', slot: slot), ['3']);

        disk.full = false;
        expect(await rig.run(UndoEdit(swapped.undo!)), _ok);
        expect(rig.turning('input:0', slot: old), ['3']);
      });

      test('stays on all its footswitches when one of them cannot be '
          'saved', () async {
        final disk = _NoBindings(key: 'pedal.setup');
        final rig = await CompanionRig.boot(store: disk);
        await rig.plugIn();
        final old = await rig.addPedal();
        final target = FxSlotTarget(
          address: const FxAddress(stage: FxStage.input),
          slotId: old,
        );
        // The app gives a pedal one; the console's own pages give it more.
        await rig.put('input:0', 'ctrl1:0', slot: old);
        await rig.runtime.control.changeGlobalBindings(
          (bindings) => bindings.withBinding(
            PedalBinding(
              key: ConsoleFootswitch.all[2].key,
              target: target.canonicalString(),
            ),
          ),
        );
        final before = rig.turning('input:0', slot: old);
        expect(before, ['3', 'CTRL 1']);

        disk.full = true;
        final (slot, answer) = await swap(rig, old);

        expect(answer, const CommandAnswer.failed(CommandReason.notSaved));
        expect(slot, old);
        expect(rig.turning('input:0', slot: old), before);
      });

      test('hands on the footswitch that is still being saved', () async {
        final disk = _NoBindings();
        final rig = await CompanionRig.boot(store: disk);
        final old = await rig.addPedal();
        final saved = Completer<void>();
        disk.ready = saved.future;

        final chosen = rig.put('input:0', 'console:2', slot: old);
        await pumpEventQueue();
        final swapping = swap(rig, old);
        await pumpEventQueue();
        saved.complete();
        final (slot, answer) = await swapping;

        expect(await chosen, _isDone);
        expect(answer, _isDone);
        expect(rig.turning('input:0', slot: slot), ['3']);
        expect(rig.turning('input:0', slot: old), isEmpty);
      });
    });

    test('a change is not taken back once another came after it', () async {
      final rig = await CompanionRig.boot();
      final first = await rig.put('input:0', 'console:2');
      await rig.put('input:0', 'console:3');

      expect(
        await rig.run(UndoEdit(first.undo!)),
        _refused(CommandReason.notFound),
      );
      expect(rig.turning('input:0'), ['4']);
    });

    test('a change is not taken back once what had the switch has '
        'another', () async {
      final rig = await CompanionRig.boot();
      await rig.put('output:0', 'console:2');
      final answer = await rig.put('input:0', 'console:2');
      await rig.put('output:0', 'console:4');

      expect(
        await rig.run(UndoEdit(answer.undo!)),
        _refused(CommandReason.notFound),
      );
      expect(rig.turning('input:0'), ['3']);
      expect(rig.turning('output:0'), ['5']);
    });

    test('a change is not taken back once the switch it left turns something '
        'else', () async {
      final rig = await CompanionRig.boot();
      await rig.put('input:0', 'console:2');
      final answer = await rig.put('input:0', 'console:4');
      await rig.put('output:0', 'console:2');

      expect(
        await rig.run(UndoEdit(answer.undo!)),
        _refused(CommandReason.notFound),
      );
      expect(rig.turning('input:0'), ['5']);
      expect(rig.turning('output:0'), ['3']);
    });

    test('a change that came while the undo waited stays', () async {
      final rig = await CompanionRig.boot();
      await rig.put('input:0', 'console:2');
      final answer = await rig.put('input:0', 'console:4');

      final answers = await Future.wait([
        rig.put('output:0', 'console:2'),
        rig.run(UndoEdit(answer.undo!)),
      ]);

      expect(answers, [_isDone, _refused(CommandReason.notFound)]);
      expect(rig.turning('input:0'), ['5']);
      expect(rig.turning('output:0'), ['3']);
    });

    test('nothing changes while a session loads', () async {
      final rig = await CompanionRig.boot();
      rig.runtime.fxPersistence.reserveSessionLoad();
      addTearDown(rig.runtime.fxPersistence.cancelSessionLoad);

      expect(
        await rig.put('input:0', 'console:2'),
        _refused(CommandReason.sessionBusy),
      );
      expect(rig.turning('input:0'), isEmpty);
    });

    test('changes are taken back one after the other', () async {
      final rig = await CompanionRig.boot();
      await rig.plugIn();
      final answers = [
        await rig.put('output:0', 'console:2'),
        await rig.put('input:0', 'console:2'),
        await rig.put('output:0', 'ctrl1:0'),
        await rig.put('input:0', 'ctrl1:0'),
      ];

      for (final answer in answers.reversed) {
        expect(await rig.run(UndoEdit(answer.undo!)), _ok);
      }

      expect(rig.turning('output:0'), isEmpty);
      expect(rig.turning('input:0'), isEmpty);
      expect(rig.turning('track:2'), ['3']);
    });

    test('a switch tells the phones at its first press, also after the board '
        'was gone', () async {
      final rig = await CompanionRig.boot();
      await rig.plugIn();
      var told = 0;
      final hearing = rig.bridge.changes.listen((_) => told++);
      addTearDown(hearing.cancel);
      Future<void> quiet() =>
          Future<void>.delayed(const Duration(milliseconds: 300));
      bool offered() => rig.switches().switches.any(
        (each) => each.id == 'ctrl1:0' && each.plugged,
      );
      void press(int value) => rig.link.emit(
        CtrlMessage(
          jack: PedalCtrlJack.ctrl1,
          kind: PedalCtrlKind.switchPedal,
          value: value,
        ),
      );

      // Another firmware that the console does not speak to, and back.
      rig.link.emit(
        const HelloMessage(
          protocolVersion: PedalLinkCodec.protocolVersion + 1,
          firmwareMajor: 2,
          firmwareMinor: 0,
        ),
      );
      await rig.until(() => !offered(), what: 'board that is gone');
      rig.link.hello();
      await quiet();
      expect(offered(), isFalse);

      told = 0;
      press(255);
      await quiet();
      expect(told, greaterThan(0));
      expect(offered(), isTrue);

      await quiet();
      told = 0;
      press(0);
      press(255);
      await quiet();
      expect(told, 0, reason: 'it was offered already');
    });

    test('a move to a CTRL jack that is not saved leaves the switch it '
        'had', () async {
      final disk = FullDisk();
      final rig = await CompanionRig.boot(store: disk);
      await rig.plugIn();
      await rig.put('input:0', 'console:2');
      disk.full = true;

      expect(
        await rig.put('input:0', 'ctrl1:0'),
        const CommandAnswer.failed(CommandReason.notSaved),
      );
      expect(rig.turning('input:0'), ['3']);
    });

    test('a pedal there is no room to turn on is refused, and no switch '
        'turns it', () async {
      final rig = await CompanionRig.boot();
      final slot = await rig.addPedal();
      // Off, so that it costs nothing yet.
      await rig.run(SetPedalOn(chain: 'input:0', slot: slot, on: false));
      var answer = _ok;
      for (var i = 0; i < 200 && answer.status == ResultStatus.ok; i++) {
        answer = await rig.run(
          AddPedal(chain: 'track:${i % 8}', index: 0, look: 'Reverb'),
        );
      }
      expect(answer, _refused(CommandReason.noRoom));

      for (final to in ['console:8', 'ctrl1:0']) {
        if (to == 'ctrl1:0') await rig.plugIn();
        expect(
          await rig.put('input:0', to, slot: slot),
          _refused(CommandReason.noRoom),
          reason: to,
        );
        expect(rig.turning('input:0', slot: slot), isEmpty, reason: to);
      }
    });

    test('two changes made together both stay', () async {
      final rig = await CompanionRig.boot();
      final edits = FootswitchEdits(rig.runtime.control);
      const input = FxChainTarget(FxAddress(stage: FxStage.input));

      await Future.wait([
        rig.put('output:0', 'console:2'),
        edits.move(input, ConsoleFootswitch.all[4]),
      ]);

      expect(rig.turning('output:0'), ['3']);
      expect(rig.turning('input:0'), ['5']);
    });

    test('two quick taps leave the last one', () async {
      final rig = await CompanionRig.boot();
      await rig.plugIn();

      await Future.wait([
        rig.put('input:0', 'ctrl1:0'),
        rig.put('input:0', 'console:5'),
      ]);

      expect(rig.turning('input:0'), ['6']);
    });

    test('what it has already leaves nothing to take back', () async {
      final rig = await CompanionRig.boot();

      expect(await rig.put('track:1', 'console:1'), _ok);
      expect(await rig.put('input:0', null), _ok);
    });

    for (final (command, reason) in const <(SetFootswitch, CommandReason)>[
      (SetFootswitch(chain: 'input:99', to: 'console:0'), .notFound),
      (SetFootswitch(chain: 'nowhere', to: 'console:0'), .notFound),
      (SetFootswitch(chain: 'allTracks', to: 'console:0'), .notFound),
      (SetFootswitch(chain: 'loop:0:0', to: 'console:0'), .notFound),
      (SetFootswitch(chain: 'input:0', slot: 'x', to: null), .notFound),
      (SetFootswitch(chain: 'input:0', to: 'console:9'), .notFound),
      (SetFootswitch(chain: 'track:0', to: null), .invalid),
    ]) {
      test('refuses ${command.toJson()} as ${reason.name}', () async {
        final rig = await CompanionRig.boot();
        final before = rig.switches();

        expect(await rig.run(command), _refused(reason));

        expect(rig.switches(), before);
      });
    }

    for (final to in ['console:2', 'ctrl1:0']) {
      test('$to on a full disk says that it is not saved', () async {
        final disk = FullDisk();
        final rig = await CompanionRig.boot(store: disk);
        await rig.plugIn();
        disk.full = true;

        expect(
          await rig.put('input:0', to),
          const CommandAnswer.failed(CommandReason.notSaved),
        );
        expect(rig.turning('input:0'), isEmpty);

        disk.full = false;
        expect(await rig.put('input:0', to), _isDone);
        expect(rig.turning('input:0'), hasLength(1));
      });
    }
  });
}
