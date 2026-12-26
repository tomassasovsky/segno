import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/control/binding/fx_assignments.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/looper/view/edit_panel/fx_edit_flows.dart';
import 'package:segno/looper/view/sound/sound_kit.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/theme/theme.dart';

/// A block's options (SEG-233, `FxOptions`), in a popover beside the block:
/// on or off, its pedal in FX mode, Pre or Post, save the chain as a sound,
/// and remove it.
///
/// One size whatever is chosen in it: the rows are fixed, and the
/// placement row is there for every chain whose placement can change.
class FxBlockOptions extends StatelessWidget {
  /// Creates an [FxBlockOptions].
  const new({
    required this.destination,
    required this.entry,
    required this.chain,
    required this.onClose,
    required this.arrowTop,
    required this.after,
    super.key,
  });

  /// The chain's destination.
  final FxDestination destination;

  /// The block's effect.
  final TrackEffect entry;

  /// The whole chain, for Save the chain as a sound.
  final List<TrackEffect> chain;

  /// Closes the popover.
  final VoidCallback onClose;

  /// How far down its arrow points at the block.
  final double arrowTop;

  /// Whether it is after the block, with its arrow at the left, or before.
  final bool after;

  /// The popover's width.
  static const double width = 620;

  static BorderSide _edge(BuildContext context) =>
      BorderSide(color: context.stagePalette.popoverEdge, width: 2);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final address = destination.address!;
    final fx = context.read<FxCubit>();
    final name = fxBlockName(l10n, entry);
    final slot = entry.slotId;
    final rack = entry.rack;
    final group = fxChainGroups(chain)
        .firstWhere((g) => g.entries.any((e) => e.slotId == slot));
    final assigned = context.select<ControlCubit, bool>(
      (c) =>
          slot != null &&
          fxAssignmentsTo(
                c.state,
                address,
                {slot},
                rackIds: {?entry.rack?.id},
              ) >
              0,
    );
    return Stack(
      key: const Key('fx_block_options'),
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
                color: context.stagePalette.popoverShadow,
                offset: const Offset(0, 30),
                blurRadius: 70,
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              EditOptionRow(
                key: const Key('fx_option_on'),
                label: l10n.fxOptionOn(name),
                trailing: EditToggle(on: entry.enabled),
                onTap: slot == null
                    ? null
                    : () => notifyFxEditResult(
                        context,
                        fx.setEffectEnabled(
                          address,
                          slot,
                          enabled: !entry.enabled,
                        ),
                        action: FxEditAction.turnOn,
                      ),
              ),
              EditOptionRow(
                key: const Key('fx_option_pedal'),
                label: l10n.fxOptionPedal,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 6,
                  children: [
                    AppText(
                      assigned
                          ? l10n.fxOptionPedalTurns(name)
                          : l10n.fxOptionPedalNone,
                      style: TextStyle(
                        color: context.stagePalette.muted,
                        fontSize: 22,
                      ),
                    ),
                    StageGlyphView(
                      glyph: StageGlyph.chevron,
                      color: context.stagePalette.muted,
                      size: 24,
                    ),
                  ],
                ),
                onTap: () {
                  onClose();
                  unawaited(openFxPedalAssignments());
                },
              ),
              if (destination.placementIsEditable)
                EditOptionRow(
                  key: const Key('fx_option_placement'),
                  label: l10n.fxOptionPlacement,
                  note: group.placement == FxPlacement.pre
                      ? l10n.fxPlacementPreHint
                      : l10n.fxPlacementPostHint,
                  trailing: StageSegmented<FxPlacement>(
                    options: [
                      (FxPlacement.pre, l10n.fxPlacementPre),
                      (FxPlacement.post, l10n.fxPlacementPost),
                    ],
                    value: group.placement,
                    height: 44,
                    fontSize: 22,
                    padding: 20,
                    minWidth: 96,
                    onChanged: (placement) async {
                      final result = await fx.setGroupPlacement(
                        address,
                        fxGroupId(group),
                        placement,
                      );
                      if (context.mounted) {
                        notifyFxEditResult(
                          context,
                          result,
                          action: FxEditAction.setting,
                        );
                      }
                    },
                  ),
                ),
              EditOptionRow(
                key: const Key('fx_option_save'),
                label: l10n.fxSaveChainAsSound,
                trailing: StageGlyphView(
                  glyph: StageGlyph.chevron,
                  color: context.stagePalette.muted,
                  size: 24,
                ),
                onTap: () async {
                  final groups = fxChainGroups(chain);
                  final rack = groups.length == 1 ? groups.single.rack : null;
                  await saveFxSound(
                    context,
                    entries: chain,
                    suggested: rack?.name ?? name,
                    art: rack?.art,
                  );
                },
              ),
              // A module of a rack of two or more is removed on its own; a
              // rack's last module goes with its rack.
              if (rack == null || group.entries.length > 1)
                EditOptionRow(
                  key: const Key('fx_option_remove'),
                  label: l10n.fxRemoveEffect(name),
                  last: rack == null,
                  onTap: slot == null
                      ? null
                      : () => _remove(
                          context,
                          rack != null
                              ? fx.removeRackModule(address, rack.id, slot)
                              : fx.removeEffect(address, slot),
                        ),
                ),
              if (rack != null)
                EditOptionRow(
                  key: const Key('fx_option_remove_rack'),
                  label: l10n.fxRemoveEffect(rack.name),
                  last: true,
                  onTap: () =>
                      _remove(context, fx.removeRack(address, rack.id)),
                ),
            ],
          ),
        ),
        // The arrow to the block.
        Positioned(
          left: after ? -15 : null,
          right: after ? null : -15,
          top: arrowTop - 15,
          child: Transform.rotate(
            angle: 0.7853981633974483,
            child: Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: context.stagePalette.popover,
                border: after
                    ? Border(left: _edge(context), bottom: _edge(context))
                    : Border(right: _edge(context), top: _edge(context)),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Closes the popover, then reports how [removal] went.
  Future<void> _remove(
    BuildContext context,
    Future<FxEditResult> removal,
  ) async {
    onClose();
    final result = await removal;
    if (context.mounted) notifyFxEditResult(context, result);
  }
}
