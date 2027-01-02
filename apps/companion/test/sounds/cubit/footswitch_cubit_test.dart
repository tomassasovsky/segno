import 'package:bloc_test/bloc_test.dart';
import 'package:companion/sounds/cubit/footswitch_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

import '../sounds_console.dart';

void main() {
  group(FootswitchCubit, () {
    late SoundsConsole console;

    setUp(() => console = SoundsConsole());

    FootswitchCubit build(String chain, {String? slot}) => FootswitchCubit(
      console: console,
      chain: BoardPlace.tryParse(chain)!,
      slot: slot,
    );

    test('has nothing from a console that says none', () async {
      final cubit = build('input:0');
      addTearDown(cubit.close);
      expect(cubit.state, const FootswitchState());
    });

    for (final (chain, slot, turning, canBeNone) in const [
      ('input:0', null, <String>{}, true),
      ('input:0', 'r', {'console:1'}, true),
      ('track:0', null, {'console:0'}, false),
      ('track:0', 'r', <String>{}, true),
      ('output:0', null, <String>{}, true),
    ]) {
      test('has those that turn ${slot ?? 'all'} of $chain from the '
          'start', () async {
        console.footswitches(
          turns: {
            'console:0': const FootswitchTurn(chain: 'track:0'),
            'console:1': const FootswitchTurn(chain: 'input:0', slot: 'r'),
          },
        );
        final cubit = build(chain, slot: slot);
        addTearDown(cubit.close);

        expect(cubit.state.turning, turning);
        expect(cubit.state.canBeNone, canBeNone);
        expect(cubit.state.switches.values, [
          for (var number = 1; number <= 8; number++) '$number',
          'Clear',
        ]);
      });
    }

    blocTest<FootswitchCubit, FootswitchState>(
      'offers one on a CTRL jack while it is plugged in or turns it',
      setUp: () => console.footswitches(ctrl: true),
      build: () => build('input:0'),
      act: (_) async {
        console.footswitches(ctrl: false);
        await Future<void>.delayed(Duration.zero);
        console.footswitches(
          ctrl: false,
          turns: {'ctrl1:0': const FootswitchTurn(chain: 'input:0')},
        );
        await Future<void>.delayed(Duration.zero);
      },
      verify: (cubit) => expect(cubit.state.turning, {'ctrl1:0'}),
      expect: () => [
        isA<FootswitchState>().having(
          (state) => state.switches.keys,
          'switches',
          isNot(contains('ctrl1:0')),
        ),
        isA<FootswitchState>().having(
          (state) => state.switches['ctrl1:0'],
          'CTRL 1',
          'CTRL 1',
        ),
      ],
    );

    blocTest<FootswitchCubit, FootswitchState>(
      'asks the console for the one that is chosen, or for none',
      setUp: () => console.footswitches(),
      build: () => build('input:0', slot: 'r'),
      act: (cubit) => cubit
        ..choose('console:4')
        ..choose(null),
      verify: (_) => expect(console.sent, const [
        SetFootswitch(chain: 'input:0', slot: 'r', to: 'console:4'),
        SetFootswitch(chain: 'input:0', slot: 'r', to: null),
      ]),
    );
  });
}
