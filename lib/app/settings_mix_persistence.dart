import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:settings_repository/settings_repository.dart';

/// Persists a coordinator candidate as one appliance-wide settings value.
class SettingsMixPersistence implements MixSettingsPersistence {
  /// Uses the existing settings store; no second persistence owner is needed.
  const new(this.settings);

  /// The settings repository carrying the canonical mix value.
  final SettingsRepository settings;

  @override
  Future<InterfaceSetup> loadInterface(String device) async {
    final saved = await settings.loadMixSettings(device);
    final (:trimDb, :pan, :pairs) = saved.inputSetup;
    final (:level, :muted, :mono, :balance) = saved.outputSetup;
    return (
      inputs: InputSetup(trimDb: trimDb, pan: pan, pairs: pairs),
      outputs: OutputSetup.fromMaps(
        level: level,
        muted: muted,
        mono: mono,
        balance: balance,
      ),
      // Only a switched-off output is saved.
      disabledOutputs: {
        for (var output = 0; output < kMaxOutputs; output++)
          if (await settings.loadOutputEnabled(
                device: device,
                output: output,
              ) ==
              false)
            output,
      },
    );
  }

  @override
  Future<void> saveOutputEnabled(
    String device, {
    required int output,
    required bool enabled,
  }) => settings.saveOutputEnabled(
    device: device,
    output: output,
    enabled: enabled,
  );

  @override
  Future<String?> read(String device) => settings.readMixSettingsCheckpoint();

  @override
  Future<void> write(String device, MixSettingsSnapshot candidate) =>
      settings.replaceMixSettings(
        device: device,
        mix: (
          trackLevels: candidate.trackLevels,
          trackPans: candidate.trackPans,
          laneLevels: candidate.laneLevels,
          monitorLevels: candidate.monitorLevels,
          laneInputs: candidate.laneInputs,
          laneOutputs: candidate.laneOutputs,
          laneCounts: candidate.laneCounts,
          inputSetup: device.isEmpty
              ? (trimDb: const {}, pan: const {}, pairs: const {})
              : (
                  trimDb: candidate.inputSetup.trimDb,
                  pan: candidate.inputSetup.pan,
                  pairs: candidate.inputSetup.pairs,
                ),
          outputSetup: device.isEmpty
              ? (
                  level: const {},
                  muted: const {},
                  mono: const {},
                  balance: const {},
                )
              : candidate.outputSetup.toMaps(),
        ),
      );

  @override
  Future<void> restore(String device, String? checkpoint) =>
      settings.restoreMixSettingsCheckpoint(checkpoint);
}
