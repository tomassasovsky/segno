import 'package:flutter_test/flutter_test.dart';
import 'package:segno/looper/view/fx/stomp/fx_stomp_spec.dart';
import 'package:segno/looper/view/sound/board/board_motion.dart';

void main() {
  late BoardMotion motion;
  late BoardMote mote;

  setUp(() {
    motion = BoardMotion();
    addTearDown(motion.dispose);
    mote = BoardMote(
      id: 'a',
      kind: FxStompFaceKind.treadle,
      pose: (x: 0, y: 0, scale: 0.5, opacity: 1),
    );
    motion.motes['a'] = mote;
  });

  int settle([void Function()? lay]) {
    var frames = 1;
    while (motion.step(1 / 60, lay ?? () {})) {
      if (++frames > 600) fail('it never came to rest');
    }
    return frames;
  }

  test('a pedal glides to its place and then rests', () {
    mote.target = (x: 200, y: 50, scale: 0.4, opacity: 1);
    expect(motion.step(1 / 60, () {}), isTrue);
    expect(mote.x, inExclusiveRange(0, 200));
    settle();
    expect((mote.x, mote.y, mote.scale), (200, 50, 0.4));
  });

  test('a pedal that leaves fades and is gone', () {
    mote
      ..leaving = true
      ..target = (x: 0, y: 0, scale: 0.4, opacity: 0);
    settle();
    expect(motion.motes, isEmpty);
  });

  test('a cable swings when an end moves, and comes to rest', () {
    var end = const Offset(100, 0);
    var hang = Offset.zero;
    void lay() => hang = motion.swing('c', Offset.zero, end);
    settle(lay);
    end = const Offset(300, 0);
    expect(motion.step(1 / 60, lay), isTrue);
    expect(hang.dx, lessThan(-5));
    settle(lay);
    expect(hang.distance, lessThan(1));
  });

  test('settled, everything stands where it was going, the cables still', () {
    const end = Offset(100, 0);
    var hang = const Offset(9, 9);
    void lay() => hang = motion.swing('c', Offset.zero, end);
    mote.target = (x: 200, y: 50, scale: 0.4, opacity: 1);
    motion.settle(lay);
    expect((mote.x, mote.y, mote.scale), (200, 50, 0.4));
    expect(hang, Offset.zero);
    expect(motion.step(1 / 60, lay), isFalse);
    expect(hang, Offset.zero);
  });

  test('with motion reduced everything is there at once', () {
    motion
      ..reduced = true
      ..send('junction', 0)
      ..send('junction', 500);
    mote.target = (x: 200, y: 50, scale: 0.4, opacity: 1);
    motion.step(1 / 60, () {});
    expect(mote.x, 200);
    expect(motion.value('junction'), 500);
    expect(motion.swing('c', Offset.zero, const Offset(9, 9)), Offset.zero);
  });
}
