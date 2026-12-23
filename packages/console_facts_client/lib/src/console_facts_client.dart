import 'package:console_facts_client/src/console_facts_reading.dart';

/// The questions the System domain's Storage and About faces, and the app's
/// start-up notices, ask that nothing else in the app can answer.
///
/// Narrow on purpose. It is not "the appliance": it is exactly what two faces
/// need, so a desktop build can answer *"I do not know"* to all of it in one
/// small class rather than by disabling two tabs. The readings are the
/// source's own numbers. Which of them the app treats as a known disk, and
/// which captures are old enough to delete, is the repository's decision.
abstract interface class ConsoleFactsClient {
  /// Whether this build can answer any of the below.
  bool get isSupported;

  /// The disk figures this source can read, or [unknownStorage].
  Future<StorageReading> storage();

  /// The identity files this source can read, or [unknownFacts].
  Future<ConsoleFactsReading> facts();

  /// Whether [removeCaptures] can delete anything on this build. A face
  /// offers the delete only where it is true.
  bool get canRemoveCaptures;

  /// Drops captures the source has kept longer than [days], returning how
  /// many it removed. A source that holds captures but cannot remove them
  /// throws.
  Future<int> removeCaptures(int days);

  /// How many devices an earlier build paired over Bluetooth, from the
  /// pairings it kept on the data volume, or 0 when there are none or the
  /// build cannot tell.
  ///
  /// Bluetooth is retired; the pairings are kept only so a fallback to the
  /// previous system can use them again. This count is how an install that
  /// had paired devices is told they will not reconnect.
  Future<int> retiredBluetoothPairings();
}
