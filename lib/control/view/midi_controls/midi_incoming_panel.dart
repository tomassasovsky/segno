import 'package:controller_repository/controller_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/binding/midi_edit.dart';
import 'package:segno/control/binding/midi_labels.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/tempo_labels.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// "Coming in" (the ExternalMidiLearn board): the last messages the
/// controller sent, newest first, each older one fainter, and the MIDI clock
/// under them while the tempo follows one. The block keeps its height
/// whatever it lists.
class MidiIncomingPanel extends StatelessWidget {
  /// Creates a [MidiIncomingPanel].
  const new({required this.messages, required this.clockBpm, super.key});

  /// What came in, newest first.
  final List<MidiControlEvent> messages;

  /// The tempo of the clock the looper follows, or `null` without one.
  final double? clockBpm;

  static const double _rowHeight = 47;
  static const List<double> _strength = [1, 0.78, 0.56, 0.34];

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final clockBpm = this.clockBpm;
    final shown = messages
        .take(MidiEdit.incomingLimit - (clockBpm == null ? 0 : 1))
        .toList();
    return SetupBlock(
      key: const Key('midi_incoming'),
      title: l10n.midiComingIn,
      gap: 10,
      children: [
        SizedBox(
          height: _rowHeight * MidiEdit.incomingLimit,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (shown.isEmpty)
                _IncomingRow(
                  strength: 1,
                  child: Text(
                    l10n.midiComingInEmpty,
                    key: const Key('midi_incoming_empty'),
                    style: SetupText.rowValue(context),
                  ),
                ),
              for (final (i, message) in shown.indexed)
                _IncomingRow(
                  strength: _strength[i],
                  child: _Message(message: message),
                ),
              if (clockBpm != null)
                _IncomingRow(
                  strength: _strength.last,
                  child: Row(
                    children: [
                      _Name(l10n.midiComingInClock),
                      const SizedBox(width: 16 + 60 + 16),
                      Expanded(
                        child: Text(
                          l10n.midiComingInTempo(tempoFigure(clockBpm)),
                          key: const Key('midi_incoming_clock'),
                          style: TextStyle(
                            fontSize: 20,
                            color: context.setupPalette.caption,
                            height: 1.2,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// One line of the list over its 1 px rule, at [strength].
class _IncomingRow extends StatelessWidget {
  const new({required this.strength, required this.child});

  final double strength;
  final Widget child;

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: strength,
    child: Container(
      height: MidiIncomingPanel._rowHeight,
      alignment: Alignment.centerLeft,
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: context.setupPalette.rule)),
      ),
      child: child,
    ),
  );
}

/// The message's name in its 90 px column, shrunk when it is longer.
class _Name extends StatelessWidget {
  const new(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 90,
    child: FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Text(text, maxLines: 1, style: _figures(context)),
    ),
  );
}

TextStyle _figures(BuildContext context) => TextStyle(
  fontSize: 22,
  fontWeight: FontWeight.w700,
  color: context.setupPalette.ink,
  height: 1.2,
  fontFeatures: const [FontFeature.tabularFigures()],
);

class _Message extends StatelessWidget {
  const new({required this.message});

  final MidiControlEvent message;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final source = message.source;
    // A Program Change carries no value.
    final program = source.kind == ControllerSourceKind.midiProgram;
    return Row(
      children: [
        _Name(midiIncomingLabel(l10n, source)),
        const SizedBox(width: 16),
        SizedBox(
          width: 60,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              l10n.midiComingInChannel((source.channel ?? 0) + 1),
              style: TextStyle(
                fontSize: 20,
                color: context.setupPalette.muted,
                height: 1.2,
              ),
            ),
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: program
              ? const SizedBox.shrink()
              : _Bar(level: message.value / message.maximum),
        ),
        const SizedBox(width: 16),
        SizedBox(
          width: 50,
          child: program
              ? null
              : Text(
                  '${message.value}',
                  textAlign: TextAlign.right,
                  maxLines: 1,
                  style: _figures(context),
                ),
        ),
      ],
    );
  }
}

/// A message's value as a bar, easing to the next one over 90 ms.
class _Bar extends StatelessWidget {
  const new({required this.level});

  final double level;

  @override
  Widget build(BuildContext context) => Container(
    height: 10,
    alignment: Alignment.centerLeft,
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: context.setupPalette.artFaint,
      borderRadius: BorderRadius.circular(5),
    ),
    child: MidiEasedPosition(
      position: level,
      builder: (context, level) => FractionallySizedBox(
        widthFactor: level,
        heightFactor: 1,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: context.setupPalette.ink,
            borderRadius: BorderRadius.circular(5),
          ),
        ),
      ),
    ),
  );
}

/// Eases a live reading to its next [position] over 90 ms, so a control's
/// steps read as movement; with reduced motion it jumps.
class MidiEasedPosition extends StatelessWidget {
  /// Creates a [MidiEasedPosition].
  const new({required this.position, required this.builder, super.key});

  /// Where the reading is, `0..1`.
  final double position;

  /// Draws the reading on its way there.
  final Widget Function(BuildContext context, double position) builder;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween<double>(end: position.clamp(0.0, 1.0)),
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 90),
    curve: Curves.easeOut,
    builder: (context, position, _) => builder(context, position),
  );
}
