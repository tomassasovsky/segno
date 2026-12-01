import 'package:flutter_test/flutter_test.dart';
import 'package:segno/visualizer/segno_screen.dart';

void main() {
  group(segnoScreenFrom, () {
    test('names the screen the embedder passed', () {
      expect(segnoScreenFrom(['--segno-screen=main']), SegnoScreen.main);
      expect(
        segnoScreenFrom(['--ihs-view=readout', '--segno-screen=readout']),
        SegnoScreen.readout,
      );
    });

    test('is null when no embedder named a screen', () {
      expect(segnoScreenFrom([]), isNull);
      expect(segnoScreenFrom(['--ihs-view=main']), isNull);
    });

    test('throws for an unknown screen rather than starting a main one', () {
      expect(
        () => segnoScreenFrom(['--segno-screen=Main']),
        throwsArgumentError,
      );
      expect(() => segnoScreenFrom(['--segno-screen=']), throwsArgumentError);
    });
  });
}
