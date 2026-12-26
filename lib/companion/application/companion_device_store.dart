import 'package:companion_repository/companion_repository.dart';
import 'package:settings_repository/settings_repository.dart';

/// Keeps the paired phones and tablets in the console's settings.
class SettingsCompanionDeviceStore implements CompanionDeviceStore {
  /// Creates a [SettingsCompanionDeviceStore] over [_settings].
  const new(this._settings);

  final SettingsRepository _settings;

  @override
  Future<CompanionSettings> load() async =>
      switch (await _settings.loadCompanionSettings()) {
        null => const CompanionSettings(),
        final saved => CompanionSettings.fromJson(saved),
      };

  @override
  Future<void> save(CompanionSettings settings) =>
      _settings.saveCompanionSettings(settings.toJson());
}
