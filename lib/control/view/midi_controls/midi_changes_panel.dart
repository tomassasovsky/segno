import 'package:controller_repository/controller_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/midi_mapping_draft.dart';
import 'package:segno/control/view/midi_controls/midi_destination.dart';
import 'package:segno/control/view/midi_controls/midi_incoming_panel.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/fade_time_label.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// "Changes" (the ExternalMidiLearn board): each thing the control changes
/// with its range, then Sweep or Switch. A switch says under it whether it
/// is momentary or toggles, and the last row adds another value.
class MidiChangesPanel extends StatelessWidget {
  /// Creates a [MidiChangesPanel].
  const new({
    required this.destinations,
    required this.draft,
    required this.position,
    required this.onOpen,
    required this.onChooseAnother,
    required this.onAdd,
    required this.onBehavior,
    super.key,
  });

  /// Everything the mapping drives, in the order it was added.
  final List<MidiDestination> destinations;

  /// The edit in progress.
  final MidiMappingDraft draft;

  /// Where the learned control is now, `0..1`, or `null` before it moved.
  final double? position;

  /// Opens one of [destinations].
  final ValueChanged<String> onOpen;

  /// Chooses something else for one of [destinations] whose effect was
  /// removed.
  final ValueChanged<String> onChooseAnother;

  /// Starts choosing something to drive.
  final VoidCallback onAdd;

  /// Chooses how the control behaves.
  final ValueChanged<MidiBehavior> onBehavior;

  /// How far along its range the control has a value: where a knob is, or
  /// the end a momentary button is at. A toggle's state is not in its
  /// message.
  double? get _along => switch (draft.behavior) {
    MidiBehavior.continuous => position,
    MidiBehavior.momentary => switch (position) {
      null => null,
      final position => position > 0 ? 1 : 0,
    },
    MidiBehavior.toggle || MidiBehavior.trigger => null,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final captions = midiRangeCaptions(
      l10n,
      draft.behavior,
      program: draft.isProgram,
    );
    return SetupBlock(
      key: const Key('midi_changes'),
      title: l10n.midiChanges,
      gap: 16,
      children: [
        if (destinations.isEmpty)
          Text(
            l10n.midiControlsEmpty,
            key: const Key('midi_controls_empty'),
            style: SetupText.rowValue(context),
          )
        else
          Flexible(
            child: ClipRect(
              clipper: const _MarkerClip(),
              child: SingleChildScrollView(
                clipBehavior: Clip.none,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (i, destination) in destinations.indexed) ...[
                      if (i > 0) ...[
                        const SizedBox(height: 16),
                        ColoredBox(
                          color: context.setupPalette.rule,
                          child: const SizedBox(height: 2),
                        ),
                      ],
                      _DestinationRow(
                        destination: destination,
                        onTap: () => onOpen(destination.control.key),
                        onChooseAnother: () =>
                            onChooseAnother(destination.control.key),
                      ),
                      if (destination.control case final MidiParameterControl c)
                        Padding(
                          padding: const EdgeInsets.only(top: 16),
                          child: _RangeRow(
                            destination: destination,
                            low: c.low,
                            high: c.high,
                            captions: captions,
                            along: _along,
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        SetupChoice<bool>(
          values: const [true, false],
          selected: draft.behavior == MidiBehavior.continuous,
          label: (sweep) => sweep ? l10n.midiSweep : l10n.midiSwitch,
          keyOf: (sweep) => Key('midi_knob_$sweep'),
          minHeight: 72,
          // Only a plain CC can be either; the rest are what they send.
          onChanged: draft.offersKnobOrButton
              ? (sweep) {
                  if (sweep != (draft.behavior == MidiBehavior.continuous)) {
                    onBehavior(
                      sweep ? MidiBehavior.continuous : MidiBehavior.momentary,
                    );
                  }
                }
              : null,
        ),
        if (draft.offersButtonBehavior)
          SetupChoice<MidiBehavior>(
            values: const [MidiBehavior.momentary, MidiBehavior.toggle],
            selected: draft.behavior,
            label: (behavior) => behavior == MidiBehavior.momentary
                ? l10n.midiMomentary
                : l10n.midiToggle,
            keyOf: (behavior) => Key('midi_behavior_${behavior.name}'),
            minHeight: 72,
            onChanged: onBehavior,
          ),
        _AddRow(
          label: destinations.isEmpty
              ? l10n.midiAddValue
              : l10n.midiAddAnotherValue,
          onTap: onAdd,
        ),
      ],
    );
  }
}

/// Clips the scrolled list, leaving room for the last range's marker and its
/// glow, which stand out of the line.
class _MarkerClip extends CustomClipper<Rect> {
  const new();

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(-12, 0, size.width + 12, size.height + 12);

  @override
  bool shouldReclip(_MarkerClip oldClipper) => false;
}

/// The colour of a destination's dot and range: a mix value's blue, an
/// effect's violet, white for an action.
Color _colorOf(SetupPalette setupPalette, MidiDestination destination) =>
    destination.control is MidiActionControl
    ? setupPalette.ink
    : destination.activation || destination.target is FxParamTarget
    ? setupPalette.fxValue
    : setupPalette.mixValue;

class _DestinationRow extends StatelessWidget {
  const new({
    required this.destination,
    required this.onTap,
    required this.onChooseAnother,
  });

  final MidiDestination destination;
  final VoidCallback onTap;
  final VoidCallback onChooseAnother;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final control = destination.control;
    final available = destination.available;
    final label = destination.label;
    final edge = switch (control) {
      MidiActionControl(:final trigger) =>
        trigger == MidiEdge.press ? l10n.midiPressed : l10n.midiReleased,
      MidiParameterControl() => null,
    };
    final warning =
        destination.conflict ??
        (destination.effectRemoved
            ? l10n.bindingEffectRemoved
            : available || label == l10n.midiMissingControl
            ? null
            : l10n.midiMissingControl);
    final sub = warning ?? destination.disabledReason;
    return Row(
      children: [
        Expanded(
          child: Semantics(
            button: true,
            label: [label, ?edge, ?sub].join(', '),
            excludeSemantics: true,
            child: SetupFocusable(
              key: Key('midi_control_${control.key}'),
              ringGap: SetupFocusable.rowGap,
              onActivate: onTap,
              child: ConstrainedBox(
                // Taller around the button, so it stays clear of the rule.
                constraints: BoxConstraints(
                  minHeight: destination.effectRemoved ? 92 : 76,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: available
                            ? _colorOf(context.setupPalette, destination)
                            : context.setupPalette.knobOff,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            label,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: available
                                ? SetupText.rowLabel(context)
                                : SetupText.rowLabel(
                                    context,
                                  ).copyWith(color: context.setupPalette.muted),
                          ),
                          if (sub != null) ...[
                            const SizedBox(height: 3),
                            Text(
                              sub,
                              style: SetupText.rowSub(context).copyWith(
                                color: warning == null
                                    ? null
                                    : context.setupPalette.amber,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (edge != null) ...[
                      const SizedBox(width: 14),
                      Text(
                        edge,
                        maxLines: 1,
                        style: SetupText.rowValue(context),
                      ),
                    ],
                    if (!destination.effectRemoved) ...[
                      const SizedBox(width: 14),
                      SetupGlyphIcon(
                        SetupGlyph.chevron,
                        size: 26,
                        stroke: 2.6,
                        color: context.setupPalette.dim,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
        if (destination.effectRemoved) ...[
          const SizedBox(width: 18),
          SetupButton(
            key: Key('midi_control_choose_${control.key}'),
            label: l10n.bindingChooseAnother,
            onTap: onChooseAnother,
          ),
          // The row's own way in, past the button.
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTap: onTap,
            child: SizedBox(
              height: 92,
              child: Padding(
                padding: const EdgeInsets.only(left: 14),
                child: Center(
                  child: SetupGlyphIcon(
                    SetupGlyph.chevron,
                    size: 26,
                    stroke: 2.6,
                    color: context.setupPalette.dim,
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// A destination's range: its low end, the bar over the whole travel with
/// the range lit and where the control has it now, and its high end.
class _RangeRow extends StatelessWidget {
  const new({
    required this.destination,
    required this.low,
    required this.high,
    required this.captions,
    required this.along,
  });

  final MidiDestination destination;
  final double low;
  final double high;
  final ({String? low, String high}) captions;
  final double? along;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final top = destination.top;
    final fadeUnit = watchFadeUnit(context);
    final from = captions.low == null ? 0.0 : low / top;
    final to = high / top;
    final along = this.along;
    final color = destination.available
        ? _colorOf(context.setupPalette, destination)
        : context.setupPalette.knobOff;
    return Row(
      children: [
        if (captions.low case final caption?) ...[
          _End(
            caption: caption,
            value: destination.readout(l10n, low, fadeUnit: fadeUnit),
          ),
          const SizedBox(width: 16),
        ],
        Expanded(
          child: along == null
              ? CustomPaint(
                  size: const Size.fromHeight(20),
                  painter: _RangePainter(
                    from: from,
                    to: to,
                    color: color,
                    setupPalette: context.setupPalette,
                  ),
                )
              : MidiEasedPosition(
                  position: from + (to - from) * along,
                  builder: (context, now) => CustomPaint(
                    size: const Size.fromHeight(20),
                    painter: _RangePainter(
                      from: from,
                      to: to,
                      now: now,
                      color: color,
                      setupPalette: context.setupPalette,
                    ),
                  ),
                ),
        ),
        const SizedBox(width: 16),
        _End(
          caption: captions.high,
          value: destination.readout(l10n, high, fadeUnit: fadeUnit),
        ),
      ],
    );
  }
}

/// One end of a range in words: "LO 0%".
class _End extends StatelessWidget {
  const new({required this.caption, required this.value});

  final String caption;
  final String value;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 300),
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        '${caption.toUpperCase()} $value',
        maxLines: 1,
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w700,
          color: context.setupPalette.caption,
          height: 1.2,
        ),
      ),
    ),
  );
}

class _RangePainter extends CustomPainter {
  const new({
    required this.from,
    required this.to,
    required this.color,
    required this.setupPalette,
    this.now,
  });

  final SetupPalette setupPalette;

  final double from;
  final double to;
  final double? now;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final mid = size.height / 2;
    RRect bar(double a, double b) => RRect.fromLTRBR(
      size.width * (a < b ? a : b).clamp(0.0, 1.0),
      mid - 6,
      size.width * (a < b ? b : a).clamp(0.0, 1.0),
      mid + 6,
      const Radius.circular(6),
    );
    canvas
      ..drawRRect(bar(0, 1), Paint()..color = setupPalette.artFaint)
      ..drawRRect(
        bar(from, to),
        Paint()..color = color.withValues(alpha: 0.45),
      );
    if (now case final now?) {
      final mark = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(size.width * now, mid),
          width: 6,
          height: 28,
        ),
        const Radius.circular(3),
      );
      canvas
        ..drawRRect(
          mark,
          Paint()
            ..color = color
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
        )
        ..drawRRect(mark, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_RangePainter oldDelegate) =>
      oldDelegate.from != from ||
      oldDelegate.to != to ||
      oldDelegate.now != now ||
      oldDelegate.color != color ||
      oldDelegate.setupPalette != setupPalette;
}

/// "+ Add another value", as the ExternalExprSet board writes it.
class _AddRow extends StatelessWidget {
  const new({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    excludeSemantics: true,
    child: SetupFocusable(
      key: const Key('midi_add_control'),
      ringGap: SetupFocusable.rowGap,
      onActivate: onTap,
      child: Container(
        height: 64,
        alignment: Alignment.centerLeft,
        child: Text(
          label,
          maxLines: 1,
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w700,
            color: context.setupPalette.buttonText,
            height: 1.2,
          ),
        ),
      ),
    ),
  );
}
