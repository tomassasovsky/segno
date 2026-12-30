import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/common/leave_guard.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/pedal_switch_names.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/external_pedals/external_pedal_drawings.dart';
import 'package:segno/control/view/external_pedals/external_pedal_parts.dart';
import 'package:segno/control/view/external_pedals/external_setup_flows.dart';
import 'package:segno/control/view/external_pedals/plugged_pedal.dart';
import 'package:segno/control/view/pedal_setup/pedal_control.dart';
import 'package:segno/control/view/pedal_setup/pedal_control_dialog.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/theme/pedal_board_palette.dart';
import 'package:segno/theme/theme.dart';

/// The two CTRL jacks side by side (`EXTERNAL / Jacks`): what is plugged in
/// each, and what it does. Edits are a draft until Save, which writes the
/// jacks alone: whatever else of the pedal setup another page holds or has
/// saved is left as it is. Learn and Rock end in "is set", so their Done
/// saves that one jack at once.
class ExternalPedalsPage extends StatefulWidget {
  /// Creates an [ExternalPedalsPage].
  const new({this.focus, this.teach = false, super.key});

  /// The jack whose block is ringed.
  final PedalCtrlJack? focus;

  /// Whether to start teaching the pedal on [focus] at once: Rock for an
  /// expression pedal, Learn for a footswitch.
  final bool teach;

  @override
  State<ExternalPedalsPage> createState() => _ExternalPedalsPageState();
}

class _ExternalPedalsPageState extends State<ExternalPedalsPage> {
  ExternalPedalSetup? _draft;
  bool _saving = false;
  String? _error;

  /// The switch last picked on each jack, drawn ringed.
  final Map<PedalCtrlJack, int> _picked = {};

  @override
  void initState() {
    super.initState();
    if (widget.teach && widget.focus != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_teachPlugged(widget.focus!));
      });
    }
  }

  /// Teaches what is on [jack] now, whatever type it was set to before.
  Future<void> _teachPlugged(PedalCtrlJack jack) =>
      switch (pluggedKind(context.read<PedalCubit>().state, jack)) {
        PedalCtrlKind.expression => _teach(jack),
        PedalCtrlKind.switchPedal => _learn(jack),
        PedalCtrlKind.none || null => Future<void>.value(),
      };

  ExternalPedalSetup get _saved =>
      context.read<ControlCubit>().state.pedalSetup.external;

  ExternalPedalSetup get _setup => _draft ?? _saved;

  ExternalJackSetup _jack(PedalCtrlJack jack) => _setup.forJack(jack);

  void _edit(PedalCtrlJack jack, ExternalJackSetup next) => setState(() {
    _draft = _setup.withJack(jack, next);
    _error = null;
  });

  Future<void> _save() async {
    final draft = _draft;
    if (draft == null) {
      Navigator.of(context).pop();
      return;
    }
    final stored = await _store((_) => draft);
    if (stored && mounted) Navigator.of(context).pop();
  }

  /// Saves what [change] makes of the stored jacks; false, with the reason
  /// on the page, when that was refused or failed.
  Future<bool> _store(
    ExternalPedalSetup Function(ExternalPedalSetup current) change,
  ) async {
    final control = context.read<ControlCubit>();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await control.changePedalSetup(
        (current) => current.copyWith(external: change(current.external)),
      );
      return true;
    } on FxReachOverBudget {
      // Refused, not failed: the draft stays, to take something off.
      if (mounted) setState(() => _error = context.l10n.fxBindOverBudget);
    } on Object {
      if (mounted) setState(() => _error = context.l10n.pedalSetupSaveFailed);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
    return false;
  }

  /// Takes [next], just taught on [jack], and saves that jack alone; the
  /// other one's draft stays a draft. What cannot be saved stays in the
  /// draft, with the page saying why.
  Future<void> _keepTaught(PedalCtrlJack jack, ExternalJackSetup next) async {
    _edit(jack, next);
    final conflict = ExternalPedalSetup()
        .withJack(jack, next)
        .heldPressConflict;
    // A stored setup that could not be read is replaced only by Save.
    final unavailable = context
        .read<ControlCubit>()
        .state
        .pedalSetupUnavailable;
    if (conflict != null || unavailable) return;
    final stored = await _store((current) => current.withJack(jack, next));
    if (!stored || !mounted) return;
    if (_draft?.sameConfigurationAs(_saved) ?? false) {
      setState(() => _draft = null);
    }
  }

  Future<void> _pickSwitch(
    PedalCtrlJack jack,
    int index,
    String side,
    SwitchGesture gesture,
  ) async {
    final l10n = context.l10n;
    setState(() => _picked[jack] = index);
    final next = await pickSwitchAction(
      context,
      title: l10n.extPickerTitle(
        externalJackName(l10n, jack),
        side,
        switch (gesture) {
          SwitchGesture.press => l10n.pedalSetupPress,
          SwitchGesture.hold => l10n.pedalSetupHold,
          SwitchGesture.change => l10n.externalOnChange,
        },
      ),
      setup: _jack(jack).switchAt(index)!,
      gesture: gesture,
    );
    if (next == null || !mounted) return;
    _edit(jack, _jack(jack).withSwitch(index, next));
  }

  void _setHardware(PedalCtrlJack jack, ExternalSwitchHardware hardware) {
    var setup = _jack(jack);
    for (var i = 0; i < setup.type.switchCount; i++) {
      setup = setup.withSwitch(
        i,
        setup.switchAt(i)!.copyWith(hardware: hardware),
      );
    }
    _edit(jack, setup);
  }

  /// Opens a control kept on the switch [index] of [jack]: its values, or
  /// its removal.
  Future<void> _openControl(
    PedalCtrlJack jack,
    int index,
    PedalControl control,
  ) async {
    bool kept() => PedalControl.of(
      _jack(jack),
      button: index,
    ).any((other) => other.target == control.target);
    final request = await showPedalControlDialog(
      context,
      control: control,
      latching:
          _jack(jack).switchAt(index)?.hardware ==
          ExternalSwitchHardware.latching,
      canChange: false,
      onChanged: (next) {
        // A value typed in is put back as the dialog closes, which must not
        // bring back a control that was just removed.
        if (!mounted || !kept()) return;
        _edit(jack, next.writtenTo(_jack(jack), button: index));
      },
    );
    if (request != PedalControlRequest.remove || !mounted) return;
    _edit(jack, control.removedFrom(_jack(jack), button: index));
  }

  Future<void> _learn(PedalCtrlJack jack) async {
    final next = await showSwitchLearn(context, jack: jack, setup: _jack(jack));
    if (next != null && mounted) await _keepTaught(jack, next);
  }

  Future<void> _teach(PedalCtrlJack jack) async {
    final next = await showTravelFlow(
      context,
      jack: jack,
      setup: _jack(jack).copyWith(type: ExternalJackType.expression),
    );
    if (next != null && mounted) await _keepTaught(jack, next);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // A save from elsewhere shows here while nothing is drafted.
    final live = context.watch<ControlCubit>().state;
    final setup = _setup;
    // A While held note with a Hold beside it cannot be saved, as on the
    // Pedals page: Save stays off and the first such switch is named.
    final conflict = setup.heldPressConflict;
    final warning =
        _error ??
        (conflict == null
            ? live.pedalSetupUnavailable
                  ? l10n.pedalSetupUnavailable
                  : null
            : l10n.pedalHeldPressConflict(
                externalSwitchName(
                  l10n,
                  conflict.jack,
                  setup.forJack(conflict.jack).type,
                  PedalCtrlContact.values.indexOf(conflict.contact),
                ),
              ));
    return LeaveGuard(
      changed: !setup.sameConfigurationAs(live.pedalSetup.external),
      busy: _saving,
      canSave: conflict == null,
      onSave: () => unawaited(_save()),
      child: ColoredBox(
        color: context.stagePalette.band,
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              BoardHeader(
                title: l10n.extPedalsTitle,
                leadingLabel: l10n.extBack,
                onLeading: () => Navigator.of(context).maybePop(),
                trailing: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 12,
                    children: [
                      BoardButton(
                        key: const Key('ext_cancel'),
                        label: l10n.extCancel,
                        anchor: AlignmentDirectional.centerEnd,
                        onTap: () => Navigator.of(context).pop(),
                      ),
                      BoardButton(
                        key: const Key('ext_save'),
                        label: l10n.extSave,
                        primary: true,
                        anchor: AlignmentDirectional.centerEnd,
                        onTap: _saving || conflict != null ? null : _save,
                      ),
                    ],
                  ),
                ],
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 14, 24, 18),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 12,
                    children: [
                      for (final jack in PedalCtrlJack.values)
                        Expanded(
                          child: _JackBlock(
                            key: Key('ext_jack_${jack.name}'),
                            jack: jack,
                            setup: _jack(jack),
                            focus: widget.focus == jack,
                            picked: _picked[jack] ?? 0,
                            onType: (type) =>
                                _edit(jack, _jack(jack).copyWith(type: type)),
                            onHardware: (hardware) =>
                                _setHardware(jack, hardware),
                            onLearn: () => _learn(jack),
                            onTeach: () => _teach(jack),
                            onPick: (index, side, gesture) =>
                                _pickSwitch(jack, index, side, gesture),
                            onControl: (index, control) =>
                                unawaited(_openControl(jack, index, control)),
                            onEdit: (mapping) => editExpressionValue(
                              context,
                              current: () => _jack(jack),
                              mapping: mapping,
                              onChanged: (next) => _edit(jack, next),
                            ),
                            onChooseAnother: (index, control) =>
                                chooseAnotherControl(
                                  context,
                                  current: () => _jack(jack),
                                  button: index,
                                  control: control,
                                  onChanged: (next) => _edit(jack, next),
                                ),
                            onAdd: () => addExpressionValue(
                              context,
                              current: () => _jack(jack),
                              onChanged: (next) => _edit(jack, next),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (warning != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(28, 0, 28, 18),
                  child: BoardText(
                    warning,
                    key: Key(
                      _error != null
                          ? 'ext_save_error'
                          : conflict != null
                          ? 'ext_held_conflict'
                          : 'ext_unavailable',
                    ),
                    size: 21,
                    color: context.stagePalette.record,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _JackBlock extends StatelessWidget {
  const new({
    required this.jack,
    required this.setup,
    required this.focus,
    required this.picked,
    required this.onType,
    required this.onHardware,
    required this.onLearn,
    required this.onTeach,
    required this.onPick,
    required this.onControl,
    required this.onChooseAnother,
    required this.onEdit,
    required this.onAdd,
    super.key,
  });

  final PedalCtrlJack jack;
  final ExternalJackSetup setup;
  final bool focus;
  final int picked;
  final ValueChanged<ExternalJackType> onType;
  final ValueChanged<ExternalSwitchHardware> onHardware;
  final VoidCallback onLearn;
  final VoidCallback onTeach;
  final void Function(int index, String side, SwitchGesture gesture) onPick;
  final void Function(int index, PedalControl control) onControl;
  final void Function(int index, PedalControl control) onChooseAnother;
  final ValueChanged<ExpressionMapping> onEdit;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final type = setup.type;
    return BoardBlock(
      title: externalJackName(l10n, jack),
      focus: focus,
      gap: 16,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 270,
            child: PedalPictureGround(
              child: _JackPicture(jack: jack, setup: setup, picked: picked),
            ),
          ),
          const SizedBox(height: 16),
          BoardChoice<ExternalJackType>(
            values: ExternalJackType.values,
            selected: type,
            keyOf: (value) => Key('ext_type_${jack.name}_${value.name}'),
            labelOf: (value) => switch (value) {
              ExternalJackType.expression => l10n.extTypeExpression,
              ExternalJackType.singleSwitch => l10n.extTypeSingle,
              ExternalJackType.dualSwitch => l10n.extTypeDual,
            },
            minHeight: 72,
            onSelected: onType,
          ),
          const SizedBox(height: 16),
          Expanded(
            child: BoardSwap(
              child: type == ExternalJackType.expression
                  ? _ExpressionBody(
                      key: const ValueKey('expression'),
                      jack: jack,
                      setup: setup,
                      onEdit: onEdit,
                      onChooseAnother: (control) => onChooseAnother(0, control),
                      onAdd: onAdd,
                      onTeach: onTeach,
                    )
                  : _SwitchBody(
                      key: ValueKey(type),
                      jack: jack,
                      setup: setup,
                      picked: picked,
                      onHardware: onHardware,
                      onLearn: onLearn,
                      onPick: onPick,
                      onControl: onControl,
                      onChooseAnother: onChooseAnother,
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _JackPicture extends StatelessWidget {
  const new({required this.jack, required this.setup, required this.picked});

  final PedalCtrlJack jack;
  final ExternalJackSetup setup;
  final int picked;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (setup.type == ExternalJackType.expression) {
      return ExpressionPedalDrawing(
        width: 420,
        position: context.select<PedalCubit, double?>(
          (cubit) => expressionPosition(
            cubit.state,
            jack,
            setup.expression.calibration,
          ),
        ),
      );
    }
    final dual = setup.type == ExternalJackType.dualSwitch;
    final tip = context.select<PedalCubit, bool>(
      (cubit) => contactClosed(
        cubit.state,
        PedalCtrlInput(jack, PedalCtrlContact.tip),
      ),
    );
    final ring = context.select<PedalCubit, bool>(
      (cubit) => contactClosed(
        cubit.state,
        PedalCtrlInput(jack, PedalCtrlContact.ring),
      ),
    );
    SwitchLook look(int index, {required bool closed}) => closed
        ? SwitchLook.pressed
        : dual && index == picked
        ? SwitchLook.marked
        : SwitchLook.idle;
    return SwitchPedalDrawing(
      scale: 360 / 380,
      looks: [
        look(0, closed: tip),
        if (dual) look(1, closed: ring),
      ],
      labels: dual
          ? [l10n.extTip.toUpperCase(), l10n.extRing.toUpperCase()]
          : const [],
    );
  }
}

class _ExpressionBody extends StatelessWidget {
  const new({
    required this.jack,
    required this.setup,
    required this.onEdit,
    required this.onChooseAnother,
    required this.onAdd,
    required this.onTeach,
    super.key,
  });

  final PedalCtrlJack jack;
  final ExternalJackSetup setup;
  final ValueChanged<ExpressionMapping> onEdit;
  final ValueChanged<PedalControl> onChooseAnother;
  final VoidCallback onAdd;
  final VoidCallback onTeach;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ListView(
      padding: EdgeInsets.zero,
      children: [
        for (final mapping in setup.expression.mappings)
          ExpressionValueRow(
            jack: jack,
            mapping: mapping,
            calibration: setup.expression.calibration,
            ruled: mapping != setup.expression.mappings.last,
            onTap: () => onEdit(mapping),
            onChooseAnother: () => onChooseAnother(PedalSweep(mapping)),
          ),
        const SizedBox(height: 16),
        Row(
          spacing: 12,
          children: [
            BoardButton(
              key: Key('ext_add_value_${jack.name}'),
              label: l10n.extAddValue,
              onTap: onAdd,
            ),
            BoardButton(
              key: Key('ext_teach_${jack.name}'),
              label: l10n.extTeachTravel,
              onTap: onTeach,
            ),
          ],
        ),
      ],
    );
  }
}

class _SwitchBody extends StatelessWidget {
  const new({
    required this.jack,
    required this.setup,
    required this.picked,
    required this.onHardware,
    required this.onLearn,
    required this.onPick,
    required this.onControl,
    required this.onChooseAnother,
    super.key,
  });

  final PedalCtrlJack jack;
  final ExternalJackSetup setup;
  final int picked;
  final ValueChanged<ExternalSwitchHardware> onHardware;
  final VoidCallback onLearn;
  final void Function(int index, String side, SwitchGesture gesture) onPick;
  final void Function(int index, PedalControl control) onControl;
  final void Function(int index, PedalControl control) onChooseAnother;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final dual = setup.type == ExternalJackType.dualSwitch;
    final hardware = setup.switchAt(0)!.hardware;
    final names = dual ? [l10n.extTip, l10n.extRing] : [l10n.extSwitch];
    final contacts = [PedalCtrlContact.tip, PedalCtrlContact.ring];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 72,
          child: Row(
            spacing: 14,
            children: [
              Expanded(
                child: BoardChoice<ExternalSwitchHardware>(
                  values: ExternalSwitchHardware.values,
                  selected: hardware,
                  minHeight: 72,
                  keyOf: (value) =>
                      Key('ext_hardware_${jack.name}_${value.name}'),
                  labelOf: (value) => switch (value) {
                    ExternalSwitchHardware.momentary => l10n.extMomentary,
                    ExternalSwitchHardware.latching => l10n.extLatching,
                  },
                  onSelected: onHardware,
                ),
              ),
              _LearnAgainButton(
                key: Key('ext_learn_${jack.name}'),
                onTap: onLearn,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Expanded(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              for (final (index, name) in names.indexed) ...[
                _LiveSwitchRow(
                  id: 'ext_switch_${jack.name}_$index',
                  input: PedalCtrlInput(jack, contacts[index]),
                  name: name,
                  setup: setup.switchAt(index)!,
                  selected: dual && index == picked,
                  ruled:
                      index < names.length - 1 ||
                      PedalControl.of(setup, button: index).isNotEmpty,
                  onPick: (gesture) => onPick(index, name, gesture),
                ),
                // An effect or a value stored on the switch still runs with
                // it, so it shows here while there is one.
                for (final control in PedalControl.of(setup, button: index))
                  _KeptControlRow(
                    control: control,
                    onTap: () => onControl(index, control),
                    onChooseAnother: () => onChooseAnother(index, control),
                  ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// An effect a switch turns on, or a value it sets, under the switch's row.
class _KeptControlRow extends StatelessWidget {
  const new({
    required this.control,
    required this.onTap,
    required this.onChooseAnother,
  });

  final PedalControl control;
  final VoidCallback onTap;
  final VoidCallback onChooseAnother;

  @override
  Widget build(BuildContext context) {
    final labels = PedalControlLabels.watch(context, control);
    if (labels.effectRemoved) {
      return RemovedEffectRow(
        id: 'ext_control_${control.target}',
        place: labels.destination,
        onTap: onTap,
        onChooseAnother: onChooseAnother,
      );
    }
    return BoardLinkRow(
      key: Key('ext_control_${control.target}'),
      leading: ControlDot(
        color: !labels.available
            ? context.pedalBoardPalette.faint
            : switch (control.target) {
                final ControlValueTarget target => expressionValueColor(
                  context.pedalBoardPalette,
                  target,
                ),
                _ => context.pedalBoardPalette.fxValue,
              },
      ),
      label: labels.name,
      value: labels.available
          ? labels.destination
          : context.l10n.expressionUnavailableNote,
      onTap: onTap,
    );
  }
}

/// A switch row with its live dot.
class _LiveSwitchRow extends StatelessWidget {
  const new({
    required this.id,
    required this.input,
    required this.name,
    required this.setup,
    required this.selected,
    required this.ruled,
    required this.onPick,
  });

  final String id;
  final PedalCtrlInput input;
  final String name;
  final ExternalSwitchSetup setup;
  final bool selected;
  final bool ruled;
  final ValueChanged<SwitchGesture> onPick;

  @override
  Widget build(BuildContext context) => SwitchActionRow(
    id: id,
    name: name,
    setup: setup,
    selected: selected,
    ruled: ruled,
    pressed: context.select<PedalCubit, bool>(
      (cubit) => contactClosed(cubit.state, input),
    ),
    onPick: onPick,
  );
}

/// Learn again: the outlined button with the turn-back arrow.
class _LearnAgainButton extends StatelessWidget {
  const new({required this.onTap, super.key});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final label = context.l10n.extLearnAgain;
    return BoardTappable(
      semanticLabel: label,
      onTap: onTap,
      builder: (context, pressed) => AnimatedContainer(
        duration: boardPressEase(pressed),
        curve: Curves.easeOut,
        height: 72,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: pressed
              ? context.stagePalette.buttonPressed
              : context.stagePalette.buttonPressed.withValues(alpha: 0),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: pressed
                ? context.stagePalette.edgePressed
                : context.stagePalette.edge,
            width: 2,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              LucideIcons.rotateCcw,
              color: context.stagePalette.soft,
              size: 26,
            ),
            const SizedBox(width: 10),
            BoardText(
              label,
              size: 23,
              weight: FontWeight.w700,
              color: context.stagePalette.soft,
            ),
          ],
        ),
      ),
    );
  }
}
