import 'dart:typed_data';

/// Writes an analysis file's second part: little-endian numbers, names led
/// by a length byte, and texts of 16-bit characters led by a count.
final class AnalysisWriter {
  final _out = BytesBuilder();

  void byte(int value) => _out.addByte(value);

  void int32(int value) => _out.add(
    (ByteData(4)..setInt32(0, value, Endian.little)).buffer.asUint8List(),
  );

  void zeros(int count) => _out.add(List.filled(count, 0));

  void name(String text) {
    byte(text.length);
    _out.add(text.codeUnits);
  }

  void text(String text) {
    int32(text.length);
    for (final unit in text.codeUnits) {
      byte(unit);
      byte(0);
    }
  }

  /// A class of [fields]: each its name, its kind and the class it holds.
  /// Null for a list.
  void describe(String type, List<(String, int, String?)>? fields) {
    byte(0);
    name(type);
    int32(fields?.length ?? -1);
    for (final (field, kind, of)
        in fields ?? const <(String, int, String?)>[]) {
      text(field);
      byte(kind);
      if (of != null) name(of);
    }
  }

  Uint8List take() => _out.toBytes();
}

/// The first part of an analysis file, [markers], and [padding] bytes.
Uint8List analysisHead(List<int> markers, {int padding = 7}) {
  final out = AnalysisWriter()
    ..byte(6)
    ..byte(0x49)
    ..int32(markers.length);
  markers.forEach(out.int32);
  out.zeros(padding);
  return out.take();
}

/// The opening of the second part, up to its classes' count.
void openAnalysis(AnalysisWriter out, {String root = 'Data'}) => out
  ..int32(0x78561eab)
  ..byte(5)
  ..byte(1)
  ..int32(1)
  ..name(root);

/// An analysis file of [markers] whose root holds a value of every kind, a
/// list of two items, and then [onsets].
Uint8List analysisWithOnsets(List<int> markers, List<int> onsets) {
  final out = AnalysisWriter();
  openAnalysis(out);
  out
    ..int32(4)
    ..describe('Number', [('Value', 0x17, null)])
    ..describe('List', null)
    ..describe('Data', [
      ('Start', 0, 'Number'),
      ('Flag', 0x10, null),
      ('Whole', 0x11, null),
      ('Real', 0x12, null),
      ('Text', 0x14, null),
      ('Chunk', 0x31, null),
      ('Shorts', 0x32, null),
      ('Longs', 0x35, null),
      ('Reals', 0x40, null),
      ('Marks', 0, 'List'),
      ('OnSets', 0, 'Hits'),
    ])
    ..describe('Hits', [('Positions', 0x35, null)])
    // the values
    ..zeros(8)
    ..zeros(1)
    ..zeros(4)
    ..zeros(4)
    ..text('ab')
    ..int32(3)
    ..zeros(3)
    ..int32(3)
    ..zeros(6)
    ..int32(2)
    ..zeros(8)
    ..int32(1)
    ..zeros(4)
    // the list: its next number, then its items
    ..int32(2);
  for (var i = 0; i < 2; i++) {
    out
      ..byte(0)
      ..name('Number')
      ..int32(i)
      ..zeros(8);
  }
  out
    ..byte(0)
    ..byte(0)
    ..int32(onsets.length);
  onsets.forEach(out.int32);
  return Uint8List.fromList([...analysisHead(markers), ...out.take()]);
}
