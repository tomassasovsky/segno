import 'dart:typed_data';

/// The onsets in an analysis file's [bytes] for a sample of [frames]
/// frames, ascending within 0..[frames], or none when it holds none this
/// reads.
///
/// After the sample's markers the file describes its own form: the classes
/// it holds, each with its fields' names and kinds, then the values of the
/// root class, field by field. The onsets are the first array of the root's
/// `OnSets`.
List<int> readOnsets(Uint8List bytes, int frames) {
  // The markers' count is at 2, 32 bits, and they follow it.
  if (bytes.length < 6 || bytes[1] != 0x49) return const [];
  final markers = ByteData.sublistView(bytes).getUint32(2, Endian.little);
  try {
    final found = _AnalysisReader(bytes, 6 + 4 * markers).onsets();
    final onsets = <int>[];
    for (final frame in found) {
      if (frame < 0 || frame > frames) return const [];
      if (onsets.isEmpty || frame > onsets.last) onsets.add(frame);
    }
    return List.unmodifiable(onsets);
    // Every read is checked against the file's end: a cut-short or unknown
    // file reaches one of these.
  } on FormatException {
    return const [];
  }
}

/// One field of a class: its name, its kind, and the class it holds.
typedef _Field = ({String name, int kind, String of});

final class _AnalysisReader {
  new(this._bytes, this._at) : _data = ByteData.sublistView(_bytes);

  final Uint8List _bytes;
  final ByteData _data;
  int _at;

  /// The values read so far.
  var _read = 0;

  /// Each class's fields, or null for a list.
  final _classes = <String, List<_Field>?>{};

  List<int> onsets() {
    // What opens the second part, then two version bytes and a number.
    final from = _at;
    while (_at < _bytes.length && _at < from + 64) {
      if (_data.getUint32(_take(4), Endian.little) == 0x78561eab) {
        _take(6);
        final root = _name();
        for (var left = _int(); left > 0; left--) {
          _readClass();
        }
        return _onsetsIn(root, 0) ?? const [];
      }
      _at -= 3;
    }
    return const [];
  }

  /// Moves past [count] bytes and returns where they start.
  int _take(int count) {
    final at = _at;
    if (count < 0 || count > _bytes.length - at) {
      throw const FormatException('The analysis file ends early');
    }
    _at += count;
    return at;
  }

  int _int() => _data.getInt32(_take(4), Endian.little);

  /// A class's name: a length byte and that many characters.
  String _name() {
    final length = _bytes[_take(1)];
    final at = _take(length);
    return String.fromCharCodes(_bytes, at, at + length);
  }

  /// A field's name, or a text: a count and that many 16-bit characters.
  String _text() {
    final count = _int();
    final at = _take(2 * count);
    return String.fromCharCodes([
      for (var i = 0; i < count; i++)
        _data.getUint16(at + 2 * i, Endian.little),
    ]);
  }

  void _readClass() {
    _take(1);
    final name = _name();
    final count = _int();
    if (count < 0) {
      _classes[name] = null;
      return;
    }
    final fields = <_Field>[];
    for (var i = 0; i < count; i++) {
      final field = _text();
      final kind = _bytes[_take(1)];
      fields.add((name: field, kind: kind, of: kind == 0 ? _name() : ''));
    }
    _classes[name] = fields;
  }

  /// Reads a value of class [name], [depth] deep, as far as the root's
  /// onsets: they are returned, and null when it holds none.
  List<int>? _onsetsIn(String name, int depth) {
    // Classes that hold nothing but one another take no bytes, so the file's
    // end alone would not stop them.
    if (depth > 8 || ++_read > _bytes.length || !_classes.containsKey(name)) {
      throw FormatException('No such class, or too many values', name);
    }
    final fields = _classes[name];
    if (fields == null) {
      // A list: the next item's number, then each item's class, number and
      // fields, until one of no class.
      _take(5);
      for (var item = _name(); item.isNotEmpty; item = _name()) {
        _take(4);
        _onsetsIn(item, depth + 1);
        _take(1);
      }
      return null;
    }
    for (final field in fields) {
      if (depth == 0 && field.name == 'OnSets') {
        final count = _int();
        final at = _take(4 * count);
        return [
          for (var i = 0; i < count; i++)
            _data.getInt32(at + 4 * i, Endian.little),
        ];
      }
      switch (field.kind) {
        case 0:
          _onsetsIn(field.of, depth + 1);
        case 0x10:
          _take(1);
        case 0x11 || 0x12:
          _take(4);
        case 0x17:
          _take(8);
        case 0x14:
          _text();
        case 0x31:
          _take(_int());
        case 0x32:
          _take(2 * _int());
        case 0x35 || 0x40:
          _take(4 * _int());
        default:
          throw FormatException('No such kind', field.kind);
      }
    }
    return null;
  }
}
