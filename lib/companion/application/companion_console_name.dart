import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:settings_repository/settings_repository.dart';

/// What phones and tablets call this console: the name its player gave it,
/// or the one it shipped with.
///
/// It is read at startup, so a console that cannot say its name still starts,
/// and again when the player names it.
Future<String> companionConsoleName({
  required ConsoleFactsRepository facts,
  required SettingsRepository settings,
}) async {
  const shipped = 'Segno';
  try {
    final ConsoleFacts(:name, :serial) = await facts.facts();
    final given = serial.isEmpty
        ? null
        : await settings.loadConsoleName(serial);
    return [given ?? '', name, shipped].firstWhere((name) => name.isNotEmpty);
  } on Object {
    return shipped;
  }
}
