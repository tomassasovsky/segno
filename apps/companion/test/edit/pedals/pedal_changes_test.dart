import 'package:companion/edit/pedals/pedal_changes.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PedalChanges', () {
    const chains = {
      'loop:0:0': [
        EditPedal('eq', values: {1: .2}),
      ],
      'track:0': [EditPedal('chorus'), EditPedal('delay', on: false)],
    };

    test('switched sets the switch of one pedal, and leaves its controls', () {
      expect(chains.switched('eq', on: false), {
        ...chains,
        'loop:0:0': const [
          EditPedal('eq', on: false, values: {1: .2}),
        ],
      });
    });

    test('turned sets one control, and leaves the switch and the others', () {
      expect(chains.turned('eq', 3, .7).turned('delay', 0, .1), const {
        'loop:0:0': [
          EditPedal('eq', values: {1: .2, 3: .7}),
        ],
        'track:0': [
          EditPedal('chorus'),
          EditPedal('delay', on: false, values: {0: .1}),
        ],
      });
    });

    test('added puts a new pedal at its place, with a slot of its own', () {
      const place = (chain: 'track:0', index: 1);
      final once = chains.added('Reverb', place);
      final twice = once.added('Overdrive', place);
      expect(twice['track:0'], const [
        EditPedal('chorus'),
        EditPedal('added-2', look: 'Overdrive'),
        EditPedal('added-1', look: 'Reverb'),
        EditPedal('delay', on: false),
      ]);
      expect(twice['loop:0:0'], chains['loop:0:0']);
    });

    test('without takes a pedal out, and its chain stays', () {
      expect(chains.without('eq'), {...chains, 'loop:0:0': isEmpty});
    });

    test('moved takes a pedal with what was set on it to another chain', () {
      expect(chains.moved('delay', (chain: 'loop:0:0', index: 0)), const {
        'loop:0:0': [
          EditPedal('delay', on: false),
          EditPedal('eq', values: {1: .2}),
        ],
        'track:0': [EditPedal('chorus')],
      });
    });

    test('moved leaves everything when the pedal is gone', () {
      expect(chains.moved('fuzz', (chain: 'track:0', index: 0)), chains);
    });
  });
}
