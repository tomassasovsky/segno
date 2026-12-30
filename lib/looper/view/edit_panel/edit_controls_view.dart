import 'package:material_ui/material_ui.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';

/// One setting a tab shows as a tile: what it reads, and how a turn, a drag
/// or a tap changes it.
@immutable
class EditControl {
  /// Creates an [EditControl].
  const new({
    required this.tile,
    required this.onStep,
    this.onSet,
    this.onTap,
    this.onReset,
  });

  /// What the tile reads.
  final EditTileData tile;

  /// Moves the setting delta steps: a turn of the encoder, or a tap on
  /// the focused tile of a setting with no range.
  final ValueChanged<int> onStep;

  /// Sets the setting to a place in its range, `0..1`, for a drag; null for
  /// a setting with no range, which a drag steps instead.
  final ValueChanged<double>? onSet;

  /// Switches a setting of two values: a tap does it at once, and a drag
  /// does nothing.
  final VoidCallback? onTap;

  /// Puts the setting back to its default, for a double tap; null for a
  /// setting a tap already switches.
  final VoidCallback? onReset;
}

/// The Mix and routing tab (SEG-240): the [choices], the
/// tiles in one row, and the encoder strip under them. A turn changes the
/// focused tile, a push does [onPush].
class EditControlsView extends StatefulWidget {
  /// Creates an [EditControlsView].
  const new({
    required this.name,
    required this.controls,
    required this.hint,
    this.choices = const [],
    this.onPush,
    super.key,
  });

  /// What the settings belong to, which the strip names before the tile:
  /// `BOOM · Level`.
  final String name;

  /// The groups of choices over the tiles.
  final List<Widget> choices;

  /// The tiles, in order.
  final List<EditControl> controls;

  /// What turning and pushing do, for the strip.
  final String hint;

  /// What a push of the encoder does.
  final VoidCallback? onPush;

  @override
  State<EditControlsView> createState() => _EditControlsViewState();
}

class _EditControlsViewState extends State<EditControlsView> {
  int _focused = 0;

  /// A drag across a tile with no range, not yet a whole step.
  double _drag = 0;

  /// How far a drag goes for one step of a setting with no range.
  static const double _dragStep = 0.15;

  int get _index => _focused.clamp(0, widget.controls.length - 1);

  void _turn(int delta) => widget.controls[_index].onStep(delta);

  /// Focuses tile [index] and does nothing else.
  void _select(int index) {
    if (index == _index) return;
    setState(() {
      _focused = index;
      _drag = 0;
    });
  }

  /// A tap: focuses tile [index], and switches it when it has two values
  /// or steps it when it is focused and has neither a range nor a default.
  void _focus(int index) {
    if (widget.controls[index].onTap case final onTap?) {
      _select(index);
      onTap();
      return;
    }
    if (index == _index) {
      final control = widget.controls[index];
      if (control.onSet == null && control.onReset == null) control.onStep(1);
      return;
    }
    setState(() {
      _focused = index;
      _drag = 0;
    });
  }

  void _dragBy(int index, double delta) {
    final control = widget.controls[index];
    if (control.onTap != null) return;
    if (control.onSet case final set?) {
      set(((control.tile.fraction ?? 0) + delta).clamp(0.0, 1.0));
      return;
    }
    _drag += delta;
    if (_drag.abs() >= _dragStep) {
      control.onStep(_drag.sign.toInt());
      _drag = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final controls = widget.controls;
    final focused = controls[_index].tile;
    return Actions(
      actions: {
        StageEncoderTurnIntent: CallbackAction<StageEncoderTurnIntent>(
          onInvoke: (intent) => _turn(intent.delta),
        ),
        StageEncoderPressIntent: CallbackAction<StageEncoderPressIntent>(
          onInvoke: (_) => widget.onPush?.call(),
        ),
      },
      child: Focus(
        autofocus: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            ...widget.choices,
            Expanded(
              child: EditTileGrid(
                tiles: [for (final c in controls) c.tile],
                focused: _index,
                onFocus: _select,
                onTap: _focus,
                onDrag: _dragBy,
                onReset: (index) => controls[index].onReset?.call(),
                columns: controls.length,
              ),
            ),
            EncoderStrip(
              label: '${widget.name} · ${focused.name}',
              hint: widget.hint,
              fraction: focused.fraction,
            ),
          ],
        ),
      ),
    );
  }
}
