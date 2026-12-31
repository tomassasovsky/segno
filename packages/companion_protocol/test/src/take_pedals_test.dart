import 'package:companion_protocol/companion_protocol.dart';
import 'package:test/test.dart';

void main() {
  group(TakePedal, () {
    test('says only what the player changed', () {
      expect(const TakePedal('a').toJson(), {'slot': 'a'});
      expect(TakePedal.fromJson(const {'slot': 'a'}), const TakePedal('a'));
    });

    test('reads a whole number as a setting, and refuses an endless one', () {
      Map<String, Object?> json(num value) => {
        'slot': 'a',
        'values': {'3': value},
      };
      expect(TakePedal.fromJson(json(1)), const TakePedal('a', values: {3: 1}));
      expect(
        () => TakePedal.fromJson(json(double.infinity)),
        throwsA(isA<CompanionFormatException>()),
      );
    });
  });

  group(TakeBoard, () {
    test('without a sound is heard in the files of the take', () {
      const board = TakeBoard(
        board: BoardInfo(sound: BoardSound(changed: false), runs: []),
        knobs: KnobsInfo({}),
      );
      expect(board.toJson().containsKey('sound'), isFalse);
      expect(TakeBoard.fromJson(board.toJson()), board);
    });
  });
}
