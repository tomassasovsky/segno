import 'package:segno/control/binding/pedal_led_map.dart';
import 'package:segno/l10n/l10n.dart';

/// What Setup calls [light].
String pedalLightLabel(AppLocalizations l10n, PedalLight light) =>
    switch (light) {
      PedalLight.recording => l10n.pedalLightsRecording,
      PedalLight.overdub => l10n.pedalLightsOverdub,
      PedalLight.playing => l10n.pedalLightsPlaying,
      PedalLight.selected => l10n.pedalLightsSelected,
      PedalLight.pressed => l10n.pedalLightsPressed,
    };
