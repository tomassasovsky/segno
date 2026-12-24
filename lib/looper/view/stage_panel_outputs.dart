import 'dart:math' as math;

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
  const new({
    required this.mask,
    required this.onMask,
    this.enabled = true,
    super.key,
  });

  /// Whether there is an output to choose. Even the only one is a choice: the
  /// backing and the click play nowhere until they are sent somewhere. Watched.
  static bool watchShown(BuildContext context) =>
      context.select<LooperBloc, bool>((b) => SoundRig.of(b.state).buses > 0);

  /// The outputs it plays on, as a mask.
  final int mask;

  /// Told the outputs it should play on.
  final ValueChanged<int> onMask;

  /// Whether they can be chosen now.
  final bool enabled;

  /// The most in one row, so a name of the player's own fits.
  static const int _perRow = 4;

  @override
  Widget build(BuildContext context) {
    final outputs = watchOutputs(context, mask);
    final columns = math.min(outputs.length, _perRow);
    return StagePanelSection(
      heading: context.l10n.stagePanelPlaysOn,
      child: Opacity(
        opacity: enabled ? 1 : 0.4,
        child: Column(
          spacing: 12,
          children: [
            for (var from = 0; from < outputs.length; from += _perRow)
              Row(
                spacing: 12,
                children: [
                  for (final (:bus, :name, here: _)
                      in outputs.skip(from).take(_perRow))
                    Expanded(
                      child: _Output(
                        key: Key('stage_panel_output_$bus'),
                        name: name,
                        on: outputMaskDrivesBus(mask, bus),
                        onTap: !enabled
                            ? null
                            : () => onMask(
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
                      ),
                    ),
                  for (var i = outputs.length; i < from + columns; i++)
                    const Expanded(child: SizedBox.shrink()),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// One output, white while it plays there.
class _Output extends StatelessWidget {
  const new({
    required this.name,
    required this.on,
    required this.onTap,
    super.key,
  });

  final String name;
  final bool on;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => StagePanelTap(
    radius: 14,
    selected: on,
    onTap: onTap,
    child: AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 160),
      curve: Curves.easeOut,
      height: 64,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: on
            ? context.stagePalette.ink
            : context.stagePanelPalette.choices,
        borderRadius: BorderRadius.circular(14),
      ),
      child: AppText(
        name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: on
              ? context.stagePanelPalette.onInk
              : context.stagePalette.muted,
          fontSize: 24,
          fontWeight: FontWeight.w600,
          height: 1,
        ),
      ),
    ),
  );
}
