import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/note_name.dart';
import 'package:segno/instruments/cubit/device_editor_cubit.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/device_editor_panel.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';

/// A device's sample slots (Impulse's eight): a button for each, named by
/// its number and the key that plays it, along the top of the panel, and
/// under them the rows of the one picked.
class SlotsPanel extends StatefulWidget {
  /// Creates a [SlotsPanel].
  const new({
    required this.layout,
    required this.slots,
    required this.state,
    required this.rows,
    super.key,
  });

  /// The device's layout.
  final DeviceEditorLayout layout;

  /// The slots shown.
  final EditorSlots slots;

  /// What the sound plays.
  final DeviceEditorState state;

  /// How many rows the panel has room for.
  final int rows;

  @override
  State<SlotsPanel> createState() => _SlotsPanelState();
}

class _SlotsPanelState extends State<SlotsPanel> {
  int _slot = 0;

  void _pick(int slot) {
    // A slider dragged on the slot being left would never be let go.
    context.read<DeviceEditorCubit>().dropMove();
    setState(() => _slot = slot);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: EditorRows.panelTop),
      child: PanelBox(
        width: EditorRows.width,
        height: EditorRows.heightOf(widget.rows),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(33, 24, 33, 0),
              child: Row(
                spacing: 12,
                children: [
                  for (var slot = 0; slot < widget.slots.keys.length; slot++)
                    PanelButton(
                      key: Key('editor_slot_$slot'),
                      padding: 22,
                      selected: slot == _slot,
                      tone: slot == _slot
                          ? PanelButtonTone.selected
                          : PanelButtonTone.plain,
                      label:
                          '${slot + 1} · ${noteName(widget.slots.keys[slot])}',
                      onTap: () => _pick(slot),
                    ),
                ],
              ),
            ),
            Expanded(
              child: EditorPanelScroll(
                key: ValueKey(_slot),
                child: EditorRows(
                  layout: widget.layout,
                  rows: widget.slots.rowsOf(_slot),
                  state: widget.state,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
