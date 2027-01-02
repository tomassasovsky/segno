import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// A picture of sound with what is heard now on it. A tap plays from there, and
/// so does the end of a drag. Its places are 0 to 1.
class const SeekWave({
  /// Where it is heard now, or null for no line.
  required final ValueListenable<double?> heard,

  /// About the same for the hand and a screen reader, which need no more than
  /// whole seconds.
  required final double place,

  /// A place as time.
  required final String Function(double place) textAt,

  /// Plays from a place. Null when it cannot be played now.
  required final ValueChanged<double>? onSeek,

  /// The picture.
  required final Widget child,
  super.key,
}) extends StatefulWidget {
  @override
  State<SeekWave> createState() => _SeekWaveState();
}

class _SeekWaveState extends State<SeekWave> {
  late final ValueNotifier<double?> _head = ValueNotifier(widget.heard.value);

  /// Where a finger has it.
  double? _held;

  @override
  void initState() {
    super.initState();
    widget.heard.addListener(_follow);
  }

  @override
  void didUpdateWidget(SeekWave oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.heard == oldWidget.heard) return;
    oldWidget.heard.removeListener(_follow);
    widget.heard.addListener(_follow);
  }

  @override
  void dispose() {
    widget.heard.removeListener(_follow);
    _head.dispose();
    super.dispose();
  }

  void _follow() {
    if (_held == null) _head.value = widget.heard.value;
  }

  void _turn(double place) {
    setState(() => _held = place);
    _head.value = place;
  }

  void _let() {
    if (!mounted) return;
    final held = _held;
    setState(() => _held = null);
    if (held != null) widget.onSeek?.call(held);
  }

  @override
  Widget build(BuildContext context) {
    final place = _held ?? widget.place;
    final seek = widget.onSeek;
    return LayoutBuilder(
      builder: (context, constraints) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTapUp: seek == null
            ? null
            : (details) => seek(
                (details.localPosition.dx / constraints.maxWidth).clamp(0, 1),
              ),
        child: CompanionDrag(
          axis: Axis.horizontal,
          value: place,
          label: context.l10n.takesPlace,
          text: widget.textAt(place),
          textAt: widget.textAt,
          onChanged: seek == null ? null : _turn,
          onEnd: _let,
          builder: (context, {required held}) => Stack(
            fit: StackFit.expand,
            children: [
              widget.child,
              Playhead(position: _head),
            ],
          ),
        ),
      ),
    );
  }
}
