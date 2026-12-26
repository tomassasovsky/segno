import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/cubit/download_cubit.dart';
import 'package:companion/takes/cubit/listening_cubit.dart';
import 'package:companion/takes/cubit/takes_cubit.dart';
import 'package:companion/takes/view/take_text.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:takes_repository/takes_repository.dart';

/// What there is to know of a take now, and its download.
class const TakeNotes({
  required final Take take,
  required final bool canListen,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final download = context.select<DownloadCubit, TakeDownload?>(
      (cubit) => cubit.state.of(take.id),
    );
    final (bytes, isUnplayable) = context.select<ListeningCubit, (int?, bool)>(
      (cubit) => (cubit.state.bytes, cubit.state.isUnplayable),
    );
    final isThere = context.select<TakesCubit, bool>(
      (cubit) => cubit.state.link == ConsoleLinkStatus.online,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: context.scale(8),
      children: [
        if (download != null)
          _Download(download)
        else if (!canListen)
          TakeNote(l10n.takesListenOff)
        else if (take.here == null && bytes != null)
          TakeNote(l10n.takesListenBrings(sizeText(l10n, bytes))),
        if (download == null &&
            isThere &&
            take.stems == StemsStatus.ready &&
            take.here != TakeFiles.everyTrack)
          TakeNote(l10n.takesDownloadText),
        if (isUnplayable) TakeNote(l10n.takesUnplayable),
        if (take.isOnlyHere) TakeNote(l10n.takesOnlyHere),
        if (take.stems == StemsStatus.coming) TakeNote(l10n.takesComing),
      ],
    );
  }
}

/// A line about a take. It is read out when it comes.
class const TakeNote(final String text, {super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    liveRegion: true,
    child: Text(
      text,
      style: context.type.small.copyWith(color: context.colors.sub),
    ),
  );
}

class const _Download(final TakeDownload download) extends StatelessWidget {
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
          ExcludeSemantics(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(scale(4)),
              child: LinearProgressIndicator(
                value: download.bytes / download.total,
                minHeight: scale(8),
                color: colors.ink,
                backgroundColor: colors.faderWell,
              ),
            ),
          ),
        if (download.halt == null)
          // Read out at each step, nobody would hear the music.
          Text(text, style: context.type.small.copyWith(color: colors.sub))
        else
          TakeNote(text),
      ],
    );
  }
}
