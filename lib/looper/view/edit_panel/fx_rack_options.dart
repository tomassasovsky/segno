import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/looper/view/edit_panel/fx_edit_flows.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/theme/theme.dart';

/// A rack's options (SEG-233, `FxRackOptions`), in a popover under its name:
/// on or off, Rename, Add an effect, Save as a sound, and Remove.
///
/// One size: the rows are the same for every rack.
class FxRackOptions extends StatelessWidget {
  /// Creates an [FxRackOptions].
  const new({
    required this.address,
    required this.group,
    required this.onClose,
    this.arrow = true,
    super.key,
  });

  /// The chain the rack is in.
  final FxAddress address;

  /// The rack and its modules.
  final FxChainGroup group;

  /// Closes the popover.
  final VoidCallback onClose;

  /// Whether its arrow points up at the name; not when there is too little
  /// room under the name and it opens higher.
  final bool arrow;

  /// The popover's width.
  static const double width = 640;

  /// The popover's height: five rows, its padding and its edge.
  static const double height = 5 * 72 + 24;

  /// Where the arrow sits from the popover's left.
  static const double arrowLeft = 70;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final fx = context.read<FxCubit>();
    final rack = group.rack!;
    final chevron = StageGlyphView(
      glyph: StageGlyph.chevron,
      color: context.stagePalette.faintText,
      size: 24,
    );
    return Stack(
      key: const Key('fx_rack_options'),
      clipBehavior: Clip.none,
      children: [
        Container(
          width: width,
          padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 10),
          decoration: BoxDecoration(
            color: context.stagePalette.popover,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: context.stagePalette.popoverEdge,
              width: 2,
            ),
            boxShadow: [
              BoxShadow(
                color: context.stagePalette.softShadow,
                offset: const Offset(0, 12),
                blurRadius: 36,
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              EditOptionRow(
                key: const Key('fx_rack_option_on'),
                label: l10n.fxOptionOn(rack.name),
                trailing: EditToggle(on: group.isOn),
                onTap: () => notifyFxEditResult(
                  context,
                  fx.setGroupEnabled(address, rack.id, enabled: !group.isOn),
                  action: FxEditAction.turnOn,
                ),
              ),
              EditOptionRow(
                key: const Key('fx_rack_option_rename'),
                label: l10n.fxRackRename,
                trailing: chevron,
                onTap: () => unawaited(_rename(context, fx, rack)),
              ),
              EditOptionRow(
                key: const Key('fx_rack_option_add'),
                label: l10n.fxRackAddEffect(rack.name),
                trailing: chevron,
                onTap: () {
                  onClose();
                  context.read<StageEditCubit>().startAdding(rack: rack.id);
                },
              ),
              EditOptionRow(
                key: const Key('fx_rack_option_save'),
                label: l10n.fxRackSaveAsSound(rack.name),
                trailing: chevron,
                onTap: () => unawaited(
                  saveFxSound(
                    context,
                    entries: group.entries,
                    suggested: rack.name,
                    art: rack.art,
                  ),
                ),
              ),
              EditOptionRow(
                key: const Key('fx_rack_option_remove'),
                label: l10n.fxRemoveEffect(rack.name),
                last: true,
                destructive: true,
                onTap: () async {
                  onClose();
                  final result = await fx.removeRack(address, rack.id);
                  if (context.mounted) notifyFxEditResult(context, result);
                },
              ),
            ],
          ),
        ),
        // The arrow up to the rack's name.
        if (arrow)
          Positioned(
            left: arrowLeft,
            top: -15,
            child: Transform.rotate(
              angle: 0.7853981633974483,
              child: Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: context.stagePalette.popover,
                  border: Border(
                    left: BorderSide(
                      color: context.stagePalette.popoverEdge,
                      width: 2,
                    ),
                    top: BorderSide(
                      color: context.stagePalette.popoverEdge,
                      width: 2,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// Renames the rack with the console keyboard.
  Future<void> _rename(BuildContext context, FxCubit fx, FxRack rack) async {
    final l10n = context.l10n;
    final name = await showConsoleRenameSheet(
      context,
      title: l10n.fxRackRenameTitle,
      subtitle: rack.name,
      current: rack.name,
      fieldLabel: l10n.fxRackNameField,
    );
    if (name == null || name == rack.name || !context.mounted) return;
    final result = await fx.renameRack(address, rack.id, name);
    if (context.mounted) notifyFxEditResult(context, result);
  }
}
