import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/common/sheet_scroll_fade.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/expression_catalogue.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/pedal_switch_names.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/control_value_readout.dart';
import 'package:segno/control/view/external_pedals/expression_value_picker_page.dart';
import 'package:segno/control/view/external_pedals/external_pedal_drawings.dart';
import 'package:segno/control/view/external_pedals/external_pedal_parts.dart';
import 'package:segno/control/view/pedal_setup/pedal_control.dart';
import 'package:segno/control/view/pedal_setup/pedal_control_dialog.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/fade_time_label.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/theme/pedal_board_palette.dart';
import 'package:segno/theme/theme.dart';

/// Opens Learn: step on the left switch, then the right one, then pick what
/// they do. Returns [setup] as learnt, or `null` when it was cancelled.
Future<ExternalJackSetup?> showSwitchLearn(
  BuildContext context, {
  required PedalCtrlJack jack,
  required ExternalJackSetup setup,
}) => Navigator.of(context).push(
  BoardSheetRoute<ExternalJackSetup>(
    builder: (_) => SwitchLearnFlow(jack: jack, setup: setup),
  ),
);

/// Opens Rock: the pedal's travel heel to toe, then its values. Returns
/// [setup] with the travel, or `null` when it was cancelled.
Future<ExternalJackSetup?> showTravelFlow(
  BuildContext context, {
  required PedalCtrlJack jack,
  required ExternalJackSetup setup,
}) => Navigator.of(context).push(
  BoardSheetRoute<ExternalJackSetup>(
    builder: (_) => TravelFlow(jack: jack, setup: setup),
  ),
);

/// Opens [mapping] of the expression pedal in [current] for editing, and
/// hands every change to [onChanged]: its range as it moves, another value
/// in its place, or its removal.
Future<void> editExpressionValue(
  BuildContext context, {
  required ExternalJackSetup Function() current,
  required ExpressionMapping mapping,
  required ValueChanged<ExternalJackSetup> onChanged,
}) async {
  final control = PedalSweep(mapping);
  bool moves(ControlValueTarget target) =>
      current().expression.mappings.any((m) => m.target == target);
  final request = await showPedalControlDialog(
    context,
    control: control,
    latching: false,
    onChanged: (next) {
      // A value typed in is put back as the dialog closes, which must not
      // bring back a value that was just removed.
      if (!moves(mapping.target)) return;
      onChanged(next.writtenTo(current(), button: 0));
    },
  );
  if (!context.mounted) return;
  switch (request) {
    case PedalControlRequest.change:
      if (controlEffectRemoved(
        context.read<ControlCubit>().state.rig,
        mapping.target,
      )) {
        await chooseAnotherControl(
          context,
          current: current,
          button: 0,
          control: control,
          onChanged: onChanged,
        );
        return;
      }
      final target = await pickExpressionValue(
        context,
        title: context.l10n.extAddValue,
        taken: {
          for (final m in current().expression.mappings)
            if (m.target != mapping.target) m.target,
        },
      );
      if (target == null || !context.mounted) return;
      final jack = current();
      onChanged(
        jack.copyWith(
          expression: jack.expression.copyWith(
            mappings: [
              // Another value starts on its own whole range: a range set for
              // one value means something else on another (a fader's toe
              // would cap an effect's parameter).
              for (final m in jack.expression.mappings)
                if (m.target == mapping.target)
                  ExpressionMapping(target: target)
                else
                  m,
            ],
          ),
        ),
      );
    case PedalControlRequest.remove:
      onChanged(control.removedFrom(current(), button: 0));
    case null:
  }
}

/// Asks what [control], whose effect was removed, drives instead on the
/// switch [button] of the jack in [current], or on its expression pedal. Its
/// range, or its values and when they apply, stay as they were.
Future<void> chooseAnotherControl(
  BuildContext context, {
  required ExternalJackSetup Function() current,
  required int button,
  required PedalControl control,
  required ValueChanged<ExternalJackSetup> onChanged,
}) async {
  final target = await pickReplacement(
    context,
    replacing: control.target,
    taken: {
      for (final other in PedalControl.of(current(), button: button))
        if (other.target != control.target) other.target,
    },
  );
  if (target == null || !context.mounted) return;
  final jack = current();
  final kept = PedalControl.of(
    jack,
    button: button,
  ).any((other) => other.target == control.target);
  if (!kept) return;
  onChanged(control.repointedIn(jack, target, button: button));
}

/// Asks for one more value for the expression pedal in [current].
Future<void> addExpressionValue(
  BuildContext context, {
  required ExternalJackSetup Function() current,
  required ValueChanged<ExternalJackSetup> onChanged,
}) async {
  final target = await pickExpressionValue(
    context,
    title: context.l10n.extAddValue,
    taken: {for (final m in current().expression.mappings) m.target},
  );
  if (target == null || !context.mounted) return;
  final jack = current();
  onChanged(
    jack.copyWith(
      expression: jack.expression.withMapping(
        ExpressionMapping(target: target),
      ),
    ),
  );
}

/// The pairs Pairs offers, LEFT then RIGHT.
const List<(ControlAction, ControlAction)> switchPairs = [
  (
    CommandAction(ControlCommand.nextBank),
    CommandAction(ControlCommand.tapTempo),
  ),
  (CommandAction(ControlCommand.undo), CommandAction(ControlCommand.redo)),
  (
    CommandAction(ControlCommand.recordPlay),
    CommandAction(ControlCommand.stop),
  ),
];

/// What a footswitch flow is showing.
enum _LearnStep { left, right, pairs, done }

/// Learn, Pairs and the "is set" summary in one sheet, sized for Pairs.
class SwitchLearnFlow extends StatefulWidget {
  /// Creates a [SwitchLearnFlow].
  const new({required this.jack, required this.setup, super.key});

  /// The jack being set up.
  final PedalCtrlJack jack;

  /// The jack's setup before Learn.
  final ExternalJackSetup setup;

  /// The sheet's one height: Pairs, its tallest step.
  static const double height = 640;

  /// How long a switch may stay down and still be momentary.
  static const Duration momentaryLimit = Duration(milliseconds: 900);

  @override
  State<SwitchLearnFlow> createState() => _SwitchLearnFlowState();
}

class _SwitchLearnFlowState extends State<SwitchLearnFlow> {
  late final ControlCubit _control;
  final Object _token = Object();
  _LearnStep _step = _LearnStep.left;
  late ExternalJackSetup _setup = widget.setup;
  final Map<PedalCtrlContact, bool> _closed = {};
  PedalCtrlContact? _left;
  bool? _leftFrom;
  ExternalSwitchHardware? _hardware;
  Timer? _latchTimer;

  /// Whether Learn started again after a switch on the ring was taken for
  /// a pedal's only one.
  bool _ringOnly = false;

  /// The switch index LEFT stands for.
  int _leftIndex = 0;

  @override
  void initState() {
    super.initState();
    _control = context.read<ControlCubit>()
      // Told first: a press while learning names a switch, and runs nothing.
      ..beginExternalCalibration(widget.jack, owner: _token);
    final pedal = context.read<PedalCubit>().state;
    for (final contact in PedalCtrlContact.values) {
      _closed[contact] = contactClosed(
        pedal,
        PedalCtrlInput(widget.jack, contact),
      );
    }
  }

  @override
  void dispose() {
    _latchTimer?.cancel();
    _control.endExternalCalibration(_token);
    super.dispose();
  }

  void _onPedal(BuildContext context, PedalState state) {
    for (final contact in PedalCtrlContact.values) {
      final input = PedalCtrlInput(widget.jack, contact);
      // An unplug, a dropped link or cleared readings are not a switch
      // opening, so the contact keeps the state it last reported.
      if (state.status != PedalLinkStatus.connected ||
          state.ctrl[input]?.kind != PedalCtrlKind.switchPedal) {
        continue;
      }
      final closed = contactClosed(state, input);
      if (_closed[contact] == closed) continue;
      _closed[contact] = closed;
      _changed(contact, closed: closed);
    }
  }

  void _changed(PedalCtrlContact contact, {required bool closed}) {
    switch (_step) {
      case _LearnStep.left:
        // A switch back where it was within a moment is momentary; one that
        // stays flipped is latching.
        _latchTimer?.cancel();
        _latchTimer = Timer(SwitchLearnFlow.momentaryLimit, () {
          if (mounted) _hardware ??= ExternalSwitchHardware.latching;
        });
        setState(() {
          _left = contact;
          _leftFrom = !closed;
          _hardware = null;
          _step = _LearnStep.right;
        });
      case _LearnStep.right when contact == _left:
        if (_hardware == null && closed == _leftFrom) {
          _latchTimer?.cancel();
          _hardware = ExternalSwitchHardware.momentary;
        }
      case _LearnStep.right:
        _latchTimer?.cancel();
        _hardware ??= ExternalSwitchHardware.latching;
        _learnt(dual: true);
      case _LearnStep.pairs || _LearnStep.done:
    }
  }

  void _learnt({required bool dual}) {
    _latchTimer?.cancel();
    // One switch is read on the tip. A switch found on the ring is one side
    // of a two-switch pedal, which on its own would never fire: Learn
    // starts again and says so.
    if (!dual && _left == PedalCtrlContact.ring) {
      _restart(ringOnly: true);
      return;
    }
    final hardware = _hardware ?? ExternalSwitchHardware.momentary;
    var setup = _setup.copyWith(
      type: dual ? ExternalJackType.dualSwitch : ExternalJackType.singleSwitch,
    );
    for (var i = 0; i < setup.type.switchCount; i++) {
      setup = setup.withSwitch(
        i,
        setup.switchAt(i)!.copyWith(hardware: hardware),
      );
    }
    setState(() {
      _setup = setup;
      _leftIndex = dual && _left == PedalCtrlContact.ring ? 1 : 0;
      _step = dual ? _LearnStep.pairs : _LearnStep.done;
    });
  }

  /// Learn from the start, with nothing learnt kept.
  void _restart({bool ringOnly = false}) {
    _latchTimer?.cancel();
    setState(() {
      _setup = widget.setup;
      _left = null;
      _leftFrom = null;
      _hardware = null;
      _leftIndex = 0;
      _ringOnly = ringOnly;
      _step = _LearnStep.left;
    });
  }

  void _pickPair((ControlAction, ControlAction)? pair) {
    if (pair != null) {
      var setup = _setup;
      for (final (side, action) in [(0, pair.$1), (1, pair.$2)]) {
        final index = side == 0 ? _leftIndex : 1 - _leftIndex;
        final current = setup.switchAt(index)!;
        setup = setup.withSwitch(
          index,
          withSwitchAction(
            current,
            current.hardware == ExternalSwitchHardware.latching
                ? SwitchGesture.change
                : SwitchGesture.press,
            action,
          ),
        );
      }
      _setup = setup;
    }
    setState(() => _step = _LearnStep.done);
  }

  Future<void> _pick(int index, String side, SwitchGesture gesture) async {
    final l10n = context.l10n;
    final next = await pickSwitchAction(
      context,
      title: l10n.extPickerTitle(
        externalJackName(l10n, widget.jack),
        side,
        switch (gesture) {
          SwitchGesture.press => l10n.pedalSetupPress,
          SwitchGesture.hold => l10n.pedalSetupHold,
          SwitchGesture.change => l10n.externalOnChange,
        },
      ),
      setup: _setup.switchAt(index)!,
      gesture: gesture,
    );
    if (next == null || !mounted) return;
    setState(() => _setup = _setup.withSwitch(index, next));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final jackName = externalJackName(l10n, widget.jack);
    final (title, subtitle) = switch (_step) {
      _LearnStep.left => (
        l10n.extLearnLeftTitle,
        _ringOnly ? l10n.extLearnRingOnly : l10n.extLearnLeftSub,
      ),
      _LearnStep.right => (l10n.extLearnRightTitle, l10n.extLearnRightSub),
      _LearnStep.pairs => (l10n.extPairsTitle, l10n.extPairsSub),
      _LearnStep.done => (l10n.extSetTitle(jackName), l10n.extSetSub),
    };
    return BlocListener<PedalCubit, PedalState>(
      listener: _onPedal,
      child: BoardSetupSheet(
        height: SwitchLearnFlow.height,
        step: _step,
        title: title,
        subtitle: subtitle,
        onCancel: () => Navigator.of(context).pop(),
        child: switch (_step) {
          _LearnStep.left || _LearnStep.right => _LearnStepView(
            right: _step == _LearnStep.right,
            onOneSwitch: () => _learnt(dual: false),
          ),
          _LearnStep.pairs => _PairsStepView(
            setup: _setup,
            leftIndex: _leftIndex,
            onPick: _pickPair,
          ),
          _LearnStep.done => _SwitchSetView(
            jack: widget.jack,
            setup: _setup,
            leftIndex: _leftIndex,
            onPick: _pick,
            onChange: _restart,
            onDone: () => Navigator.of(context).pop(_setup),
          ),
        },
      ),
    );
  }
}

class _LearnStepView extends StatelessWidget {
  const new({required this.right, required this.onOneSwitch});

  final bool right;
  final VoidCallback onOneSwitch;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const SizedBox(height: 28),
        SwitchPedalDrawing(
          scale: 620 / 380,
          looks: [
            if (right) SwitchLook.idle else SwitchLook.marked,
            if (right) SwitchLook.marked else SwitchLook.idle,
          ],
          labels: [
            if (right) '✓ ${l10n.extLeftTag}' else l10n.extLeftTag,
            l10n.extRightTag,
          ],
        ),
        const SizedBox(height: 40),
        // Learning a right switch is how a dual one tells itself apart; a
        // pedal that never answers has one.
        AnimatedOpacity(
          duration: const Duration(milliseconds: 160),
          opacity: right ? 1 : 0,
          child: BoardTappable(
            key: const Key('ext_learn_one_switch'),
            semanticLabel: l10n.extLearnOneSwitch,
            onTap: right ? onOneSwitch : null,
            builder: (context, pressed) => AnimatedOpacity(
              duration: boardPressEase(pressed),
              opacity: pressed ? 0.6 : 1,
              child: BoardText(
                l10n.extLearnOneSwitch,
                size: 24,
                color: context.pedalBoardPalette.faint,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _PairsStepView extends StatelessWidget {
  const new({
    required this.setup,
    required this.leftIndex,
    required this.onPick,
  });

  final ExternalJackSetup setup;
  final int leftIndex;
  final ValueChanged<(ControlAction, ControlAction)?> onPick;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final left = setup.switchAt(leftIndex)?.closureAction;
    final right = setup.switchAt(1 - leftIndex)?.closureAction;
    return Padding(
      padding: const EdgeInsets.only(top: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          for (final (index, pair) in switchPairs.indexed)
            _PairRow(
              key: Key('ext_pair_$index'),
              left: externalActionLabel(context, pair.$1),
              right: externalActionLabel(context, pair.$2),
              selected: pair.$1 == left && pair.$2 == right,
              onTap: () => onPick(pair),
            ),
          _PairRow(
            key: const Key('ext_pair_each'),
            left: l10n.extChooseEach,
            selected: false,
            onTap: () => onPick(null),
          ),
        ],
      ),
    );
  }
}

class _PairRow extends StatelessWidget {
  const new({
    required this.left,
    required this.selected,
    required this.onTap,
    this.right,
    super.key,
  });

  final String left;
  final String? right;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final ink = selected ? context.stagePalette.band : context.stagePalette.ink;
    final tag = selected
        ? context.stagePalette.band
        : context.pedalBoardPalette.faint;
    final right = this.right;
    return BoardTappable(
      semanticLabel: right == null ? left : '$left, $right',
      selected: selected,
      radius: 16,
      onTap: onTap,
      builder: (context, pressed) => AnimatedContainer(
        duration: boardPressEase(pressed),
        curve: Curves.easeOut,
        height: 96,
        padding: const EdgeInsets.symmetric(horizontal: 28),
        decoration: BoxDecoration(
          color: selected
              ? (pressed
                    ? context.stagePalette.buttonInk
                    : context.stagePalette.ink)
              : pressed
              ? context.stagePalette.buttonPressed
              : context.pedalBoardPalette.sheet,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected
                ? context.stagePalette.ink
                : context.pedalBoardPalette.sheetEdge,
            width: 2,
          ),
        ),
        child: right == null
            ? Align(
                alignment: Alignment.centerLeft,
                child: BoardText(left, size: 28, weight: FontWeight.w700),
              )
            : Row(
                spacing: 18,
                children: [
                  BoardCapsTag(l10n.extLeftTag, size: 18, color: tag),
                  SizedBox(
                    width: 330,
                    child: BoardText(
                      left,
                      size: 28,
                      weight: FontWeight.w700,
                      color: ink,
                    ),
                  ),
                  BoardCapsTag(l10n.extRightTag, size: 18, color: tag),
                  Expanded(
                    child: BoardText(
                      right,
                      size: 28,
                      weight: FontWeight.w700,
                      color: ink,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// The strip naming what was found, with Change.
class _FoundStrip extends StatelessWidget {
  const new({required this.text, required this.onChange});

  final String text;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) => Container(
    height: 80,
    padding: const EdgeInsets.fromLTRB(26, 0, 10, 0),
    decoration: BoxDecoration(
      color: context.pedalBoardPalette.found,
      borderRadius: BorderRadius.circular(16),
    ),
    child: Row(
      children: [
        Expanded(
          child: BoardText(text, size: 24, color: context.stagePalette.muted),
        ),
        BoardButton(
          key: const Key('ext_found_change'),
          label: context.l10n.extChangeType,
          height: 60,
          anchor: AlignmentDirectional.centerEnd,
          onTap: onChange,
        ),
      ],
    ),
  );
}

class _SwitchSetView extends StatelessWidget {
  const new({
    required this.jack,
    required this.setup,
    required this.leftIndex,
    required this.onPick,
    required this.onChange,
    required this.onDone,
  });

  final PedalCtrlJack jack;
  final ExternalJackSetup setup;
  final int leftIndex;
  final void Function(int index, String side, SwitchGesture gesture) onPick;
  final VoidCallback onChange;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final jackName = externalJackName(l10n, jack);
    final dual = setup.type == ExternalJackType.dualSwitch;
    final latching =
        setup.switchAt(0)?.hardware == ExternalSwitchHardware.latching;
    final rows = dual
        ? [(leftIndex, l10n.extLeftTag), (1 - leftIndex, l10n.extRightTag)]
        : [(0, l10n.extSwitch.toUpperCase())];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 28),
        for (final (index, side) in rows)
          SwitchActionRow(
            id: 'ext_set_$index',
            name: side,
            sheet: true,
            setup: setup.switchAt(index)!,
            onPick: (gesture) => onPick(index, side, gesture),
          ),
        const Spacer(),
        _FoundStrip(
          text: switch ((dual, latching)) {
            (true, false) => l10n.extFoundDualMomentary(jackName),
            (true, true) => l10n.extFoundDualLatching(jackName),
            (false, false) => l10n.extFoundSingleMomentary(jackName),
            (false, true) => l10n.extFoundSingleLatching(jackName),
          },
          onChange: onChange,
        ),
        const SizedBox(height: 28),
        Align(
          alignment: Alignment.centerRight,
          child: BoardButton(
            key: const Key('ext_set_done'),
            label: l10n.extDone,
            primary: true,
            anchor: AlignmentDirectional.centerEnd,
            onTap: onDone,
          ),
        ),
      ],
    );
  }
}

/// What the travel flow is showing.
enum _TravelStep { rock, done }

/// Rock, then the "is set" summary of the pedal's values, in one sheet.
///
/// The travel is read with the usual wiring: the lowest reading is the heel
/// and the highest the toe, wherever the pedal was parked. It is taken once
/// the pedal rests at the highest, so putting the heel down first never
/// finishes it. A pedal wired the other way round is taught the same travel;
/// its values are turned round with their own heel and toe ends.
class TravelFlow extends StatefulWidget {
  /// Creates a [TravelFlow].
  const new({required this.jack, required this.setup, super.key});

  /// The jack the pedal is on.
  final PedalCtrlJack jack;

  /// The jack's setup before.
  final ExternalJackSetup setup;

  /// The sheet's one height: the set step with two values and the row that
  /// adds another. More values scroll.
  static const double height = 716;

  /// How long the pedal rests at the toe before the travel is taken.
  static const Duration rest = Duration(milliseconds: 700);

  @override
  State<TravelFlow> createState() => _TravelFlowState();
}

class _TravelFlowState extends State<TravelFlow> {
  late final ControlCubit _control;
  final Object _token = Object();
  _TravelStep _step = _TravelStep.rock;
  late ExternalJackSetup _setup = widget.setup;
  int? _min;
  int? _max;
  int? _raw;
  bool _got = false;
  Timer? _rest;
  Timer? _leave;

  /// The reading the rest timer started at.
  int? _restFrom;

  /// How far a reading moves before it counts as the pedal moving: a pot
  /// at rest wanders by a step or two.
  static const int _deadband = 2;

  @override
  void initState() {
    super.initState();
    _control = context.read<ControlCubit>()
      // A pedal being taught its travel moves nothing.
      ..beginExternalCalibration(widget.jack, owner: _token);
    _read(context.read<PedalCubit>().state);
  }

  @override
  void dispose() {
    _rest?.cancel();
    _leave?.cancel();
    _control.endExternalCalibration(_token);
    super.dispose();
  }

  void _read(PedalState state) {
    if (_got) return;
    final raw = expressionReading(state, widget.jack);
    _raw = raw;
    if (raw == null) return;
    _min = _min == null || raw < _min! ? raw : _min;
    _max = _max == null || raw > _max! ? raw : _max;
    final from = _restFrom;
    if (from != null && (raw - from).abs() <= _deadband) return;
    _restFrom = raw;
    _rest?.cancel();
    _rest = Timer(TravelFlow.rest, _rested);
  }

  /// Rock from the start, with nothing taught kept.
  void _restart() {
    _rest?.cancel();
    _leave?.cancel();
    setState(() {
      _step = _TravelStep.rock;
      _setup = widget.setup;
      _got = false;
      _min = null;
      _max = null;
      _restFrom = null;
    });
    _read(context.read<PedalCubit>().state);
  }

  /// The pedal has rested: the travel is taken if it stopped at the toe,
  /// within a tenth of the highest reading.
  void _rested() {
    final (min, max, raw) = (_min, _max, _raw);
    if (!mounted || min == null || max == null || raw == null) return;
    if (max - min < ExpressionCalibration.minimumSpan) return;
    if (max - raw > (max - min) * 0.1) return;
    final travel = ExpressionCalibration(heel: min, toe: max);
    setState(() {
      _got = true;
      _setup = _setup.copyWith(
        expression: _setup.expression.copyWith(calibration: travel),
      );
    });
    // The jack stays quiet until the sheet closes (dispose): its actions
    // run on the taught travel only once it is saved.
    _leave = Timer(const Duration(milliseconds: 600), () {
      if (mounted) setState(() => _step = _TravelStep.done);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final jackName = externalJackName(l10n, widget.jack);
    return BlocListener<PedalCubit, PedalState>(
      listener: (context, state) => setState(() => _read(state)),
      child: BoardSetupSheet(
        height: TravelFlow.height,
        step: _step,
        title: switch (_step) {
          _TravelStep.rock => l10n.extRockTitle,
          _TravelStep.done => l10n.extSetTitle(jackName),
        },
        subtitle: switch (_step) {
          _TravelStep.rock => l10n.extRockSub,
          _TravelStep.done => l10n.extSetSub,
        },
        onCancel: () => Navigator.of(context).pop(),
        child: switch (_step) {
          _TravelStep.rock => _RockStepView(
            jackName: jackName,
            raw: _raw,
            min: _min,
            travel: _got ? _setup.expression.calibration : null,
          ),
          _TravelStep.done => _ExpressionSetView(
            jack: widget.jack,
            setup: _setup,
            onEdit: (mapping) => editExpressionValue(
              context,
              current: () => _setup,
              mapping: mapping,
              onChanged: (next) => setState(() => _setup = next),
            ),
            onAdd: () => addExpressionValue(
              context,
              current: () => _setup,
              onChanged: (next) => setState(() => _setup = next),
            ),
            onChange: _restart,
            onDone: () => Navigator.of(context).pop(_setup),
          ),
        },
      ),
    );
  }
}

class _RockStepView extends StatelessWidget {
  const new({
    required this.jackName,
    required this.raw,
    required this.min,
    required this.travel,
  });

  final String jackName;
  final int? raw;

  /// The lowest reading so far: the heel.
  final int? min;

  /// The travel once it is taken.
  final ExpressionCalibration? travel;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (raw, min, travel) = (this.raw, this.min, this.travel);
    final got = travel != null;
    // Where the pedal is, heel to toe: within the jack's whole range until
    // its own travel is known.
    final position = raw == null ? null : travel?.positionOf(raw) ?? raw / 255;
    // How far it has come up from the heel. On its way down there it is at
    // its lowest, and still has the heel to reach.
    final risen = raw == null || min == null ? 0 : raw - min;
    final status = switch ((raw, risen)) {
      _ when got => l10n.extRockDone,
      (null, _) => l10n.extRockNoPedal(jackName),
      (_, < ExpressionCalibration.minimumSpan) => l10n.extRockStart,
      _ => l10n.extRockKeepGoing,
    };
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const SizedBox(height: 28),
        ExpressionPedalDrawing(width: 640, position: position),
        // The bar's marker stands 12 above and below it.
        const SizedBox(height: 28),
        SizedBox(
          width: 760,
          height: 72,
          child: CustomPaint(
            key: const Key('ext_rock_bar'),
            painter: _TravelBarPainter(
              position: position,
              pedalBoardPalette: context.pedalBoardPalette,
              stagePalette: context.stagePalette,
            ),
          ),
        ),
        SizedBox(
          width: 760,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              BoardCapsTag(l10n.extHeelTag, size: 20),
              BoardCapsTag(l10n.extToeTag, size: 20),
            ],
          ),
        ),
        const SizedBox(height: 40),
        BoardSwap(
          alignment: Alignment.center,
          child: BoardText(
            status,
            key: ValueKey(status),
            size: 26,
            color: got ? context.stagePalette.ink : context.stagePalette.muted,
          ),
        ),
      ],
    );
  }
}

class _TravelBarPainter extends CustomPainter {
  const new({
    required this.position,
    required this.pedalBoardPalette,
    required this.stagePalette,
  });

  final PedalBoardPalette pedalBoardPalette;

  final StagePalette stagePalette;

  final double? position;

  @override
  void paint(Canvas canvas, Size size) {
    const radius = Radius.circular(12);
    final top = (size.height - 48) / 2;
    canvas.drawRRect(
      RRect.fromLTRBR(0, top, size.width, top + 48, radius),
      Paint()..color = pedalBoardPalette.found,
    );
    final position = this.position;
    if (position == null) return;
    final x = position.clamp(0.0, 1.0) * size.width;
    canvas
      ..drawRRect(
        RRect.fromLTRBR(0, top, x, top + 48, radius),
        Paint()..color = stagePalette.edgePressed,
      )
      ..drawRRect(
        RRect.fromLTRBR(x - 3, 0, x + 3, size.height, const Radius.circular(3)),
        Paint()..color = stagePalette.ink,
      );
  }

  @override
  bool shouldRepaint(_TravelBarPainter oldDelegate) =>
      oldDelegate.position != position ||
      oldDelegate.pedalBoardPalette != pedalBoardPalette ||
      oldDelegate.stagePalette != stagePalette;
}

class _ExpressionSetView extends StatelessWidget {
  const new({
    required this.jack,
    required this.setup,
    required this.onEdit,
    required this.onAdd,
    required this.onChange,
    required this.onDone,
  });

  final PedalCtrlJack jack;
  final ExternalJackSetup setup;
  final ValueChanged<ExpressionMapping> onEdit;
  final VoidCallback onAdd;
  final VoidCallback onChange;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mappings = setup.expression.mappings;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 28),
        Expanded(
          child: SheetScrollFade(
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                for (final mapping in mappings)
                  _ExpressionSetRow(
                    key: Key(
                      'ext_set_value_${mapping.target.canonicalString()}',
                    ),
                    mapping: mapping,
                    onTap: () => onEdit(mapping),
                  ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: BoardTappable(
                    key: const Key('ext_set_add_value'),
                    semanticLabel: l10n.extAddAnother,
                    onTap: onAdd,
                    builder: (context, pressed) => AnimatedOpacity(
                      duration: boardPressEase(pressed),
                      opacity: pressed ? 0.6 : 1,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 29),
                        child: BoardText(
                          l10n.extAddAnother,
                          size: 26,
                          weight: FontWeight.w700,
                          color: context.stagePalette.soft,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 28),
        _FoundStrip(
          text: l10n.extFoundExpression(externalJackName(l10n, jack)),
          onChange: onChange,
        ),
        const SizedBox(height: 28),
        Align(
          alignment: Alignment.centerRight,
          child: BoardButton(
            key: const Key('ext_set_done'),
            label: l10n.extDone,
            primary: true,
            anchor: AlignmentDirectional.centerEnd,
            onTap: onDone,
          ),
        ),
      ],
    );
  }
}

class _ExpressionSetRow extends StatelessWidget {
  const new({required this.mapping, required this.onTap, super.key});

  final ExpressionMapping mapping;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final labels = PedalControlLabels.watch(context, PedalSweep(mapping));
    final target = mapping.target;
    final fadeUnit = watchFadeUnit(context);
    return BoardTappable(
      semanticLabel: labels.full,
      onTap: onTap,
      builder: (context, pressed) => AnimatedContainer(
        duration: boardPressEase(pressed),
        curve: Curves.easeOut,
        height: 104,
        decoration: BoxDecoration(
          color: pressed
              ? context.stagePalette.buttonPressed
              : context.stagePalette.buttonPressed.withValues(alpha: 0),
          border: Border(
            bottom: BorderSide(
              color: context.pedalBoardPalette.sheetRule,
              width: 2,
            ),
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 16,
              height: 16,
              decoration: BoxDecoration(
                color: expressionValueColor(context.pedalBoardPalette, target),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 22),
            Expanded(
              child: BoardText(labels.full, size: 30, weight: FontWeight.w700),
            ),
            BoardCapsTag(l10n.extHeelTag, size: 20),
            const SizedBox(width: 22),
            _SetValue(
              controlValueReadout(
                l10n,
                target,
                mapping.heel,
                fadeUnit: fadeUnit,
              ),
            ),
            const SizedBox(width: 22),
            BoardCapsTag(l10n.extToeTag, size: 20),
            const SizedBox(width: 22),
            _SetValue(
              controlValueReadout(
                l10n,
                target,
                mapping.toe,
                fadeUnit: fadeUnit,
              ),
            ),
            const SizedBox(width: 22),
            BoardGlyphView(
              glyph: BoardGlyph.chevron,
              color: context.stagePalette.muted,
              size: 26,
            ),
          ],
        ),
      ),
    );
  }
}

/// A heel or toe value on [_ExpressionSetRow], in a column as wide on every
/// row, so HEEL and TOE stand under each other.
class _SetValue extends StatelessWidget {
  const new(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minWidth: 150),
    child: BoardText(
      text,
      size: 30,
      weight: FontWeight.w700,
      align: TextAlign.end,
      tabular: true,
    ),
  );
}
