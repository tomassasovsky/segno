import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';

const _input = FxAddress(stage: FxStage.input);
const _a = FxSwitchKey.rack(_input, 'a');
const _b = FxSwitchKey.rack(_input, 'b');
const _c = FxSwitchKey.slot(_input, 'c');
const _gain = FxParamKey(_input, 'eq', 4);
const _layout = FxParamKey(_input, 'eq', 14);

/// The switches on in each of [reach]'s states.
List<Set<FxSwitchKey>> _states(
  FxReach reach,
  bool Function(FxSwitchKey key) isOn,
) {
  final (:states, :on) = reach.states(isOn);
  return [
    for (final state in states)
      {
        for (final MapEntry(:key, value: sides) in on.entries)
          if (sides & state != 0) key,
      },
  ];
}

void main() {
  group('FxReach', () {
    test(
      'a control with one side alternates nothing: its switches are free',
      () {
        final reach = FxReach([
          FxControlReach(whenOn: {_a}),
        ]);
        expect(reach.free, {_a});
        expect(reach.alternations, isEmpty);
        expect(_states(reach, (_) => false), [<FxSwitchKey>{}]);
      },
    );

    test('one control with both sides alternates them', () {
      final reach = FxReach([
        FxControlReach(whenOn: {_a}, whenOff: {_b}),
      ]);
      expect(reach.free, isEmpty);
      expect(reach.reaches(_input), isTrue);
      expect(reach.reaches(const FxAddress(stage: FxStage.track)), isFalse);
      // A on now, B off: the two sides, the state now being one of them.
      expect(_states(reach, (key) => key == _a), [
        {_a},
        {_b},
      ]);
      // Both on from the screen: that state is weighed too.
      expect(_states(reach, (_) => true), [
        {_a},
        {_b},
        {_a, _b},
      ]);
    });

    test('a switch another control reaches is free, and so is the rest of a '
        'pair it leaves one-sided', () {
      final reach = FxReach([
        FxControlReach(whenOn: {_a}, whenOff: {_b}),
        FxControlReach(whenOn: {_b}),
      ]);
      expect(reach.free, {_a, _b});
      expect(reach.alternations, isEmpty);
      final shared = FxReach([
        FxControlReach(whenOn: {_a, _c}, whenOff: {_b}),
        FxControlReach(whenOn: {_c}),
      ]);
      expect(shared.free, {_c});
      expect(shared.alternations, [
        FxControlReach(whenOn: {_a}, whenOff: {_b}),
      ]);
    });

    test('two alternations weigh every pair of their sides', () {
      const d = FxSwitchKey.rack(_input, 'd');
      final reach = FxReach([
        FxControlReach(whenOn: {_a}, whenOff: {_b}),
        FxControlReach(whenOn: {_c}, whenOff: {d}),
      ]);
      expect(_states(reach, (_) => false), [
        {_a, _c},
        {_a, d},
        {_b, _c},
        {_b, d},
      ]);
    });

    test('past the most alternations the rest are free', () {
      final reach = FxReach([
        for (var i = 0; i <= FxReach.maxAlternations; i++)
          FxControlReach(
            whenOn: {FxSwitchKey.rack(_input, 'on$i')},
            whenOff: {FxSwitchKey.rack(_input, 'off$i')},
          ),
      ]);
      expect(reach.alternations, hasLength(FxReach.maxAlternations));
      expect(reach.free, {
        const FxSwitchKey.rack(_input, 'on${FxReach.maxAlternations}'),
        const FxSwitchKey.rack(_input, 'off${FxReach.maxAlternations}'),
      });
    });
  });

  group('FxReach.moved (SEG-129)', () {
    test("gathers every control's settings by the effect they are on", () {
      final reach = FxReach([
        FxControlReach(whenOn: {_a}, moves: {_gain}),
        FxControlReach(moves: {_layout, const FxParamKey(_input, 'x', 2)}),
      ]);
      expect(reach.moved(_input, 'eq'), {4, 14});
      expect(reach.moved(_input, 'x'), {2});
      expect(reach.moved(_input, 'other'), isEmpty);
      expect(
        reach.moved(const FxAddress(stage: FxStage.output), 'eq'),
        isEmpty,
      );
      expect(reach.moved(_input, null), isEmpty);
      // Moving a setting switches nothing.
      expect(reach.free, {_a});
      expect(FxReach.none.moved(_input, 'eq'), isEmpty);
      expect(reach.reaches(_input), isTrue);
      expect(FxReach.none.reaches(_input), isFalse);
    });

    test('reaches that move different settings differ', () {
      expect(
        FxReach([
          FxControlReach(moves: {_gain}),
        ]),
        isNot(
          FxReach([
            FxControlReach(moves: {_layout}),
          ]),
        ),
      );
    });
  });

  group('fxReachShrinks', () {
    final pair = FxControlReach(whenOn: {_a}, whenOff: {_b});
    final console = FxControlReach(whenOn: {_c});

    test('dropping or narrowing a control only takes reach away', () {
      expect(fxReachShrinks([console, pair], [pair]), isTrue);
      expect(
        fxReachShrinks(
          [pair],
          [
            FxControlReach(whenOn: {_a}),
          ],
        ),
        isTrue,
      );
      expect(fxReachShrinks([pair], [pair]), isTrue);
      expect(fxReachShrinks([pair], const []), isTrue);
      // A switch set up with nothing on it takes no reach.
      expect(fxReachShrinks([pair], [const FxControlReach(), pair]), isTrue);
      // A control that moves fewer settings (SEG-129).
      expect(
        fxReachShrinks(
          [
            FxControlReach(moves: {_gain, _layout}),
          ],
          [
            FxControlReach(moves: {_gain}),
          ],
        ),
        isTrue,
      );
    });

    test('a control that moves a setting more adds reach (SEG-129)', () {
      expect(
        fxReachShrinks(
          [pair],
          [
            FxControlReach(whenOn: {_a}, whenOff: {_b}, moves: {_gain}),
          ],
        ),
        isFalse,
      );
      expect(
        fxReachShrinks(
          [
            FxControlReach(moves: {_gain}),
          ],
          [
            FxControlReach(moves: {_layout}),
          ],
        ),
        isFalse,
      );
    });

    test('a new control, or one more on a side, adds reach', () {
      expect(fxReachShrinks([pair], [console, pair]), isFalse);
      // Rack A bound to a console switch too: two controls where one was.
      expect(
        fxReachShrinks(
          [pair],
          [
            FxControlReach(whenOn: {_a}),
            pair,
          ],
        ),
        isFalse,
      );
      expect(
        fxReachShrinks(
          [pair],
          [
            FxControlReach(whenOn: {_a, _c}, whenOff: {_b}),
          ],
        ),
        isFalse,
      );
    });
  });
}
