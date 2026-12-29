import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/interaction_mode.dart';

/// What the band's chip and the 7-inch readout's Pedals view call a foot mode:
/// `Tracks`, `Mute`, `Mixer`.
String footModeName(AppLocalizations l10n, InteractionMode mode) =>
    switch (mode) {
      InteractionMode.record => l10n.readoutFootModeTracks,
      InteractionMode.mute => l10n.plateStateMute,
      InteractionMode.fx => l10n.actionModeFx,
      InteractionMode.custom => l10n.actionModeCustom,
      InteractionMode.mixer => l10n.footMixerTitle,
      InteractionMode.fade => l10n.actionModeFade,
      InteractionMode.reverse => l10n.actionModeReverse,
      InteractionMode.speed => l10n.actionModeSpeed,
      InteractionMode.transpose => l10n.actionModeTranspose,
      InteractionMode.quantize => l10n.loopQuantizeTitle,
      InteractionMode.tempo => l10n.actionModeTempo,
      InteractionMode.bounce => l10n.actionModeBounce,
      InteractionMode.backing => l10n.actionModeBacking,
      InteractionMode.peel => l10n.actionModePeel,
      InteractionMode.tuner => l10n.actionModeTuner,
      InteractionMode.multiply => l10n.actionModeMultiply,
      InteractionMode.divide => l10n.actionModeDivide,
      InteractionMode.sessions => l10n.actionModeSessions,
    };
