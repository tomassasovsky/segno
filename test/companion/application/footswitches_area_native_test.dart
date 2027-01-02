@Tags(['fuzz'])
library;

import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/external_pedal.dart';

import '../helpers/companion_rig.dart';
import '../helpers/full_disk.dart';

const _ok = CommandAnswer.ok();
final Matcher _isDone = isA<CommandAnswer>()
    .having((answer) => answer.status, 'status', ResultStatus.ok)
    .having((answer) => answer.undo, 'undo', isNotNull);

Matcher _refused(CommandReason reason) => equals(CommandAnswer.refused(reason));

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
      });
    }
  });
}
