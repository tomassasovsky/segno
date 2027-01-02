/// The console that answers is not the one that was looked for.
class AnotherConsole implements Exception {
  /// Creates an [AnotherConsole].
  const new();

  // No address and no id.
  @override
  String toString() => 'AnotherConsole';
}
