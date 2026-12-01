import 'dart:convert';
import 'dart:ffi';

/// Capacity, in bytes, of the native fixed-size `char[256]` fields on
/// `le_midi_info`.
const int kNativeStringCapacity = 256;

/// Reads a native fixed-size `char[256]` field as a UTF-8 string, stopping
/// at the NUL terminator the native side always writes. Malformed bytes
/// decode as U+FFFD.
String readNativeString(Array<Char> array) {
  final bytes = <int>[];
  for (var i = 0; i < kNativeStringCapacity; i++) {
    final byte = array[i] & 0xff;
    if (byte == 0) break;
    bytes.add(byte);
  }
  return utf8.decode(bytes, allowMalformed: true);
}
