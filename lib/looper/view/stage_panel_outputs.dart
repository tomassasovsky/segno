import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:segno/looper/view/sound/board/board_reads.dart';
import 'package:segno/looper/view/stage_panel.dart';
import 'package:segno/theme/stage_panel_palette.dart';
import 'package:segno/theme/theme.dart';

/// The outputs something plays on, each one on or off.
class StagePanelOutputs extends StatelessWidget {
  /// Creates a [StagePanelOutputs].
  const new({required this.mask, required this.onMask, super.key});

  /// Whether there is more than one output to choose from. Watched.
  static bool watchShown(BuildContext context) =>
      context.select<LooperBloc, bool>((b) => SoundRig.of(b.state).buses > 1);

  /// The outputs it plays on, as a mask.
  final int mask;

  /// Told the outputs it should play on.
  final ValueChanged<int> onMask;

  @override
  Widget build(BuildContext context) {
    final outputs = watchOutputs(context, mask);
    return StagePanelSection(
      heading: context.l10n.stagePanelPlaysOn,
      child: Row(
        spacing: 12,
        children: [
          for (final (:bus, :name) in outputs)
            Expanded(
              child: StagePanelTap(
                key: Key('stage_panel_output_$bus'),
                radius: 14,
                selected: outputMaskDrivesBus(mask, bus),
                onTap: () => onMask(
                  toggledBusMask(
                    mask,
                    bus,
                    channels: context
                        .read<LooperBloc>()
                        .state
                        .status
                        .outputChannels,
                  ),
                ),
                child: AnimatedContainer(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 160),
                  curve: Curves.easeOut,
                  height: 64,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: outputMaskDrivesBus(mask, bus)
                        ? context.stagePalette.ink
                        : context.stagePanelPalette.choices,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: AppText(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: outputMaskDrivesBus(mask, bus)
                          ? context.stagePanelPalette.onInk
                          : context.stagePalette.muted,
                      fontSize: 24,
                      fontWeight: FontWeight.w600,
                      height: 1,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
