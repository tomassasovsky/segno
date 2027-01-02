import 'package:companion/common/input_picture.dart';
import 'package:companion/common/place_tile.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/outputs/cubit/outputs_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// The name and the colour of what plays in an output.
extension SourceLook on OutputSource {
  String nameIn(AppLocalizations l10n) =>
      name ??
      (source.kind == PlaySourceKind.backing
          ? l10n.outputsBacking
          : l10n.outputsClick);

  Color colorIn(CompanionColors colors) => switch (source.kind) {
    PlaySourceKind.track => colors.track(track!),
    PlaySourceKind.input => colors.input([?track]),
    PlaySourceKind.backing || PlaySourceKind.click => colors.label,
  };
}

/// The outputs that something plays in, in words.
extension OutputsText on OutputsState {
  String outputsText(AppLocalizations l10n, OutputSource source) {
    final names = [
      for (final output in outputs)
        if (source.plays.contains(output.id)) output.name,
    ];
    return names.isEmpty ? l10n.outputsNowhere : names.join(' + ');
  }
}

/// The number of a track, and the picture of anything else.
class const SourceMark({
  required final OutputSource source,
  required final Color color,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => PlaceMark(
    number: switch (source.source.index) {
      final index? => index + 1,
      null => null,
    },
    icon: switch (source.source.kind) {
      PlaySourceKind.track => null,
      PlaySourceKind.input => source.plugged?.icon,
      PlaySourceKind.backing => CompanionIcons.songs,
      PlaySourceKind.click => CompanionIcons.click,
    },
    color: color,
  );
}
