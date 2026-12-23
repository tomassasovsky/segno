import 'package:console_facts_client/src/console_facts_client.dart';
import 'package:console_facts_client/src/console_facts_reading.dart';

/// What a build that is not the appliance answers: nothing, honestly.
///
/// This is what the app gets today on every platform. It is not a stub waiting
/// to be filled in at the call sites — it *is* the correct answer for a
/// desktop build, and the faces are written against it first.
class UnsupportedConsoleFactsClient implements ConsoleFactsClient {
  /// Creates an [UnsupportedConsoleFactsClient].
  const new();

  @override
  bool get isSupported => false;

  @override
  Future<StorageReading> storage() async => unknownStorage;

  @override
  Future<ConsoleFactsReading> facts() async => unknownFacts;

  @override
  bool get canRemoveCaptures => false;

  @override
  Future<int> removeCaptures(int days) async => 0;

  @override
  Future<int> retiredBluetoothPairings() async => 0;
}
