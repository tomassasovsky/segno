import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:segno/common/double_tap.dart';

void main() {
  PointerDownEvent down(int ms) =>
      PointerDownEvent(timeStamp: Duration(milliseconds: ms));

  test('two quick presses are one double tap, and a third starts again', () {
    final taps = DoubleTap();
    expect(taps.pressed(down(0)), isFalse);
    expect(taps.pressed(down(200)), isTrue);
    expect(taps.pressed(down(400)), isFalse);
  });

  test('two slow presses are two taps', () {
    final taps = DoubleTap();
    expect(taps.pressed(down(0)), isFalse);
    expect(taps.pressed(down(320)), isFalse);
  });

  test('a press whose finger moved on was a drag', () {
    final taps = DoubleTap();
    expect(taps.pressed(down(0)), isFalse);
    taps.moved(const PointerMoveEvent(position: Offset(40, 0)));
    expect(taps.pressed(down(200)), isFalse);
  });

  test('a finger that only trembles still taps', () {
    final taps = DoubleTap();
    expect(taps.pressed(down(0)), isFalse);
    taps.moved(const PointerMoveEvent(position: Offset(5, 0)));
    expect(taps.pressed(down(200)), isTrue);
  });
}
