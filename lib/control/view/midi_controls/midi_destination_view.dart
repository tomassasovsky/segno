import 'package:controller_repository/controller_repository.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/view/control_value_readout.dart';
import 'package:segno/control/view/midi_controls/midi_destination.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/record_start.dart';
import 'package:segno/looper/view/fade_time_label.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/looper/view/tempo_labels.dart' show countInLabels;
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// One thing the mapping changes, opened from its row: what it is, with the
/// way to change or repair it, and the two ends of its range, or the edge an
/// action runs on. Everything here edits the draft; only Save keeps it.
class MidiDestinationView extends StatelessWidget {
  /// Creates a [MidiDestinationView].
  const new({
    required this.destination,
    required this.behavior,
    required this.program,
    required this.onChange,
    required this.onRemove,
    required this.onRange,
    required this.onTrigger,
    super.key,
  });

  /// The destination.
  final MidiDestination destination;

  /// How the mapping behaves, which names the ends of the range.
  final MidiBehavior behavior;

  /// Whether the control is a Program Change, which has no release.
  final bool program;

  /// Points it at something else.
  final VoidCallback onChange;

  /// Stops the mapping changing it.
  final VoidCallback onRemove;

  /// Moves one end of the range.
  final void Function({double? low, double? high}) onRange;

  /// Chooses when an action runs.
  final ValueChanged<MidiEdge> onTrigger;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final control = destination.control;
    final key = control.key;
    final conflict = destination.conflict;
    final reason = destination.disabledReason;
    final captions = midiRangeCaptions(l10n, behavior, program: program);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SetupBlock(
            title: l10n.midiWhatItChanges,
            headRight: SetupButton(
              key: Key('midi_control_remove_$key'),
              label: l10n.midiDelete,
              onTap: onRemove,
            ),
            children: [
              SetupLinkRow(
                key: Key('midi_control_change_$key'),
                label: destination.label,
                sub: destination.effectRemoved
                    ? l10n.bindingEffectRemoved
                    : null,
                value: destination.effectRemoved
                    ? l10n.bindingChooseAnother
                    : destination.available
                    ? l10n.expressionChangeControl
                    : l10n.midiRepairControl,
                last: true,
                onTap: onChange,
              ),
              if (reason != null)
                Text(
                  reason,
                  key: Key('midi_control_disabled_$key'),
                  style: SetupText.help(context),
                ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: SetupBlock(
            title: control is MidiActionControl
                ? l10n.midiWhen
                : l10n.midiRangeTitle,
            gap: 18,
            children: [
              switch (control) {
                MidiActionControl(:final trigger) => SetupChoice<MidiEdge>(
                  values: [MidiEdge.press, if (!program) MidiEdge.release],
                  selected: trigger,
                  label: (edge) => edge == MidiEdge.press
                      ? l10n.midiPressed
                      : l10n.midiReleased,
                  keyOf: (edge) => Key('midi_trigger_${key}_${edge.name}'),
                  minHeight: 72,
                  onChanged: onTrigger,
                ),
                MidiParameterControl(:final low, :final high) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (captions.low case final caption?) ...[
                      _Endpoint(
                        destination: destination,
                        end: 'low',
                        caption: caption,
                        value: low,
                        resetTo: 0,
                        onChanged: (value) => onRange(low: value),
                      ),
                      const SizedBox(height: 28),
                    ],
                    _Endpoint(
                      destination: destination,
                      end: 'high',
                      caption: captions.high,
                      value: high,
                      resetTo: destination.top,
                      onChanged: (value) => onRange(high: value),
                    ),
                  ],
                ),
              },
              if (conflict != null)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    conflict,
                    key: Key('midi_control_conflict_$key'),
                    style: SetupText.help(context)
                        .copyWith(color: context.setupPalette.amber),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// One end of the range: its caption over a slider, or over the choices of a
/// value that has names instead of a travel.
class _Endpoint extends StatelessWidget {
  const new({
    required this.destination,
    required this.end,
    required this.caption,
    required this.value,
    required this.resetTo,
    required this.onChanged,
  });

  final MidiDestination destination;

  /// `low` or `high`, for the keys.
  final String end;
  final String caption;
  final double value;

  /// Where a double tap puts it.
  final double resetTo;
  final ValueChanged<double> onChanged;

  /// The named values, as key fragment, words and position, or `null` for a
  /// value with a travel.
  List<(String, String, double)>? _choices(AppLocalizations l10n) =>
      switch (destination.target) {
        ClickModeValueTarget() => [
          for (final mode in ClickModeValueTarget.choices)
            (
              mode.name,
              clickModeReadout(l10n, mode),
              const ClickModeValueTarget().fromDomain(mode),
            ),
        ],
        final CountInValueTarget target => [
          for (final bars in kCountInBarOptions)
            ('$bars', countInLabels(l10n)[bars]!, target.fromDomain(bars)),
        ],
        OneShotValueTarget() => [
          ('loop', l10n.loopPlaybackLoop, 0),
          ('once', l10n.loopPlaybackOnce, 1),
        ],
        _ when destination.activation => [
          ('false', l10n.externalConditionOff, 0),
          ('true', l10n.externalConditionOn, 1),
        ],
        _ => null,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final key = destination.control.key;
    final target = destination.target;
    final enabled = destination.available && destination.disabledReason == null;
    final choices = _choices(l10n);
    final fadeUnit = watchFadeUnit(context);
    final readout = destination.readout(l10n, value, fadeUnit: fadeUnit);
    return Column(
      key: Key('midi_range_${end}_$key'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text(caption, style: SetupText.rowValue(context))),
            if (choices == null)
              Text(
                readout,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  color: context.setupPalette.ink,
                  height: 1.2,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        if (choices != null)
          _NamedEndpoint(
            keyPrefix: 'midi_${end}_$key',
            choices: choices,
            value: value,
            onChanged: enabled ? onChanged : null,
          )
        else
          LayoutBuilder(
            builder: (context, box) => LoopSlider(
              tone: LoopSliderTone.board,
              value: value,
              width: box.maxWidth,
              semanticLabel: '${destination.label} $caption',
              semanticValueBuilder: (value) =>
                  destination.readout(l10n, value, fadeUnit: fadeUnit),
              enabled: enabled,
              max: destination.top,
              keyboardStep: switch (target) {
                RecordLengthValueTarget() => 1 / 64,
                RecordTimingValueTarget() => 1 / 6,
                _ => 0.01,
              },
              // A length or a timing only has whole steps.
              onChanged: (value) => onChanged(switch (target) {
                final RecordLengthValueTarget target => target.fromDomain(
                  target.toDomain(value),
                ),
                final RecordTimingValueTarget target => target.fromDomain(
                  target.toDomain(value),
                ),
                _ => value,
              }),
              onDoubleTap: () => onChanged(resetTo),
              onEditCancel: onChanged,
            ),
          ),
      ],
    );
  }
}

/// A range end with named values, as option tiles. The stored position is
/// untouched until a choice is made, and Escape right after one puts it back,
/// including an older position between two names.
class _NamedEndpoint extends StatefulWidget {
  const new({
    required this.keyPrefix,
    required this.choices,
    required this.value,
    required this.onChanged,
  });

  final String keyPrefix;
  final List<(String, String, double)> choices;
  final double value;

  /// Writes the draft; `null` while the target cannot be edited.
  final ValueChanged<double>? onChanged;

  @override
  State<_NamedEndpoint> createState() => _NamedEndpointState();
}

class _NamedEndpointState extends State<_NamedEndpoint> {
  final FocusNode _focus = FocusNode(skipTraversal: true);

  /// What it was before the choice Escape would undo.
  double? _opening;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _choose(double value) {
    _opening ??= widget.value;
    if (!_focus.hasFocus) _focus.requestFocus();
    widget.onChanged?.call(value);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final opening = _opening;
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        opening == null) {
      return KeyEventResult.ignored;
    }
    _opening = null;
    widget.onChanged?.call(opening);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final choices = widget.choices;
    final selected = (widget.value.clamp(0.0, 1.0) * (choices.length - 1))
        .round();
    return Focus(
      focusNode: _focus,
      onFocusChange: (focused) {
        if (!focused) _opening = null;
      },
      onKeyEvent: _onKey,
      // Two to a row, so the longest name clears its tick.
      child: Column(
        spacing: 10,
        children: [
          for (var row = 0; row < choices.length; row += 2)
            SetupChoice<int>(
              values: [row, row + 1],
              selected: selected,
              label: (i) => choices[i].$2,
              keyOf: (i) => Key('${widget.keyPrefix}_${choices[i].$1}'),
              minHeight: 72,
              onChanged: widget.onChanged == null
                  ? null
                  : (i) => _choose(choices[i].$3),
            ),
        ],
      ),
    );
  }
}
