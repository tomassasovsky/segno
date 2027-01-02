/// The part of a file that a request asked for, from `start` up to
/// before `end`.
typedef ByteRange = ({int start, int end});

final RegExp _oneRange = RegExp(r'^bytes=(\d{0,18})-(\d{0,18})$');

/// Reads the `Range` header [header] for a file of [total] bytes.
///
/// Null means the whole file: that is the answer to no header, to one that is
/// malformed, and to several ranges at once, which HTTP leaves to the server.
/// A range whose start is not before its end has nothing to send.
ByteRange? parseRange(String? header, {required int total}) {
  final match = _oneRange.firstMatch(header ?? '');
  if (match == null) return null;
  final first = int.tryParse(match[1]!);
  final last = int.tryParse(match[2]!);
  if (first == null) {
    // `-500` is the last 500 bytes.
    if (last == null) return null;
    return (start: last < total ? total - last : 0, end: last > 0 ? total : 0);
  }
  if (last != null && last < first) return null;
  return (start: first, end: last != null && last < total ? last + 1 : total);
}
