/// The console was asked for a take with other pedals and does not give it: it
/// does not have the take any more, or cannot have those pedals. Asking for the
/// same again changes nothing.
class PedalsRefusedException implements Exception {
  /// Creates a [PedalsRefusedException].
  const new();

  @override
  String toString() => 'PedalsRefusedException';
}
