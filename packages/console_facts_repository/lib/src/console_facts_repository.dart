import 'package:console_facts_client/console_facts_client.dart';

/// What the appliance knows about itself: the disk, the box, and the
/// housekeeping delete. Thin facade over [ConsoleFactsClient] so a cubit
/// depends on this package and not on the data client.
class ConsoleFactsRepository {
  /// Creates a [ConsoleFactsRepository] over [_client].
  const new({required this._client});

  final ConsoleFactsClient _client;

  /// Whether this build can answer any of the reads below.
  bool get isSupported => _client.isSupported;

  /// What the disk holds, or [StorageUsage.unknown].
  Future<StorageUsage> storage() => _client.storage();

  /// What this console is, or [ConsoleFacts.unknown].
  Future<ConsoleFacts> facts() => _client.facts();

  /// Deletes captures older than [days], returning how many went.
  ///
  /// Does not return the new usage: the caller re-reads [storage].
  Future<int> deleteCapturesOlderThan(int days) =>
      _client.deleteCapturesOlderThan(days);
}
