import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/binding/pedal_binding.dart';
import 'package:segno/control/binding/pedal_binding_set.dart';

const _track5 = FxAddress(stage: FxStage.track, index: 5);
const _master = FxAddress(stage: FxStage.output);

String get _chainTarget => const FxChainTarget(_track5).canonicalString();
String get _slotTarget =>
    const FxSlotTarget(address: _master, slotId: 'slot-a').canonicalString();

PedalBinding _binding(
  PedalButton button, {
  int? bank,
  String? target,
  BindingBehavior behavior = BindingBehavior.toggle,
}) => PedalBinding(
  key: PedalBindingKey(button: button, bank: bank),
  target: target ?? _chainTarget,
  behavior: behavior,
);

void main() {
  group('PedalBindingKey', () {
    test('track buttons are bank-keyed, everything else is not (A3)', () {
      for (final button in PedalBindingKey.trackButtons) {
        expect(PedalBindingKey.isBankKeyed(button), isTrue);
      }
      for (final button in const [
        PedalButton.recPlay,
        PedalButton.stop,
        PedalButton.undo,
        PedalButton.clear,
      ]) {
        expect(PedalBindingKey.isBankKeyed(button), isFalse);
      }
    });

    test('the same track button in two banks is two distinct controls', () {
      expect(
        const PedalBindingKey(button: PedalButton.track1, bank: 0),
        isNot(const PedalBindingKey(button: PedalButton.track1, bank: 1)),
      );
    });

    test('round-trips through JSON, omitting an absent bank', () {
      const perButton = PedalBindingKey(button: PedalButton.clear);
      const perBank = PedalBindingKey(button: PedalButton.track3, bank: 1);
      expect(perButton.toJson().containsKey('bank'), isFalse);
      expect(PedalBindingKey.fromJson(perButton.toJson()), perButton);
      expect(PedalBindingKey.fromJson(perBank.toJson()), perBank);
    });

    group('fromJson refuses a map that does not describe a bindable '
        'control', () {
      test('an unknown button name', () {
        expect(
          PedalBindingKey.fromJson(const {'button': 'expression'}),
          isNull,
        );
        expect(PedalBindingKey.fromJson(const {'button': 3}), isNull);
        expect(PedalBindingKey.fromJson(const <String, dynamic>{}), isNull);
      });

      test('a track button with no bank, or one out of range', () {
        expect(PedalBindingKey.fromJson(const {'button': 'track1'}), isNull);
        expect(
          PedalBindingKey.fromJson(const {'button': 'track1', 'bank': 2}),
          isNull,
        );
        expect(
          PedalBindingKey.fromJson(const {'button': 'track1', 'bank': -1}),
          isNull,
        );
      });

      test('a stray bank on a per-button control — honoring it would let one '
          'button hold two bindings the screen can never show', () {
        expect(
          PedalBindingKey.fromJson(const {'button': 'stop', 'bank': 0}),
          isNull,
        );
      });
    });
  });

  group('PedalBinding', () {
    test('round-trips through JSON with its behavior', () {
      final binding = _binding(
        PedalButton.clear,
        behavior: BindingBehavior.momentary,
      );
      expect(PedalBinding.fromJson(binding.toJson()), binding);
    });

    test('decodeTarget yields the typed target', () {
      expect(
        _binding(PedalButton.clear, target: _slotTarget).decodeTarget(),
        const FxSlotTarget(address: _master, slotId: 'slot-a'),
      );
    });

    test('a target string that no longer parses decodes to null — the stale '
        'binding case (R25), not a crash', () {
      expect(
        _binding(PedalButton.clear, target: 'garbage').decodeTarget(),
        isNull,
      );
    });

    test('an unknown explicit behavior refuses the binding', () {
      final json = _binding(PedalButton.clear).toJson()
        ..['behavior'] = 'latching';
      expect(PedalBinding.fromJson(json), isNull);
    });

    test('fromJson refuses a missing or empty target', () {
      final json = _binding(PedalButton.clear).toJson()..remove('target');
      expect(PedalBinding.fromJson(json), isNull);
      expect(PedalBinding.fromJson({...json, 'target': ''}), isNull);
    });
  });

  group('PedalBindingSet', () {
    test('holds at most one binding per control, last wins', () {
      final set = PedalBindingSet([
        _binding(PedalButton.clear, target: _chainTarget),
        _binding(PedalButton.clear, target: _slotTarget),
      ]);
      expect(set.length, 1);
      expect(set.lookup(PedalButton.clear, bank: 0)?.target, _slotTarget);
    });

    test('drops a binding on MODE or Bank rather than rejecting the whole '
        'set (B12) — a hand-edited blob must not cost the user every other '
        'binding they made', () {
      final set = PedalBindingSet([
        _binding(PedalButton.mode),
        _binding(PedalButton.bank),
        _binding(PedalButton.clear),
      ]);
      expect(set.length, 1);
      expect(set.lookup(PedalButton.mode, bank: 0), isNull);
      expect(set.lookup(PedalButton.bank, bank: 0), isNull);
      expect(set.lookup(PedalButton.clear, bank: 0), isNotNull);
    });

    test('lookup consults the bank only for a bank-keyed control (A3)', () {
      final set = PedalBindingSet([
        _binding(PedalButton.track1, bank: 1),
        _binding(PedalButton.clear),
      ]);
      expect(set.lookup(PedalButton.track1, bank: 1), isNotNull);
      expect(set.lookup(PedalButton.track1, bank: 0), isNull);
      // Per-button controls answer the same regardless of the live bank.
      expect(set.lookup(PedalButton.clear, bank: 0), isNotNull);
      expect(set.lookup(PedalButton.clear, bank: 1), isNotNull);
    });

    group('encode / decode', () {
      test('round-trips a populated set', () {
        final set = PedalBindingSet([
          _binding(PedalButton.track1, bank: 0),
          _binding(PedalButton.track3, bank: 1, target: _slotTarget),
          _binding(PedalButton.clear, behavior: BindingBehavior.momentary),
        ]);
        expect(PedalBindingSet.decode(set.encode()), set);
      });

      test('the encoding is byte-stable regardless of insertion order, so an '
          'unchanged set never looks dirty', () {
        final a = PedalBindingSet([
          _binding(PedalButton.clear),
          _binding(PedalButton.track1, bank: 0),
        ]);
        final b = PedalBindingSet([
          _binding(PedalButton.track1, bank: 0),
          _binding(PedalButton.clear),
        ]);
        expect(a.encode(), b.encode());
        expect(a, b);
      });

      test('an empty set encodes to the empty string and back', () {
        expect(PedalBindingSet.empty.encode(), isEmpty);
        expect(PedalBindingSet.decode(''), PedalBindingSet.empty);
        expect(PedalBindingSet.empty.isEmpty, isTrue);
      });

      test('a corrupt blob degrades to what DID decode rather than blocking '
          'a load — a remap is optional over working defaults', () {
        expect(PedalBindingSet.decode('not json'), PedalBindingSet.empty);
        expect(PedalBindingSet.decode('{"a":1}'), PedalBindingSet.empty);

        final partial = PedalBindingSet.decode(
          jsonEncode([
            _binding(PedalButton.clear).toJson(),
            {'button': 'nonsense', 'target': _chainTarget},
            'not even a map',
            _binding(PedalButton.mode).toJson(), // unbindable
          ]),
        );
        expect(partial.length, 1);
        expect(partial.lookup(PedalButton.clear, bank: 0), isNotNull);
      });

      test('a target string is carried through opaquely even when it no '
          'longer resolves (R25)', () {
        final set = PedalBindingSet([
          _binding(PedalButton.clear, target: 'stale-but-preserved'),
        ]);
        final decoded = PedalBindingSet.decode(set.encode());
        expect(
          decoded.lookup(PedalButton.clear, bank: 0)?.target,
          'stale-but-preserved',
        );
      });
    });

    group('withBinding / without', () {
      test('withBinding replaces the binding on the same control', () {
        final set = PedalBindingSet([_binding(PedalButton.clear)])
            .withBinding(_binding(PedalButton.clear, target: _slotTarget));
        expect(set.length, 1);
        expect(set.lookup(PedalButton.clear, bank: 0)?.target, _slotTarget);
      });

      test('Rec/Play, Stop and Undo keep their jobs: a binding on one is '
          'refused, and loading an older set clears it (FxPedals)', () {
        for (final button in PedalBindingKey.keepsItsJob) {
          expect(
            PedalBindingSet.empty.withBinding(_binding(button)).isEmpty,
            isTrue,
          );
        }
        final loaded = PedalBindingSet.decode(
          jsonEncode([
            _binding(PedalButton.recPlay).toJson(),
            _binding(PedalButton.stop).toJson(),
            _binding(PedalButton.undo).toJson(),
            _binding(PedalButton.clear).toJson(),
          ]),
        );
        expect(loaded.length, 1);
        expect(loaded.lookup(PedalButton.clear, bank: 0), isNotNull);
      });

      test('withBinding still drops an unbindable control (B12)', () {
        expect(
          PedalBindingSet.empty.withBinding(_binding(PedalButton.mode)).isEmpty,
          isTrue,
        );
      });

      test('without clears one control and leaves the rest', () {
        final set = PedalBindingSet([
          _binding(PedalButton.clear),
          _binding(PedalButton.track1, bank: 0),
        ]).without(const PedalBindingKey(button: PedalButton.clear));
        expect(set.length, 1);
        expect(set.lookup(PedalButton.track1, bank: 0), isNotNull);
      });

      test('without on an unknown key is a no-op', () {
        final set = PedalBindingSet([_binding(PedalButton.clear)]);
        expect(
          set.without(const PedalBindingKey(button: PedalButton.undo)),
          set,
        );
      });
    });
  });
}
