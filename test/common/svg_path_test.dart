import 'package:flutter_test/flutter_test.dart';
import 'package:segno/common/svg_path.dart';

void main() {
  test('a curve goes through its handles, absolute or relative', () {
    final there = svgPath('M10 0C10 40 50 40 50 0').getBounds();
    expect(there.left, 10);
    expect(there.right, 50);
    expect(svgPath('M10 0c0 40 40 40 40 0').getBounds(), there);
  });
}
