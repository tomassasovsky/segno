import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/common/pedal_color_display.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_action_labels.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/pedal_button_legend.dart';
import 'package:segno/control/binding/pedal_colours.dart';
import 'package:segno/control/binding/pedal_led_labels.dart';
import 'package:segno/control/binding/pedal_led_map.dart';
import 'package:segno/control/binding/pedal_setup.dart';
import 'package:segno/control/binding/pedal_switch_names.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/pedal_setup/pedal_control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/setup_palette.dart';

/// The block beside the pedal board: what the selected pedal does.
///
/// MODE shows the modes its press and its hold enter in Tracks. BANK shows
/// what it does and which bank the track pedals are edited in. Every other
/// pedal shows its Press and Hold in Custom and its two Custom colours;
/// REC / PLAY and the track pedals also show their hold in Tracks.
class PedalSelectedBlock extends StatelessWidget {
  /// Creates a [PedalSelectedBlock].
  const new({
    required this.selected,
    required this.setup,
    required this.bank,
    required this.colors,
    required this.onEditModePress,
    required this.onEditModeHold,
    required this.onEditRecordHold,
    required this.onEditTrackHold,
    required this.onOpenCustom,
    required this.onEditColor,
    required this.onToggleBank,
    super.key,
  });

  /// The pedal being edited.
  final PedalButton selected;

  /// The draft.
  final PedalSetup setup;

  /// The bank the track pedals are edited in.
  final int bank;

  /// The selected pedal's Custom colour for each state.
  final Map<PedalLedState, PedalColor> colors;

  /// Opens the picker for MODE's press.
  final VoidCallback onEditModePress;

  /// Opens the picker for MODE's hold.
  final VoidCallback onEditModeHold;

  /// Opens the picker for REC / PLAY's hold in Tracks.
  final VoidCallback onEditRecordHold;

  /// Opens the picker for the track pedals' hold in Tracks.
  final VoidCallback onEditTrackHold;

  /// Opens Custom setup, on the selected pedal.
  final VoidCallback onOpenCustom;

  /// Opens the colour editor on one Custom state of the selected pedal.
  final ValueChanged<PedalLedState> onEditColor;

  /// Shows the track pedals in the other bank.
  final VoidCallback onToggleBank;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final bankLetter = String.fromCharCode(65 + bank);
    final channel = pedalTrackChannel(selected, bank);
    final title = switch (selected) {
      PedalButton.recPlay => l10n.setupPedalsTitleRecPlay,
      PedalButton.stop => l10n.setupPedalsTitleStop,
      PedalButton.undo => l10n.setupPedalsTitleUndo,
      PedalButton.clear => l10n.setupPedalsTitleClear,
      PedalButton.mode => l10n.setupPedalsTitleMode,
      PedalButton.bank => l10n.setupPedalsTitleBank,
      _ => l10n.setupPedalsTitleTrack((channel ?? 0) + 1),
    };
    final help = switch (selected) {
      PedalButton.mode => l10n.setupPedalsModeHelp,
      PedalButton.bank => l10n.pedalSetupBankNote,
      PedalButton.recPlay => l10n.setupPedalsHoldHelp,
      _ when channel != null => l10n.setupPedalsTrackHelp(bankLetter),
      _ => l10n.setupPedalsCustomHelp,
    };
    return SetupBlock(
      key: const Key('pedal_setup_selected'),
      title: title,
      help: help,
      gap: 0,
      children: [
        const SizedBox(height: 14),
        ...switch (selected) {
          PedalButton.mode => [
            _ModeRows(
              setup: setup,
              onEditPress: onEditModePress,
              onEditHold: onEditModeHold,
              onOpenCustom: onOpenCustom,
            ),
          ],
          PedalButton.bank => [
            SetupLinkRow(
              key: const Key('pedal_setup_bank_row'),
              label: l10n.setupPedalsBankShows,
              value: l10n.setupPedalsBankValue(bankLetter),
              last: true,
              onTap: onToggleBank,
            ),
          ],
          _ => [
            _AssignableRows(
              selected: selected,
              setup: setup,
              bank: bank,
              colors: colors,
              onEditRecordHold: onEditRecordHold,
              onEditTrackHold: onEditTrackHold,
              onOpenCustom: onOpenCustom,
              onEditColor: onEditColor,
            ),
          ],
        },
      ],
    );
  }
}

/// MODE: the mode its press and its hold enter in Tracks, and the way to
/// Custom setup.
class _ModeRows extends StatelessWidget {
  const new({
    required this.setup,
    required this.onEditPress,
    required this.onEditHold,
    required this.onOpenCustom,
  });

  final PedalSetup setup;
  final VoidCallback onEditPress;
  final VoidCallback onEditHold;
  final VoidCallback onOpenCustom;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final names = context.watch<TracksCubit>().state.names;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SetupLinkRow(
          key: const Key('pedal_setup_press'),
          label: l10n.setupPedalsPressTracks,
          value: controlActionLabel(l10n, names, ModeAction(setup.modePress)),
          onTap: onEditPress,
        ),
        SetupLinkRow(
          key: const Key('pedal_setup_hold'),
          label: l10n.setupPedalsHoldTracks,
          value: switch (setup.modeHold) {
            null => controlActionNone(l10n),
            final mode => controlActionLabel(l10n, names, ModeAction(mode)),
          },
          onTap: onEditHold,
        ),
        SetupLinkRow(
          key: const Key('pedal_setup_custom'),
          label: l10n.customSetupTitle,
          sub: l10n.setupPedalsCustomSetupSub,
          value: l10n.setupPedalsCustomSetupEdit,
          last: true,
          onTap: onOpenCustom,
        ),
      ],
    );
  }
}

/// A pedal Custom mode can assign: its hold in Tracks where that can be set,
/// then its Press and Hold in Custom, which open Custom setup on it, and its
/// colours there.
class _AssignableRows extends StatelessWidget {
  const new({
    required this.selected,
    required this.setup,
    required this.bank,
    required this.colors,
    required this.onEditRecordHold,
    required this.onEditTrackHold,
    required this.onOpenCustom,
    required this.onEditColor,
  });

  final PedalButton selected;
  final PedalSetup setup;
  final int bank;
  final Map<PedalLedState, PedalColor> colors;
  final VoidCallback onEditRecordHold;
  final VoidCallback onEditTrackHold;
  final VoidCallback onOpenCustom;
  final ValueChanged<PedalLedState> onEditColor;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final names = context.watch<TracksCubit>().state.names;
    final instruments = context.select<ControlCubit, Map<String, String>>(
      (cubit) => cubit.state.rig.instrumentNames,
    );
    final pair = setup.customFor(selected, bank: bank);
    String action(ControlAction? action) => switch (action) {
      null => controlActionNone(l10n),
      final action => controlActionLabel(
        l10n,
        names,
        action,
        instruments: instruments,
      ),
    };
    final track = kTrackSwitches.contains(selected);
    final colorEntries = colors.entries.toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (selected == PedalButton.recPlay)
          SetupLinkRow(
            key: const Key('pedal_setup_record_mute'),
            label: l10n.setupPedalsHoldTracks,
            value: recordHoldLabel(l10n, setup.recordHold),
            onTap: onEditRecordHold,
          )
        else if (track)
          SetupLinkRow(
            key: const Key('pedal_setup_record_mute'),
            label: l10n.setupPedalsHoldTracks,
            sub: l10n.setupPedalsTrackHoldSub,
            value: trackHoldLabel(l10n, setup.trackHold),
            onTap: onEditTrackHold,
          ),
        SetupLinkRow(
          key: const Key('pedal_setup_press'),
          label: l10n.setupPedalsPressCustom,
          value: action(pair.press),
          onTap: onOpenCustom,
        ),
        SetupLinkRow(
          key: const Key('pedal_setup_hold'),
          label: l10n.setupPedalsHoldCustom,
          value: action(pair.hold),
          last: colorEntries.isEmpty,
          onTap: onOpenCustom,
        ),
        for (final (i, MapEntry(key: state, value: color))
            in colorEntries.indexed)
          SetupLinkRow(
            key: Key('pedal_setup_color_${state.name}'),
            label: l10n.setupPedalsColour(pedalLedStateLabel(l10n, state)),
            trailing: PedalColourSwatch(color: color),
            last: i == colorEntries.length - 1,
            onTap: () => onEditColor(state),
          ),
      ],
    );
  }
}

/// A pedal colour as a small rounded square, for a row's end.
class PedalColourSwatch extends StatelessWidget {
  /// Creates a [PedalColourSwatch].
  const new({required this.color, super.key});

  /// The colour shown.
  final PedalColor color;

  @override
  Widget build(BuildContext context) => Container(
    width: 34,
    height: 34,
    decoration: BoxDecoration(
      color: pedalColorDisplay(color.r, color.g, color.b),
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: SetupPalette.line, width: 2),
    ),
  );
}

/// Pedal lights: the colours a track pedal lights in Tracks, which open the
/// light colours, and the way to each pedal's own colour.
class PedalLightsBlock extends StatelessWidget {
  /// Creates a [PedalLightsBlock].
  const new({
    required this.leds,
    required this.colours,
    required this.onOpenLights,
    required this.onOpenColours,
    super.key,
  });

  /// The draft's light colours.
  final PedalLedMap leds;

  /// Which pedal colours are chosen, or null while the pedals' setup is not
  /// read.
  final PedalColourSet? colours;

  /// Opens the light colours, from the swatches.
  final VoidCallback onOpenLights;

  /// Opens Pedal colours.
  final VoidCallback onOpenColours;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SetupBlock(
      title: l10n.setupPedalsLightsTitle,
      children: [
        // The board draws no way into the light colours; the swatches are
        // that way in.
        Semantics(
          button: true,
          label: l10n.setupPedalsLightsTitle,
          child: SetupFocusable(
            // The key the old LED colors tab had, which the swatches replace.
            key: const Key('pedal_setup_context_leds'),
            onActivate: onOpenLights,
            child: Row(
              children: [
                for (final (i, (state, label)) in [
                  (PedalLedState.recording, l10n.pedalLedStateRecording),
                  (PedalLedState.overdubbing, l10n.setupPedalsLightOverdub),
                  (PedalLedState.playing, l10n.pedalLedStatePlaying),
                  (PedalLedState.selected, l10n.pedalLedStateSelected),
                ].indexed) ...[
                  if (i > 0) const SizedBox(width: 10),
                  Expanded(
                    child: _LightSwatch(
                      key: Key('pedal_lights_${state.name}'),
                      color: leds.colorFor(
                        InteractionMode.record,
                        PedalLedGroup.tracks,
                        state,
                      ),
                      label: label,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        SetupLinkRow(
          key: const Key('pedal_setup_colours'),
          label: l10n.setupPedalsColours,
          sub: l10n.setupPedalsColoursSub,
          value: switch (colours) {
            null => null,
            PedalColourSet.onePerPedal =>
              l10n.appearancePedalColoursOnePerPedal,
            PedalColourSet.allWhite => l10n.appearancePedalColoursAllWhite,
            PedalColourSet.custom => l10n.appearancePedalColoursCustom,
          },
          last: true,
          onTap: onOpenColours,
        ),
      ],
    );
  }
}

/// One of Pedal lights' colours: a 40 high bar and its state under it.
class _LightSwatch extends StatelessWidget {
  const new({required this.color, required this.label, super.key});

  final PedalColor color;
  final String label;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Container(
        height: 40,
        decoration: BoxDecoration(
          color: pedalColorDisplay(color.r, color.g, color.b),
          borderRadius: BorderRadius.circular(8),
        ),
      ),
      const SizedBox(height: 8),
      Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          fontSize: 18,
          color: SetupPalette.muted,
          height: 1.17,
        ),
      ),
    ],
  );
}

/// External pedals: the two CTRL jacks, each with what is plugged into it,
/// what it drives first, and a dot per switch while its contact is closed.
class ExternalPedalsBlock extends StatelessWidget {
  /// Creates an [ExternalPedalsBlock].
  const new({required this.external, required this.onOpen, super.key});

  /// The saved jacks.
  final ExternalPedalSetup external;

  /// Opens a jack's setup.
  final ValueChanged<PedalCtrlJack> onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SetupBlock(
      title: l10n.setupPedalsExternalTitle,
      gap: 0,
      children: [
        const SizedBox(height: 14),
        for (final jack in PedalCtrlJack.values)
          _JackRow(
            key: Key('pedal_setup_jack_${jack.name}'),
            jack: jack,
            setup: external.forJack(jack),
            last: jack == PedalCtrlJack.values.last,
            onTap: () => onOpen(jack),
          ),
      ],
    );
  }
}

class _JackRow extends StatelessWidget {
  const new({
    required this.jack,
    required this.setup,
    required this.last,
    required this.onTap,
    super.key,
  });

  final PedalCtrlJack jack;
  final ExternalJackSetup setup;
  final bool last;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final type = setup.type;
    final first = PedalControl.of(setup, button: 0).firstOrNull;
    final press = setup.switchAt(0)?.gestures.press;
    final String? sub;
    if (first != null) {
      final labels = PedalControlLabels.watch(context, first);
      sub = '${labels.destination} · ${labels.name}';
    } else if (press != null) {
      sub = controlActionLabel(
        l10n,
        context.watch<TracksCubit>().state.names,
        press,
      );
    } else {
      sub = null;
    }
    return SetupLinkRow(
      label: externalJackName(l10n, jack),
      sub: sub,
      value: externalTypeLabel(l10n, type),
      last: last,
      trailing: type == ExternalJackType.expression
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (index, contact) in PedalCtrlContact.values.indexed)
                  if (index < type.switchCount) ...[
                    if (index > 0) const SizedBox(width: 8),
                    _ContactDot(
                      key: Key('external_contact_${jack.name}_$index'),
                      input: PedalCtrlInput(jack, contact),
                      name: externalSwitchName(l10n, jack, type, index),
                    ),
                  ],
              ],
            ),
      onTap: onTap,
    );
  }
}

/// Whether the switch on [input] has its contact closed: green while it is.
///
/// The contact, not the effect: a latching switch that is closed shows a lit
/// dot whether or not the action it runs left anything turned on.
class _ContactDot extends StatelessWidget {
  const new({required this.input, required this.name, super.key});

  final PedalCtrlInput input;

  /// What the switch is called, for a screen reader.
  final String name;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final closed = context.select<PedalCubit, bool>((cubit) {
      final reading = cubit.state.ctrl[input];
      return cubit.state.status == PedalLinkStatus.connected &&
          reading != null &&
          reading.kind == PedalCtrlKind.switchPedal &&
          reading.value > 0;
    });
    return Semantics(
      label: l10n.actionScoped(name, l10n.externalContact),
      toggled: closed,
      child: Container(
        width: 12,
        height: 12,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: closed ? SetupPalette.green : SetupPalette.switchOff,
        ),
      ),
    );
  }
}
