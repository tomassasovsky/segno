import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_action_labels.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/pedal_switch_names.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/pedal_setup/expression_position_panel.dart';
import 'package:segno/control/view/pedal_setup/pedal_control.dart';
import 'package:segno/control/view/pedal_setup/pedal_controls_grid.dart';
import 'package:segno/control/view/pedal_setup/pedal_field.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/theme/theme.dart';

/// One of a jack switch's actions.
enum PedalJackAction {
  /// A press of a momentary switch.
  press,

  /// A hold of a momentary switch.
  hold,

  /// A change of a latching switch.
  change;

  /// What the action is called.
  String label(AppLocalizations l10n) => switch (this) {
    press => l10n.pedalSetupPress,
    hold => l10n.pedalSetupHold,
    change => l10n.externalOnChange,
  };

  /// What it does on [setup], or `null` for nothing.
  ControlAction? of(ExternalSwitchSetup setup) => switch (this) {
    press => setup.gestures.press,
    hold => setup.gestures.hold,
    change => setup.change,
  };
}

/// The editor under the pedal map for one CTRL jack: what is plugged into it,
/// what its switch does or where its expression pedal is, and what it
/// controls.
class PedalJackEditor extends StatelessWidget {
  /// Creates a [PedalJackEditor].
  const new({
    required this.jack,
    required this.setup,
    required this.button,
    required this.controlsPage,
    required this.onEditType,
    required this.onButton,
    required this.onEditAction,
    required this.onHardware,
    required this.onCalibrate,
    required this.onAddControl,
    required this.onOpenControl,
    required this.onControlsPage,
    super.key,
  });

  /// The jack being edited.
  final PedalCtrlJack jack;

  /// Its setup in the page's draft.
  final ExternalJackSetup setup;

  /// The switch being edited.
  final int button;

  /// Which page of its controls shows.
  final int controlsPage;

  /// Opens the pedal type picker.
  final VoidCallback onEditType;

  /// Edits another switch.
  final ValueChanged<int> onButton;

  /// Opens the picker for one of the switch's actions.
  final ValueChanged<PedalJackAction> onEditAction;

  /// Says whether the switch is momentary or latching.
  final ValueChanged<ExternalSwitchHardware> onHardware;

  /// Opens Calibrate.
  final VoidCallback onCalibrate;

  /// Starts choosing a control to add.
  final VoidCallback onAddControl;

  /// Opens one of the controls.
  final ValueChanged<PedalControl> onOpenControl;

  /// Shows another page of the controls.
  final ValueChanged<int> onControlsPage;

  /// The editor's height: the field row, the heading and three rows of
  /// controls.
  static const double height = 430;

  /// Where the fields start, right of the name.
  static const double _fieldsLeft = 332;

  static const double _nameWidth = 308;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final expression = setup.type == ExternalJackType.expression;
    final switchSetup = setup.switchAt(button);
    final raw = context.select<PedalCubit, int?>(
      (cubit) => expression ? expressionReading(cubit.state, jack) : null,
    );
    final calibration = setup.expression.calibration;
    final position = raw == null ? null : calibration?.positionOf(raw);
    return SizedBox(
      height: height,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: 0,
            top: PedalFieldLabel.band,
            width: _nameWidth,
            child: PedalEditorHeading(
              name: externalJackName(l10n, jack),
              sub: l10n.pedalSetupSubEveryMode,
            ),
          ),
          Positioned(
            left: 0,
            top: 126,
            width: _nameWidth,
            child: PedalField(
              key: const Key('external_type'),
              semanticLabel: l10n.externalPedalType,
              value: externalTypeLabel(l10n, setup.type),
              fontSize: 21,
              inset: 18,
              height: 56,
              onTap: onEditType,
            ),
          ),
          if (setup.type.switchCount > 1)
            Positioned(
              left: 0,
              top: 194,
              width: _nameWidth,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  for (var index = 0; index < setup.type.switchCount; index++)
                    LoopChoiceButton(
                      key: Key('external_button_$index'),
                      label: l10n.externalButton(index + 1),
                      selected: index == button,
                      onTap: () => onButton(index),
                      width: 150,
                      height: PedalFieldSurface.height,
                      fontSize: 21,
                    ),
                ],
              ),
            ),
          Positioned(
            left: _fieldsLeft,
            right: 0,
            top: 0,
            height: PedalFieldLabel.band + PedalFieldSurface.height,
            child: switchSetup == null
                ? _ExpressionRow(
                    raw: raw,
                    calibration: calibration,
                    position: position,
                    onCalibrate: onCalibrate,
                  )
                : _SwitchRow(
                    setup: switchSetup,
                    onEditAction: onEditAction,
                    onHardware: onHardware,
                  ),
          ),
          Positioned(
            left: _fieldsLeft,
            right: 0,
            top: 126,
            child: PedalControlsGrid(
              controls: PedalControl.of(setup, button: button),
              position: position,
              emptyNote: expression
                  ? l10n.expressionEmpty
                  : l10n.externalControlsEmpty,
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

/// A switch: Press and Hold, or On change, and whether it is momentary or
/// latching.
class _SwitchRow extends StatelessWidget {
  const new({
    required this.setup,
    required this.onEditAction,
    required this.onHardware,
  });

  final ExternalSwitchSetup setup;
  final ValueChanged<PedalJackAction> onEditAction;
  final ValueChanged<ExternalSwitchHardware> onHardware;

  /// Where the row's three columns start, each [_column] wide.
  static const double _second = 513;
  static const double _third = 1027;
  static const double _column = 497;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final latching = setup.hardware == ExternalSwitchHardware.latching;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: 0,
          top: 0,
          width: _column,
          child: _ActionField(
            action: latching ? PedalJackAction.change : PedalJackAction.press,
            setup: setup,
            onEdit: onEditAction,
          ),
        ),
        if (latching)
          Positioned(
            left: _second,
            top: PedalFieldLabel.band,
            width: _column,
            child: AppText(
              l10n.externalChangeNote,
              key: const Key('external_note'),
              style: TextStyle(
                color: surface.textSecondary,
                fontSize: 17,
                height: 24 / 17,
              ),
            ),
          )
        else ...[
          Positioned(
            left: _second,
            top: 0,
            width: _column,
            child: _ActionField(
              action: PedalJackAction.hold,
              setup: setup,
              onEdit: onEditAction,
            ),
          ),
          // Right of the Hold label, on the line above its field.
          Positioned(
            left: 577,
            top: -12,
            width: 434,
            height: 40,
            child: Align(
              alignment: Alignment.bottomRight,
              child: AppText(
                setup.gestures.hold == null
                    ? l10n.externalPressNote
                    : l10n.externalHoldNote,
                key: const Key('external_note'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyle(
                  color: surface.textSecondary,
                  fontSize: 16,
                  height: 20 / 16,
                ),
              ),
            ),
          ),
        ],
        Positioned(
          left: _third,
          top: 0,
          right: 0,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PedalFieldLabel(l10n.externalSwitchType),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  for (final value in ExternalSwitchHardware.values)
                    LoopChoiceButton(
                      key: Key('external_hardware_${value.name}'),
                      label: switch (value) {
                        ExternalSwitchHardware.momentary =>
                          l10n.externalHardwareMomentary,
                        ExternalSwitchHardware.latching =>
                          l10n.externalHardwareLatching,
                      },
                      selected: value == setup.hardware,
                      onTap: () => onHardware(value),
                      width: 240,
                      height: PedalFieldSurface.height,
                      fontSize: 21,
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The field for one of a switch's actions.
class _ActionField extends StatelessWidget {
  const new({required this.action, required this.setup, required this.onEdit});

  final PedalJackAction action;
  final ExternalSwitchSetup setup;
  final ValueChanged<PedalJackAction> onEdit;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final names = context.watch<TracksCubit>().state.names;
    final instruments = context.select<ControlCubit, Map<String, String>>(
      (cubit) => cubit.state.rig.instrumentNames,
    );
    final label = action.label(l10n);
    return PedalField(
      key: Key('external_${action.name}'),
      label: label,
      semanticLabel: label,
      value: switch (action.of(setup)) {
        null => controlActionNone(l10n),
        final assigned => controlActionLabel(
          l10n,
          names,
          assigned,
          instruments: instruments,
        ),
      },
      onTap: () => onEdit(action),
    );
  }
}

/// An expression pedal: where it is, and Calibrate.
///
/// The meter shows the raw reading whether or not the pedal has been
/// calibrated, so a performer can see the jack is alive. The number shows the
/// position in the taught travel, and nothing until there is a travel to
/// measure against.
class _ExpressionRow extends StatelessWidget {
  const new({
    required this.raw,
    required this.calibration,
    required this.position,
    required this.onCalibrate,
  });

  final int? raw;
  final ExpressionCalibration? calibration;
  final double? position;
  final VoidCallback onCalibrate;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final status = raw == null
        ? l10n.expressionNotConnected
        : calibration == null || !calibration!.isUsable
        ? l10n.expressionCalibrationNeeded
        : null;
    final ends = TextStyle(
      color: surface.textTertiary,
      fontSize: 18,
      height: 22 / 18,
    );
    return Stack(
      children: [
        Positioned(
          left: 0,
          top: 0,
          child: PedalFieldLabel(l10n.expressionPosition),
        ),
        if (status != null)
          Positioned(
            right: 257,
            top: 4,
            child: AppText(
              status,
              key: const Key('expression_status'),
              style: TextStyle(
                color: surface.warning,
                fontSize: 16,
                height: 20 / 16,
              ),
            ),
          ),
        Positioned(
          left: 0,
          top: PedalFieldLabel.band,
          width: 110,
          height: PedalFieldSurface.height,
          child: Align(
            alignment: Alignment.centerLeft,
            child: AppText(
              switch (position) {
                null => l10n.expressionNoReading,
                final position => '${(position * 100).round()}%',
              },
              key: const Key('expression_position'),
              style: TextStyle(
                color: surface.textPrimary,
                fontSize: 30,
                height: 1,
              ),
            ),
          ),
        ),
        Positioned(
          left: 116,
          right: 257,
          top: 64,
          child: ExpressionPositionMeter(
            key: const Key('expression_meter'),
            raw: raw,
            calibration: calibration,
          ),
        ),
        Positioned(
          left: 116,
          right: 257,
          top: 84,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              AppText(l10n.expressionHeel, style: ends),
              AppText(l10n.expressionToe, style: ends),
            ],
          ),
        ),
        Positioned(
          right: 0,
          top: PedalFieldLabel.band,
          child: Opacity(
            opacity: raw == null ? surface.disabledOpacity : 1,
            child: LoopOutlinedButton(
              key: const Key('expression_calibrate'),
              width: 241,
              height: PedalFieldSurface.height,
              fontSize: 21,
              label: l10n.expressionCalibrate,
              // Nothing to capture until the jack has reported a position:
              // the ends are readings, and there are none.
              onTap: raw == null ? null : onCalibrate,
            ),
          ),
        ),
      ],
    );
  }
}
