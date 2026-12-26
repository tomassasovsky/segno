import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_action_labels.dart';
import 'package:segno/control/binding/foot_fx_words.dart';
import 'package:segno/control/binding/pedal_binding.dart';
import 'package:segno/control/binding/pedal_button_legend.dart';
import 'package:segno/control/binding/pedal_setup.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/control/model/foot_speed.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/interaction_mode.dart';

/// The pedals the readout's Pedals view and foot mode take-over draw, in
/// the console's order from Undo rightwards: the rear pair, then the front
/// six. Rec/Play and Stop keep their jobs in every mode, so they are left
/// out.
const List<PedalButton> kReadoutPedals = [
  PedalButton.clear,
  PedalButton.bank,
  PedalButton.undo,
  PedalButton.mode,
  PedalButton.track1,
  PedalButton.track2,
  PedalButton.track3,
  PedalButton.track4,
];

/// What each pedal does in [mode] (SEG-237), worded for the readout: the
/// mode's name, a line on what its pedals do, and each pedal's job, marked
/// where it differs from Tracks mode. Null in Tuner mode, which the tuner
/// takes over.
///
/// [bank] is the bank the track pedals reach, [trackNames] every track's
/// stored name, [selected] the selected track, which Custom's Stop, Undo and
/// Rec/Play act on, and [pedalSetup] what Custom mode's pedals were given. [fx]
/// is what each pedal drives in FX mode, so both screens say the same words.
/// The Mixer pages on its own, so its track pedals follow [mixer] instead of
/// [bank]; on an Inputs page they reach what [mixerInput] names by slot.
/// [inputName] is what a live input or an instrument is called.
ReadoutPedals? readoutPedalsOf(
  AppLocalizations l10n, {
  required InteractionMode mode,
  required int bank,
  required List<String> trackNames,
  required SelectedTrack selected,
  required String Function(int input) inputName,
  FootFxProjection? fx,
  PedalSetup pedalSetup = const PedalSetup(),
  FootMixerSelection mixer = const FootMixerSelection(),
  String? Function(int slot)? mixerInput,
}) {
  if (mode == InteractionMode.tuner) return null;
  final mixerInputs =
      mode == InteractionMode.mixer && mixer.domain == FootMixerDomain.inputs;
  final fxInputs =
      mode == InteractionMode.fx && fx?.view.domain == FootMixerDomain.inputs;
  // The track pedals are 1 to 4 on every page of inputs.
  final reached = fxInputs
      ? 0
      : mode != InteractionMode.mixer
      ? bank
      : mixerInputs
      ? 0
      : mixer.page;
  String trackName(PedalButton button) {
    final channel = pedalTrackChannel(button, reached)!;
    return l10n.displayTrackName(
      channel < trackNames.length ? trackNames[channel] : '',
      channel,
    );
  }

  String selectInput(PedalButton button) {
    final name = mixerInput?.call(pedalTrackChannel(button, 0)!);
    return name == null ? '' : l10n.actionSelectTrack(name);
  }

  String job(InteractionMode mode, PedalButton button) {
    final track = PedalBindingKey.isBankKeyed(button);
    if (mode == InteractionMode.custom) {
      final press = pedalSetup.customFor(button, bank: bank).press;
      return button == PedalButton.mode
          ? l10n.actionModeExit
          : press == null
          ? ''
          : selectedTrackCommandLabel(
                  l10n,
                  trackNames,
                  press,
                  selected: selected,
                ) ??
                controlActionLabel(l10n, trackNames, press);
    }
    if (button == PedalButton.mode) {
      return mode.isPlateState ? l10n.readoutPedalModes : l10n.actionModeExit;
    }
    return switch (mode) {
      InteractionMode.record || InteractionMode.custom => switch (button) {
        PedalButton.undo => l10n.readoutPedalUndo,
        PedalButton.clear => l10n.readoutPedalClear,
        PedalButton.bank => l10n.actionNextBank,
        _ when track => l10n.readoutPedalRecordTrack(trackName(button)),
        _ => '',
      },
      InteractionMode.mute => switch (button) {
        _ when track => l10n.readoutPedalMuteTrack(trackName(button)),
        _ => job(InteractionMode.record, button),
      },
      InteractionMode.fx => switch (button) {
        PedalButton.undo => l10n.readoutPedalUndo,
        PedalButton.bank when fxInputs => l10n.footSessionsNextPage,
        PedalButton.bank =>
          bank == 0
              ? l10n.footMixerTracksPage(5, 8)
              : l10n.footMixerTracksPage(1, 4),
        _ when fx != null =>
          FootFxWords(
                l10n,
                trackNames,
                inputName: inputName,
              ).press(fx[button], named: true) ??
              '',
        _ => '',
      },
      InteractionMode.mixer => switch (button) {
        PedalButton.undo => l10n.footMixerVolumeDown,
        PedalButton.clear => l10n.footMixerVolumeUp,
        PedalButton.bank when mixerInputs => l10n.footSessionsNextPage,
        PedalButton.bank =>
          mixer.page == 0
              ? l10n.footMixerTracksPage(5, 8)
              : l10n.footMixerTracksPage(1, 4),
        _ when track && mixerInputs => selectInput(button),
        _ when track => l10n.actionSelectTrack(trackName(button)),
        _ => '',
      },
      InteractionMode.fade => switch (button) {
        PedalButton.undo => l10n.footFadeTimeDown,
        PedalButton.clear => l10n.footFadeTimeUp,
        PedalButton.bank => l10n.actionNextBank,
        _ when track => l10n.readoutPedalFadeTrack(trackName(button)),
        _ => '',
      },
      InteractionMode.reverse => switch (button) {
        PedalButton.bank => l10n.footReverseSwitchBank,
        _ when track => l10n.readoutPedalReverseTrack(trackName(button)),
        _ => '',
      },
      InteractionMode.speed =>
        switch (FootSpeedProjection.pedalRoles[button]?.factor) {
          SpeedFactor.normal => l10n.footSpeedNormal,
          SpeedFactor.half => l10n.footSpeedHalf,
          SpeedFactor.twice => l10n.footSpeedDouble,
          SpeedFactor.fourfold => l10n.footSpeedFourfold,
          SpeedFactor.eightfold => l10n.footSpeedEightfold,
          null => '',
        },
      InteractionMode.transpose => switch (button) {
        PedalButton.undo => l10n.footTransposeDown,
        PedalButton.clear => l10n.footTransposeUp,
        PedalButton.bank => l10n.footTransposeSwitchBank,
        _ when track => l10n.actionSelectTrack(trackName(button)),
        _ => '',
      },
      InteractionMode.tempo => switch (button) {
        PedalButton.undo => l10n.stageTempoSlower,
        PedalButton.clear => l10n.stageTempoFaster,
        PedalButton.track1 => l10n.loopTempoTap,
        PedalButton.track2 => l10n.loopTempoHearClick,
        PedalButton.track3 => l10n.loopTempoCountIn,
        PedalButton.track4 => l10n.stageTempoHalf,
        _ => '',
      },
      InteractionMode.bounce => switch (button) {
        PedalButton.undo => l10n.readoutPedalUndo,
        PedalButton.clear => l10n.readoutPedalBounceOptions,
        PedalButton.bank => l10n.actionNextBank,
        _ when track => l10n.actionSelectTrack(trackName(button)),
        _ => '',
      },
      InteractionMode.backing => switch (button) {
        PedalButton.undo => l10n.footBackingPrevious,
        PedalButton.clear => l10n.stageBackingNext,
        PedalButton.bank => l10n.footBackingNextPage,
        _ when track => l10n.readoutPedalBackingFile,
        _ => '',
      },
      InteractionMode.peel => switch (button) {
        PedalButton.undo => l10n.readoutPedalUndo,
        PedalButton.bank => l10n.footPeelSwitchBank,
        _ when track => l10n.readoutPedalPeelTrack(trackName(button)),
        _ => '',
      },
      InteractionMode.multiply => switch (button) {
        PedalButton.undo => l10n.readoutPedalUndo,
        PedalButton.clear => l10n.footLengthDouble,
        PedalButton.bank => l10n.actionNextBank,
        _ when track => l10n.actionSelectTrack(trackName(button)),
        _ => '',
      },
      InteractionMode.divide => switch (button) {
        PedalButton.undo => l10n.footLengthFirstHalf,
        PedalButton.clear => l10n.footLengthLastHalf,
        PedalButton.bank => l10n.actionNextBank,
        _ when track => l10n.actionSelectTrack(trackName(button)),
        _ => '',
      },
      InteractionMode.sessions => switch (button) {
        PedalButton.undo => l10n.footSessionsSave,
        PedalButton.clear => l10n.footSessionsPreviousPage,
        PedalButton.bank => l10n.footSessionsNextPage,
        _ when track => l10n.footSessionsOpen,
        _ => '',
      },
      InteractionMode.tuner => '',
    };
  }

  // Custom's Undo names its track, and still undoes as Tracks' does.
  bool differs(PedalButton button) =>
      job(mode, button) != job(InteractionMode.record, button) &&
      !(mode == InteractionMode.custom &&
          button == PedalButton.undo &&
          pedalSetup.customFor(button, bank: bank).press ==
              const CommandAction(ControlCommand.undo));

  String name(PedalButton button) => switch (button) {
    PedalButton.undo => l10n.readoutPedalUndo,
    PedalButton.clear => l10n.readoutPedalClear,
    PedalButton.mode => l10n.readoutPedalMode,
    PedalButton.bank => l10n.readoutPedalBank,
    _ => l10n.controlTrackSwitchName(pedalTrackChannel(button, reached)! + 1),
  };

  return ReadoutPedals(
    title: l10n.readoutFootModeTitle(_modeName(l10n, mode)).toUpperCase(),
    help: fxInputs ? l10n.readoutPedalHelpFxInputs : _help(l10n, mode),
    tone: readoutModeToneOf(mode),
    pedals: [
      for (final button in kReadoutPedals)
        ReadoutPedal(
          button: button.name,
          name: name(button),
          job: job(mode, button),
          differs: differs(button),
          exit: button == PedalButton.mode && !mode.isPlateState,
        ),
    ],
  );
}

/// The colour family [mode] is drawn in on the readout.
ReadoutModeTone readoutModeToneOf(InteractionMode mode) => switch (mode) {
  InteractionMode.record || InteractionMode.mute => ReadoutModeTone.tracks,
  InteractionMode.fx => ReadoutModeTone.fx,
  InteractionMode.custom => ReadoutModeTone.custom,
  InteractionMode.mixer => ReadoutModeTone.mixer,
  InteractionMode.fade ||
  InteractionMode.reverse ||
  InteractionMode.speed ||
  InteractionMode.transpose ||
  InteractionMode.tempo ||
  InteractionMode.bounce ||
  InteractionMode.backing ||
  InteractionMode.peel ||
  InteractionMode.tuner ||
  InteractionMode.multiply ||
  InteractionMode.divide ||
  InteractionMode.sessions => ReadoutModeTone.tool,
};

String _modeName(AppLocalizations l10n, InteractionMode mode) => switch (mode) {
  InteractionMode.record || InteractionMode.mute => l10n.readoutFootModeTracks,
  InteractionMode.fx => l10n.actionModeFx,
  InteractionMode.custom => l10n.actionModeCustom,
  InteractionMode.mixer => l10n.footMixerTitle,
  InteractionMode.fade => l10n.actionModeFade,
  InteractionMode.reverse => l10n.actionModeReverse,
  InteractionMode.speed => l10n.actionModeSpeed,
  InteractionMode.transpose => l10n.actionModeTranspose,
  InteractionMode.tempo => l10n.actionModeTempo,
  InteractionMode.bounce => l10n.actionModeBounce,
  InteractionMode.backing => l10n.actionModeBacking,
  InteractionMode.peel => l10n.actionModePeel,
  InteractionMode.tuner => l10n.actionModeTuner,
  InteractionMode.multiply => l10n.actionModeMultiply,
  InteractionMode.divide => l10n.actionModeDivide,
  InteractionMode.sessions => l10n.actionModeSessions,
};

String _help(AppLocalizations l10n, InteractionMode mode) => switch (mode) {
  InteractionMode.record => l10n.readoutPedalHelpRecord,
  InteractionMode.mute => l10n.readoutPedalHelpMute,
  InteractionMode.fx => l10n.readoutPedalHelpFx,
  InteractionMode.custom => l10n.readoutPedalHelpCustom,
  InteractionMode.mixer => l10n.readoutPedalHelpMixer,
  InteractionMode.fade => l10n.readoutPedalHelpFade,
  InteractionMode.reverse => l10n.readoutPedalHelpReverse,
  InteractionMode.speed => l10n.readoutPedalHelpSpeed,
  InteractionMode.transpose => l10n.readoutPedalHelpTranspose,
  InteractionMode.tempo => l10n.readoutPedalHelpTempo,
  InteractionMode.bounce => l10n.readoutPedalHelpBounce,
  InteractionMode.backing => l10n.readoutPedalHelpBacking,
  InteractionMode.peel => l10n.readoutPedalHelpPeel,
  InteractionMode.tuner => l10n.readoutPedalHelpTuner,
  InteractionMode.multiply => l10n.readoutPedalHelpMultiply,
  InteractionMode.divide => l10n.readoutPedalHelpDivide,
  InteractionMode.sessions => l10n.readoutPedalHelpSessions,
};
