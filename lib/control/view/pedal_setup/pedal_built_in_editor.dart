import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/common/pedal_color_display.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_action_labels.dart';
import 'package:segno/control/binding/pedal_button_legend.dart';
import 'package:segno/control/binding/pedal_led_labels.dart';
import 'package:segno/control/binding/pedal_led_map.dart';
import 'package:segno/control/binding/pedal_setup.dart';
import 'package:segno/control/binding/pedal_switch_names.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/pedal_setup/pedal_control.dart';
import 'package:segno/control/view/pedal_setup/pedal_controls_grid.dart';
import 'package:segno/control/view/pedal_setup/pedal_field.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/theme/theme.dart';

/// The editor under the pedal map for one of the console's ten pedals.
///
/// A pedal that Custom mode can assign shows its Press and Hold there, its
/// two colours, under its name what it does in Record and Mute (the hold the
/// track pedals share, REC / PLAY's hold, or that the action is fixed), and
/// to the right of that what it controls in FX mode (SEG-197). MODE shows
/// its two mode actions. BANK shows what it does and nothing to edit.
class PedalBuiltInEditor extends StatelessWidget {
  /// Creates a [PedalBuiltInEditor].
  const new({
    required this.selected,
    required this.setup,
    required this.bank,
    required this.colors,
    required this.onEditModePress,
    required this.onEditModeHold,
    required this.onEditRecordHold,
    required this.onEditTrackHold,
    required this.onEditCustom,
    required this.onEditColor,
    required this.controlsPage,
    required this.onAddControl,
    required this.onOpenControl,
    required this.onControlsPage,
    super.key,
  });

  /// Which page of the FX mode controls shows.
  final int controlsPage;

  /// Starts choosing an FX mode control to add.
  final VoidCallback onAddControl;

  /// Opens one FX mode control.
  final ValueChanged<PedalControl> onOpenControl;

  /// Shows another page of the FX mode controls.
  final ValueChanged<int> onControlsPage;

  /// The pedal being edited.
  final PedalButton selected;

  /// The draft.
  final PedalSetup setup;

  /// The bank the track pedals are being edited in.
  final int bank;

  /// The selected pedal's Custom mode colour for each state.
  final Map<PedalLedState, PedalColor> colors;

  /// Opens the picker for MODE's Press.
  final VoidCallback onEditModePress;

  /// Opens the picker for MODE's Hold.
  final VoidCallback onEditModeHold;

  /// Opens the picker for REC / PLAY's hold in Record and Mute.
  final VoidCallback onEditRecordHold;

  /// Opens the picker for the track pedals' hold in Record and Mute.
  final VoidCallback onEditTrackHold;

  /// Opens the picker for the selected pedal's Custom mode Press or Hold.
  final void Function({required bool hold}) onEditCustom;

  /// Opens the colour editor on one state of the selected pedal.
  final ValueChanged<PedalLedState> onEditColor;

  /// The editor's height: the field row, and under it the Record and Mute
  /// field beside the FX mode controls.
  static const double height = 126 + PedalControlsGrid.height;

  /// Where the fields start. The pedal's name has the column before it.
  static const double fieldsLeft = 332;

  static const double _nameWidth = 308;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final bankLetter = String.fromCharCode(65 + bank);
    return SizedBox(
      height: height,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: PedalFieldLabel.band,
            width: _nameWidth,
            child: PedalEditorHeading(
              name: pedalSwitchLabel(l10n, selected, bank),
              sub: switch (selected) {
                PedalButton.mode => l10n.pedalSetupSubRecordMute,
                PedalButton.bank => l10n.pedalSetupSubBankShowing(bankLetter),
                _ when kTrackSwitches.contains(selected) =>
                  l10n.pedalSetupSubCustomBank(bankLetter),
                _ => l10n.pedalSetupSubCustom,
              },
            ),
          ),
          Positioned.fill(
            child: switch (selected) {
              PedalButton.mode => _ModeBody(
                setup: setup,
                onEditPress: onEditModePress,
                onEditHold: onEditModeHold,
              ),
              PedalButton.bank => const _BankBody(),
              _ => _AssignableBody(
                selected: selected,
                setup: setup,
                bank: bank,
                colors: colors,
                onEditRecordHold: onEditRecordHold,
                onEditTrackHold: onEditTrackHold,
                onEditCustom: onEditCustom,
                onEditColor: onEditColor,
              ),
            },
          ),
          if (selected != PedalButton.mode && selected != PedalButton.bank)
            Positioned(
              left: fieldsLeft,
              right: 0,
              top: 126,
              child: PedalControlsGrid(
                controls: PedalControl.ofControls(
                  setup.fxControlsFor(selected, bank: bank),
                ),
                position: null,
                emptyNote: l10n.pedalControlsEmptyFx,
                fxMode: true,
                page: controlsPage,
                onAdd: onAddControl,
                onOpen: onOpenControl,
                onPage: onControlsPage,
              ),
            ),
        ],
      ),
    );
  }
}

/// A note in the editor: what a pedal does that cannot be changed.
class _Note extends StatelessWidget {
  const new(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => AppText(
    text,
    style: TextStyle(
      color: context.surface.textSecondary,
      fontSize: 20,
      height: 28 / 20,
    ),
  );
}

/// MODE: the mode its press enters and the mode its hold enters, in Record
/// and Mute.
class _ModeBody extends StatelessWidget {
  const new({
    required this.setup,
    required this.onEditPress,
    required this.onEditHold,
  });

  final PedalSetup setup;
  final VoidCallback onEditPress;
  final VoidCallback onEditHold;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final names = context.watch<TracksCubit>().state.names;
    return Stack(
      children: [
        Positioned(
          left: PedalBuiltInEditor.fieldsLeft,
          right: 0,
          top: 0,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: PedalField(
                  key: const Key('pedal_setup_press'),
                  label: l10n.pedalSetupPress,
                  semanticLabel: l10n.pedalSetupPress,
                  value: controlActionLabel(
                    l10n,
                    names,
                    ModeAction(setup.modePress),
                  ),
                  onTap: onEditPress,
                ),
              ),
              SizedBox(width: context.spacing.lg),
              Expanded(
                child: PedalField(
                  key: const Key('pedal_setup_hold'),
                  label: l10n.pedalSetupHold,
                  semanticLabel: l10n.pedalSetupHold,
                  value: switch (setup.modeHold) {
                    null => controlActionNone(l10n),
                    final mode => controlActionLabel(
                      l10n,
                      names,
                      ModeAction(mode),
                    ),
                  },
                  onTap: onEditHold,
                ),
              ),
            ],
          ),
        ),
        Positioned(
          left: PedalBuiltInEditor.fieldsLeft,
          top: 140,
          width: 1400,
          child: _Note(
            l10n.pedalSetupModeNote,
            key: const Key('pedal_setup_mode_note'),
          ),
        ),
      ],
    );
  }
}

/// BANK: what it does, and that a second tap on the map shows the other
/// bank.
class _BankBody extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Stack(
      children: [
        Positioned(
          left: PedalBuiltInEditor.fieldsLeft,
          top: 38,
          width: 1400,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Note(
                l10n.pedalSetupBankNote,
                key: const Key('pedal_setup_bank_note'),
              ),
              _Note(l10n.pedalSetupBankNoteAgain),
            ],
          ),
        ),
      ],
    );
  }
}

/// A pedal Custom mode can assign: its Press, Hold and colours there, and
/// under its name what it does in Record and Mute.
class _AssignableBody extends StatelessWidget {
  const new({
    required this.selected,
    required this.setup,
    required this.bank,
    required this.colors,
    required this.onEditRecordHold,
    required this.onEditTrackHold,
    required this.onEditCustom,
    required this.onEditColor,
  });

  final PedalButton selected;
  final PedalSetup setup;
  final int bank;
  final Map<PedalLedState, PedalColor> colors;
  final VoidCallback onEditRecordHold;
  final VoidCallback onEditTrackHold;
  final void Function({required bool hold}) onEditCustom;
  final ValueChanged<PedalLedState> onEditColor;

  static const double _colorWidth = 240.5;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final names = context.watch<TracksCubit>().state.names;
    final pair = setup.customFor(selected, bank: bank);
    final instruments = context.select<ControlCubit, Map<String, String>>(
      (cubit) => cubit.state.rig.instrumentNames,
    );
    final track = kTrackSwitches.contains(selected);
    final gap = SizedBox(width: context.spacing.lg);
    // What the pedal's hold does in Record and Mute, where that can be set.
    final (recordMuteHold, onEditRecordMute) = switch (selected) {
      PedalButton.recPlay => (
        recordHoldLabel(l10n, setup.recordHold),
        onEditRecordHold,
      ),
      _ when track => (trackHoldLabel(l10n, setup.trackHold), onEditTrackHold),
      _ => (null, null),
    };
    return Stack(
      children: [
        Positioned(
          left: PedalBuiltInEditor.fieldsLeft,
          right: 0,
          top: 0,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: PedalField(
                  key: const Key('pedal_setup_press'),
                  label: l10n.pedalSetupPress,
                  semanticLabel: l10n.pedalSetupPress,
                  value: switch (pair.press) {
                    null => controlActionNone(l10n),
                    final action => controlActionLabel(
                      l10n,
                      names,
                      action,
                      instruments: instruments,
                    ),
                  },
                  onTap: () => onEditCustom(hold: false),
                ),
              ),
              gap,
              Expanded(
                child: PedalField(
                  key: const Key('pedal_setup_hold'),
                  label: l10n.pedalSetupHold,
                  semanticLabel: l10n.pedalSetupHold,
                  value: switch (pair.hold) {
                    null => controlActionNone(l10n),
                    final action => controlActionLabel(
                      l10n,
                      names,
                      action,
                      instruments: instruments,
                    ),
                  },
                  onTap: () => onEditCustom(hold: true),
                ),
              ),
              for (final MapEntry(key: state, value: color)
                  in colors.entries) ...[
                gap,
                SizedBox(
                  width: _colorWidth,
                  child: _ColorField(
                    key: Key('pedal_setup_color_${state.name}'),
                    label: pedalLedStateLabel(l10n, state),
                    color: color,
                    onTap: () => onEditColor(state),
                  ),
                ),
              ],
            ],
          ),
        ),
        Positioned(
          left: 0,
          top: 142,
          width: PedalBuiltInEditor._nameWidth,
          child: AppText(
            track
                ? l10n.pedalSetupRecordMuteTracks
                : l10n.pedalSetupSubRecordMute,
            key: const Key('pedal_setup_record_mute_caption'),
            // Two lines fit over the field, for a translation that needs
            // them.
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: surface.textSecondary,
              fontSize: 17,
              height: 24 / 17,
            ),
          ),
        ),
        if (recordMuteHold != null && onEditRecordMute != null)
          Positioned(
            left: 0,
            top: 194,
            width: PedalBuiltInEditor._nameWidth,
            child: PedalField(
              key: const Key('pedal_setup_record_mute'),
              semanticLabel: l10n.pedalSetupSubRecordMute,
              value: l10n.pedalSetupHoldValue(recordMuteHold),
              fontSize: 22,
              inset: 18,
              onTap: onEditRecordMute,
            ),
          )
        else
          Positioned(
            left: 0,
            top: 218,
            width: PedalBuiltInEditor._nameWidth,
            child: AppText(
              l10n.pedalSetupFixedNote,
              key: const Key('pedal_setup_record_mute_fixed'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: surface.textPrimary,
                fontSize: 17,
                height: 24 / 17,
              ),
            ),
          ),
      ],
    );
  }
}

/// One of the pedal's Custom mode colours: its state's name over a box
/// showing the hue.
class _ColorField extends StatelessWidget {
  const new({
    required this.label,
    required this.color,
    required this.onTap,
    super.key,
  });

  final String label;
  final PedalColor color;
  final VoidCallback onTap;

  static const double _dot = 40;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      PedalFieldLabel(label),
      PedalFieldSurface(
        semanticLabel: label,
        semanticValue: color.toString(),
        onTap: onTap,
        child: Center(
          child: Container(
            width: _dot,
            height: _dot,
            decoration: BoxDecoration(
              color: pedalColorDisplay(color.r, color.g, color.b),
              shape: BoxShape.circle,
              border: Border.all(color: context.surface.borderSubtle),
            ),
          ),
        ),
      ),
    ],
  );
}
