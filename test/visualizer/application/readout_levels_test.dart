import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/visualizer/application/readout_levels.dart';

void main() {
  group('ReadoutLevelsMeter', () {
    late DateTime now;
    late ReadoutLevelsMeter meter;

    setUp(() {
      now = DateTime(2026);
      meter = ReadoutLevelsMeter(now: () => now);
    });

    test('reads each input and each output pair, named as given', () {
      final levels = meter.read(
        const MeterLevels(
          inputPeaks: [1, 0.1, 0],
          outputPeaks: [0.1, 0.5, 0.01, 0],
        ),
        inputNames: {0: 'Guitar'},
        outputNames: {1: 'Monitor'},
      );
      expect([for (final m in levels.inputs) m.name], ['Guitar', '', '']);
      expect([for (final m in levels.inputs) m.fill], [100, 67, 0]);
      expect([for (final m in levels.outputs) m.name], ['', 'Monitor']);
      // The louder of a pair.
      expect(levels.outputs.first.fill, 90);
      expect(levels.outputChannels, 4);
    });

    test('holds the peak for a second, then lets it fall', () {
      meter.read(const MeterLevels(inputPeaks: [0.5]));
      now = now.add(const Duration(milliseconds: 900));
      expect(
        meter.read(const MeterLevels(inputPeaks: [0.1])).inputs.single.peak,
        90,
      );
      now = now.add(const Duration(milliseconds: 200));
      expect(
        meter.read(const MeterLevels(inputPeaks: [0.1])).inputs.single.peak,
        67,
      );
    });

    test('marks a clip for 5 s and says how long ago it was', () {
      meter.read(const MeterLevels(inputPeaks: [0.1, 1]));
      now = now.add(const Duration(seconds: 2));
      var levels = meter.read(const MeterLevels(inputPeaks: [0.1, 0.1]));
      expect(levels.inputs[1].clip, isTrue);
      expect(levels.inputs[0].clip, isFalse);
      expect(levels.clipped, 'in:1');
      expect(levels.clippedAgo, 2);
      now = now.add(const Duration(seconds: 3));
      levels = meter.read(const MeterLevels(inputPeaks: [0.1, 0.1]));
      expect(levels.inputs[1].clip, isFalse);
      expect(levels.clipped, isNull);
    });

    test('the latest clip is the one it names', () {
      meter.read(const MeterLevels(inputPeaks: [1], outputPeaks: [0, 0]));
      now = now.add(const Duration(seconds: 1));
      final levels = meter.read(
        const MeterLevels(inputPeaks: [0], outputPeaks: [1, 0]),
      );
      expect(levels.clipped, 'out:0');
      expect(levels.clippedAgo, 0);
    });

    test('has room for five inputs and two outputs', () {
      final levels = meter.read(
        MeterLevels(
          inputPeaks: List.filled(8, 0.1),
          outputPeaks: List.filled(8, 0.1),
        ),
      );
      expect(levels.inputs, hasLength(5));
      expect(levels.outputs, hasLength(2));
    });
  });
}
