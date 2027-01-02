import 'package:companion/common/cubit_dialog.dart';
import 'package:companion/common/dialog_scroll.dart';
import 'package:companion/common/name_text.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/outputs/cubit/outputs_cubit.dart';
import 'package:companion/outputs/view/source_look.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Everything that can play in one [output], for each to play there or not.
class const WhatPlaysDialog({
  /// The id of the output.
  required final int output,
  super.key,
}) extends StatelessWidget {
  /// Opens it over the page, for as long as the console has [output].
  static Future<void> show(BuildContext context, int output) =>
      showCubitDialog<OutputsCubit, OutputsState>(
        context,
        WhatPlaysDialog(output: output),
        staysWhile: (state) => state.output(output) != null,
      );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<OutputsCubit>().state;
    final info = state.output(output);
    // It goes away as its output does.
    if (info == null) return const SizedBox.shrink();
    return CompanionDialog(
      title: l10n.outputsPlays(info.name),
      closeLabel: l10n.close,
      scrolls: false,
      child: DialogScroll(
        slivers: [
          TileRows(
            count: state.sources.length,
            tileWidth: context.scale(208),
            rowGap: 8,
            builder: (context, index) {
              final source = state.sources[index];
              return _SourceTile(
                source: source,
                isOn: source.plays.contains(output),
                onTap: () => context.read<OutputsCubit>().switchPlays(
                  source.source,
                  info,
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class const _SourceTile({
  required final OutputSource source,
  required final bool isOn,
  required final VoidCallback onTap,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final wide = context.isWide;
    final color = source.colorIn(colors);
    return CompanionTap(
      onTap: onTap,
      toggled: isOn,
      radius: context.spacing.tileCorner,
      ground: isOn ? color : colors.option,
      minSize: Size(44, scale(60)),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          scale(wide ? 12 : 6),
          scale(6),
          scale(wide ? 16 : 10),
          scale(6),
        ),
        child: Row(
          spacing: scale(10),
          children: [
            SourceMark(source: source, color: isOn ? colors.onInk : color),
            Expanded(
              child: NameText(
                source.nameIn(context.l10n),
                isOwn: switch (source.source.kind) {
                  PlaySourceKind.backing || PlaySourceKind.click => true,
                  PlaySourceKind.input || PlaySourceKind.track => false,
                },
                alignment: AlignmentDirectional.centerStart,
                maxLines: 2,
                style: context.type.button.copyWith(
                  color: isOn ? colors.onInk : colors.ink,
                  fontSize: wide ? null : scale(14),
                ),
              ),
            ),
            SizedBox.square(
              dimension: scale(20),
              child: isOn
                  ? CompanionIcon(
                      CompanionIcons.check,
                      size: scale(20),
                      color: colors.onInk,
                      stroke: 2.6,
                    )
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}
