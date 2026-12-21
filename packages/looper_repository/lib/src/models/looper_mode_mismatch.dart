/// The engine refused a session's commit because its track lengths do not
/// fit its looper mode: a Multi track longer than one loop, or a Sync or
/// Band track that is not a half, one, two or four loops (SEG-200). Nothing
/// is changed; the session is refused, not rewritten.
class LooperModeMismatch implements Exception {
  /// Creates a [LooperModeMismatch] for the engine's [result] name.
  const new(this.result);

  /// The engine's refusal, by name.
  final String result;

  @override
  String toString() => 'the session does not fit its looper mode: $result';
}
