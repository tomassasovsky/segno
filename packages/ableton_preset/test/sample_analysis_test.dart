import 'dart:typed_data';

import 'package:ableton_preset/src/sample_analysis.dart';
import 'package:test/test.dart';

import 'helpers/analysis_file.dart';

void main() {
  /// A file whose root [describe]s its classes, then writes [values].
  Uint8List file(
    void Function(AnalysisWriter out) describe, {
    void Function(AnalysisWriter out)? values,
  }) {
    final out = AnalysisWriter();
    openAnalysis(out);
    describe(out);
    values?.call(out);
    return Uint8List.fromList([
      ...analysisHead([0, 9]),
      ...out.take(),
    ]);
  }

  test('reads the onsets after values of every kind', () {
    expect(readOnsets(analysisWithOnsets([0, 9], [1, 4, 9]), 9), [1, 4, 9]);
    expect(readOnsets(analysisWithOnsets([0, 9], []), 9), isEmpty);
  });

  test('keeps one of two onsets at one frame', () {
    expect(readOnsets(analysisWithOnsets([0, 9], [2, 2, 5]), 9), [2, 5]);
  });

  test('reads none past the sample', () {
    expect(readOnsets(analysisWithOnsets([0, 9], [2, 10]), 9), isEmpty);
    expect(readOnsets(analysisWithOnsets([0, 9], [-1, 2]), 9), isEmpty);
  });

  test('reads none from a file it does not take', () {
    final whole = analysisWithOnsets([0, 9], [1, 4]);
    // wherever it is cut short
    for (var length = 0; length < whole.length; length++) {
      expect(readOnsets(whole.sublist(0, length), 9), isEmpty);
    }
    expect(readOnsets(Uint8List.fromList(whole)..[1] = 0x4d, 9), isEmpty);
    // no second part
    expect(readOnsets(analysisHead([0, 9], padding: 200), 9), isEmpty);
    // a class it does not describe, a kind of value it does not know, and a
    // class that holds itself
    expect(readOnsets(file((out) => out.int32(0)), 9), isEmpty);
    expect(
      readOnsets(
        file(
          (out) => out
            ..int32(1)
            ..describe('Data', [('Odd', 0x77, null)]),
        ),
        9,
      ),
      isEmpty,
    );
    expect(
      readOnsets(
        file(
          (out) => out
            ..int32(1)
            ..describe('Data', [('Self', 0, 'Data')]),
        ),
        9,
      ),
      isEmpty,
    );
    // a root with no onsets
    expect(
      readOnsets(
        file(
          (out) => out
            ..int32(1)
            ..describe('Data', [('Flag', 0x10, null)]),
          values: (out) => out.byte(1),
        ),
        9,
      ),
      isEmpty,
    );
  });
}
