/// [relativePath]'s segments, or an [ArgumentError] when it is empty,
/// absolute, or has an empty, `.` or `..` segment: a copy's path must stay
/// inside its destination's root.
List<String> segmentsInsideRoot(String relativePath) {
  final segments = relativePath.split('/');
  if (segments.any((s) => s.isEmpty || s == '.' || s == '..')) {
    throw ArgumentError.value(
      relativePath,
      'relativePath',
      'must be a relative path inside the destination',
    );
  }
  return segments;
}

/// The [n]th name `Keep both` tries for [wanted]: [wanted] itself for 1,
/// then `name (2).ext`, `name (3).ext`... Only the last segment's dot counts,
/// and not a leading one: `.hidden` and `name` have no extension;
/// `take.wav` does.
String keepBothName(String wanted, int n) {
  if (n == 1) return wanted;
  final slash = wanted.lastIndexOf('/');
  final dot = wanted.lastIndexOf('.');
  final split = dot > slash + 1 ? dot : wanted.length;
  return '${wanted.substring(0, split)} ($n)${wanted.substring(split)}';
}
