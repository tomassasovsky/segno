import 'dart:typed_data';

/// The markers Live's analysis file keeps beside a sample (`Kick 1.aif.asd`
/// beside `Kick 1.aif`): the frames where the sample's transients start, in
/// order, from the sample's first frame to its last.
///
/// The file opens with two bytes (0x06 0x49), the number of markers as a
/// little-endian 32-bit integer, then each marker's frame the same way.
/// What follows the markers is not read.
abstract final class LiveSampleMarkers {
  /// The extension the analysis file adds to its sample's name.
  static const extension = '.asd';

  /// The most bytes an analysis file may have.
  static const int maxFileBytes = 16 << 20;

  /// The markers in an analysis file's [bytes], or null when they are not
  /// a marker list this reads: the header, a count the bytes hold, and
  /// frames that start at 0 or later and never go back.
  static Int32List? decode(Uint8List bytes) {
    if (bytes.length < 6 || bytes[0] != 0x06 || bytes[1] != 0x49) return null;
    final data = ByteData.sublistView(bytes);
    final count = data.getInt32(2, Endian.little);
    if (count < 0 || 6 + 4 * count > bytes.length) return null;
    final markers = Int32List(count);
    for (var i = 0; i < count; i++) {
      final frame = data.getInt32(6 + 4 * i, Endian.little);
      if (frame < (i == 0 ? 0 : markers[i - 1])) return null;
      markers[i] = frame;
    }
    return markers;
  }
}
