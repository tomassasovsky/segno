import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/common/note_name.dart';
import 'package:segno/instruments/cubit/device_editor_cubit.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/editor_controls.dart';
import 'package:segno/instruments/view/editor_sections.dart';
import 'package:segno/theme/theme.dart';

/// A device's sample slots (Impulse's eight): a switch of the slots, each
/// named by its number and the key that plays it, and under it the picked
/// slot's controls as tiles.
class SlotsPanel extends StatefulWidget {
  /// Creates a [SlotsPanel].
  const new({
    required this.layout,
    required this.slots,
    required this.state,
    super.key,
  });

  /// The device's layout.
  final DeviceEditorLayout layout;

  /// The slots shown.
  final EditorSlots slots;

  /// What the sound plays.
  final DeviceEditorState state;

  @override
  State<SlotsPanel> createState() => _SlotsPanelState();
}

class _SlotsPanelState extends State<SlotsPanel> {
  int _slot = 0;

  void _pick(int slot) {
    // A control dragged on the slot being left would never be let go.
    EditorEncoderScope.read(context).flush();
    context.read<DeviceEditorCubit>().dropMove();
    setState(() => _slot = slot);
  }

  @override
  Widget build(BuildContext context) {
    final sections = editorSections(
      widget.slots.rowsOf(_slot),
      more: false,
      values: widget.state.values,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 14,
      children: [
        Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: context.stagePalette.block,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: [
              for (var slot = 0; slot < widget.slots.keys.length; slot++)
                BoardTappable(
                  key: Key('editor_slot_$slot'),
                  semanticLabel:
                      '${slot + 1} · ${noteName(widget.slots.keys[slot])}',
                  selected: slot == _slot,
                  radius: 9,
                  onTap: () => _pick(slot),
                  builder: (context, pressed) => AnimatedContainer(
                    duration: pressed
                        ? Duration.zero
                        : const Duration(milliseconds: 160),
                    curve: Curves.easeOut,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: slot == _slot
                          ? context.stagePalette.ink
                          : pressed
                          ? context.stagePalette.buttonPressed
                          : null,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: BoardText(
                      '${slot + 1} · ${noteName(widget.slots.keys[slot])}',
                      size: 22,
                      weight: FontWeight.w800,
                      color: slot == _slot
                          ? context.stagePalette.band
                          : context.stagePalette.muted,
                    ),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: EditorSections(
            key: ValueKey(_slot),
            layout: widget.layout,
            sections: sections,
            state: widget.state,
            columns: 5,
            fill: EditorSections.fits(sections, 5),
          ),
        ),
      ],
    );
  }
}
