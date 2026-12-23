import 'package:console_facts_client/console_facts_client.dart';
import 'package:console_facts_repository/src/console_facts_models.dart';

/// The console's own facts: disk use, identity, and capture retention.
///
/// The client reports what the box's files say. This repository is what the
/// app asks: a [StorageUsage], a [ConsoleFacts], and how many captures were
/// older than a given number of days.
class ConsoleFactsRepository {
  /// Creates a [ConsoleFactsRepository] over [_client].
  const new({required this._client});

  final ConsoleFactsClient _client;

  /// Whether this build can answer any of the below.
  bool get isSupported => _client.isSupported;

  /// What the disk holds, or [StorageUsage.unknown].
  Future<StorageUsage> storage() async {
    final reading = await _client.storage();
    if (!reading.known) return const StorageUsage.unknown();
    return StorageUsage(
      sessionBytes: reading.sessionBytes,
      captureBytes: reading.captureBytes,
      pluginBytes: reading.pluginBytes,
      systemBytes: reading.systemBytes,
      freeBytes: reading.freeBytes,
      pluginCount: reading.pluginCount,
    );
  }

  /// What this console is, or [ConsoleFacts.unknown].
  Future<ConsoleFacts> facts() async {
    final reading = await _client.facts();
    final flash = reading.lastFlashed;
    return ConsoleFacts(
      name: reading.name,
      serial: reading.serial,
      systemImage: reading.systemImage,
      panels: reading.panels,
      lastFlashed: flash == null
          ? null
          : ConsoleBoardFlash(
              firmware: flash.firmware,
              protocol: flash.protocol,
            ),
    );
  }

  /// Whether this build can delete captures ([deleteCapturesOlderThan]).
  bool get canDeleteCaptures => _client.canRemoveCaptures;

  /// Deletes captures older than [days], returning how many went.
  ///
  /// The only write. It does not return the new usage: the caller re-reads
  /// [storage] afterwards, so what the face shows is measured rather than a
  /// model of what the delete should have done. A source with no retention
  /// store reports 0.
  Future<int> deleteCapturesOlderThan(int days) => _client.removeCaptures(days);

  /// How many devices an earlier build paired over Bluetooth.
  Future<int> retiredBluetoothPairings() => _client.retiredBluetoothPairings();
}
