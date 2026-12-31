import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:performance_repository/performance_repository.dart';

void main() {
  group(TrackRemake, () {
    final delay = EffectSnapshot(const {
      'type': 3,
      'params': [.5, .25],
      'enabled': true,
      'slotId': 'd',
      'name': 'My delay',
      'placement': 'post',
      'rack': {'id': 'r', 'name': 'Echoes'},
    });

    TrackRemake remake({
      bool isUnmuted = false,
      bool isCentred = false,
      EffectSnapshot? effect,
      double value = .75,
    }) => TrackRemake(
      channel: 2,
      isUnmuted: isUnmuted,
      isCentred: isCentred,
      lanes: [
        RemakeLane(lane: 1, isClean: true, effects: [effect ?? delay]),
      ],
      effects: [delay],
      moves: [
        RemakeMove.set(frame: 900, lane: 1, slot: 0, param: 1, value: value),
        const RemakeMove.switched(frame: 400, lane: null, slot: 0, on: false),
      ],
    );

    test('is what the engine reads, with what is heard of the pedals and the '
        'moves in order', () {
      const heard = {
        'type': 3,
        'enabled': true,
        'params': [.5, .25],
        'placement': 'post',
        'rack': {'id': 'r'},
      };
      expect(jsonDecode(remake().spec), {
        'channel': 2,
        'unmuted': false,
        'centred': false,
        'lanes': [
          {
            'lane': 1,
            'clean': true,
            'effects': [heard],
          },
        ],
        'track': {
          'effects': [heard],
        },
        'moves': [
          [400, -1, 0, -1, 0],
          [900, 1, 0, 1, .75],
        ],
      });
    });

    test('of an input is what the engine reads', () {
      final live = TrackRemake.live(
        input: 2,
        effects: [delay],
        moves: const [
          RemakeMove.switched(frame: 400, lane: null, slot: 0, on: false),
        ],
      );
      expect(jsonDecode(live.spec), {
        'input': 2,
        'effects': [
          {
            'type': 3,
            'enabled': true,
            'params': [.5, .25],
            'placement': 'post',
            'rack': {'id': 'r'},
          },
        ],
        'moves': [
          [400, -1, 0, -1, 0],
        ],
      });
      expect(live.channel, isNull);
    });

    test('keeps the order of the moves of one frame', () {
      final spec = TrackRemake(
        channel: 0,
        moves: [
          for (var i = 0; i < 200; i++)
            RemakeMove.set(
              frame: 7,
              lane: 0,
              slot: 0,
              param: 0,
              value: i / 200,
            ),
        ],
      ).spec;

      final moves =
          (jsonDecode(spec) as Map<String, Object?>)['moves']! as List;
      expect(
        [for (final move in moves) (move as List).last],
        [for (var i = 0; i < 200; i++) i / 200],
      );
    });

    test('has the same name for what sounds the same, and another for '
        'anything else', () {
      expect(remake().name, matches(RegExp(r'^[0-9a-f]{32}$')));
      final renamed = EffectSnapshot({
        ...delay.toJson(),
        'name': 'Echo',
        'slotId': 'x',
      });
      expect(remake(effect: renamed).name, remake().name);

      expect({
        remake().name,
        remake(isUnmuted: true).name,
        remake(isCentred: true).name,
        remake(value: .5).name,
        remake(effect: EffectSnapshot({...delay.toJson(), 'enabled': false}))
            .name,
      }, hasLength(5));
    });
  });
}
