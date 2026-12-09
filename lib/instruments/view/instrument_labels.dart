import 'package:instrument_repository/instrument_repository.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/instruments/model/instrument_feedback.dart';
import 'package:segno/l10n/l10n.dart';

/// [id] as the ARB select key: hyphens dropped, the next letter capitalised
/// (`synth-bass` reads `synthBass`).
String _selectKey(String id) =>
    id.replaceAllMapped(RegExp('-([a-z])'), (m) => m.group(1)!.toUpperCase());

/// The name of sound [soundId].
String soundName(AppLocalizations l10n, String soundId) =>
    l10n.instrumentsSound(_selectKey(soundId));

/// The name of what [sound] plays: a patch's name, or a Live device
/// preset's own name.
String instrumentSoundName(AppLocalizations l10n, Sound sound) =>
    switch (sound) {
      PatchSound(:final id) => soundName(l10n, id),
      AbletonSound(:final presetName) => presetName,
    };

/// The name of [family].
String familyName(AppLocalizations l10n, SoundFamily family) =>
    l10n.instrumentsFamily(family.name);

/// The label of [family]'s parameter [key]: a string section's attack is
/// its bow attack.
String parameterName(AppLocalizations l10n, SoundFamily family, String key) =>
    l10n.instrumentsParam(
      family == SoundFamily.strings && key == 'attack' ? 'bowAttack' : key,
    );

/// [parameter]'s readout at [setting] (0..100): a percentage, seconds to
/// two places, or whole hertz.
String parameterValue(SoundParameter parameter, double setting) =>
    switch (parameter.unit) {
      SoundUnit.percent => '${setting.round()}%',
      SoundUnit.seconds => '${parameter.valueAt(setting).toStringAsFixed(2)} s',
      SoundUnit.hertz => '${parameter.valueAt(setting).round()} Hz',
    };

/// The glyph the strip shows for [family]: a keyboard, a waveform for the
/// synths and basses, or a pad grid for the kits.
IconData familyIcon(SoundFamily? family) => switch (family) {
  SoundFamily.synths || SoundFamily.bass => LucideIcons.audioWaveform,
  SoundFamily.drums => LucideIcons.layoutGrid,
  _ => LucideIcons.keyboardMusic,
};

const _noteNames = [
  'C',
  'C♯',
  'D',
  'D♯',
  'E',
  'F',
  'F♯',
  'G',
  'G♯',
  'A',
  'A♯',
  'B',
];

/// [note]'s name, C3 being 60 (D11).
String noteName(int note) => '${_noteNames[note % 12]}${note ~/ 12 - 2}';

/// The words for [reason]; [device] names a disconnected MIDI device.
String silentReasonText(
  AppLocalizations l10n,
  SilentReason reason, {
  required String device,
}) => switch (reason) {
  SilentReason.audioFailed => l10n.instrumentsReasonAudioFailed,
  SilentReason.soundUnavailable => l10n.instrumentsReasonUnavailable,
  SilentReason.monitoringOff => l10n.instrumentsReasonMonitoringOff,
  SilentReason.muted => l10n.instrumentsReasonMuted,
  SilentReason.noOutput => l10n.instrumentsReasonNoOutput,
  SilentReason.monitoringWaiting => l10n.instrumentsReasonWaiting,
  SilentReason.noController => l10n.instrumentsReasonNoController,
  SilentReason.disconnected => l10n.instrumentsReasonDisconnected(device),
};
