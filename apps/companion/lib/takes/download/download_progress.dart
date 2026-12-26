import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/view/take_notes.dart';
import 'package:companion/takes/view/take_text.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:takes_repository/takes_repository.dart';

/// How far a download is, or why it does not go on.
class const DownloadProgress(final TakeDownload download, {super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final text = downloadText(context.l10n, download);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: scale(8),
      children: [
        if (download.total > 0 && download.halt != DownloadHalt.gone)
          ProgressBar(download.bytes / download.total),
        if (download.halt == null)
          // Read out at each step, nobody would hear the music.
          Text(text, style: context.type.small.copyWith(color: colors.sub))
        else
          TakeNote(text),
      ],
    );
  }
}

/// How much of something is done, 0 to 1. The words under it say it too.
class const ProgressBar(final double value, {super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    return ExcludeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(scale(8)),
        child: LinearProgressIndicator(
          value: value,
          minHeight: scale(16),
          color: context.colors.ink,
          backgroundColor: context.colors.faderWell,
        ),
      ),
    );
  }
}
