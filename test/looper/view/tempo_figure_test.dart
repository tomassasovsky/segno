import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:segno/looper/view/tempo_labels.dart';

void main() {
  group('tempoFigure (SEG-151)', () {
    test('writes at most one decimal', () {
      expect(tempoFigure(120), '120');
      expect(tempoFigure(124.5), '124.5');
      expect(tempoFigure(128.47), '128.5');
      expect(tempoFigure(119.97), '120');
      expect(tempoFigure(99.96), '100');
    });

    test('writes the hundredths where the tempo is changed', () {
      expect(tempoFigure(120, exact: true), '120');
      expect(tempoFigure(124.5, exact: true), '124.5');
      expect(tempoFigure(128.47, exact: true), '128.47');
      expect(tempoFigure(128.05, exact: true), '128.05');
      expect(tempoFigure(300, exact: true), '300');
    });

    test('reads a tempo the engine publishes in single precision', () {
      final published = (Float32List(1)..[0] = 128.47)[0];
      expect(tempoFigure(published, exact: true), '128.47');
    });

    test('is a dash with no tempo', () {
      expect(tempoFigure(0), '—');
      expect(tempoFigure(0, exact: true), '—');
    });
  });
}
