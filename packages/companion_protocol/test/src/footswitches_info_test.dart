import 'package:companion_protocol/companion_protocol.dart';
import 'package:test/test.dart';

void main() {
  group(FootswitchesInfo, () {
    test('says which footswitches turn a pedal, and which a whole board', () {
      const pedal = FootswitchInfo(
        id: 'console:2',
        name: '3',
        plugged: true,
        turns: [FootswitchTurn(chain: 'input:0', slot: 's1')],
      );
      const board = FootswitchInfo(
        id: 'ctrl1:0',
        name: 'CTRL 1',
        plugged: true,
        turns: [
          FootswitchTurn(chain: 'track:0'),
          FootswitchTurn(chain: 'input:0'),
        ],
      );
      const info = FootswitchesInfo([pedal, board]);

      expect(info.turning('input:0', slot: 's1'), [pedal]);
      expect(info.turning('input:0'), [board]);
      expect(info.turning('input:0', slot: 's2'), isEmpty);
    });
  });
}
