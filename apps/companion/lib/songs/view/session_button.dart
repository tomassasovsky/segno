import 'dart:async';

import 'package:companion/app/router/routes.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/songs/cubit/songs_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:songs_repository/songs_repository.dart';

/// The session on the console that the open song belongs to. A tap chooses
/// another one.
class const SessionButton({
  required final Song song,
  required final SongsState state,
  super.key,
}) extends StatelessWidget {
  Future<void> _choose(BuildContext context) async {
    final songs = context.read<SongsCubit>();
    final choice = await showCompanionDialog<_Choice>(
      context: context,
      builder: (_) =>
          BlocProvider.value(value: songs, child: const _SessionDialog()),
    );
    switch (choice) {
      case _Linked(:final session):
        songs.linkTo(session);
      case _Connect() when context.mounted:
        await const ConnectRoute().push<void>(context);
      case _:
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final colors = context.colors;
    final name = state.sessionOf(song)?.name ?? song.sessionName;
    final isGone = state.isSessionGone(song);
    return CompanionTap(
      onTap: () => unawaited(_choose(context)),
      radius: context.spacing.pill,
      ground: colors.raised,
      minSize: Size(scale(118), scale(context.isWide ? 52 : 48)),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: scale(18), vertical: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              name ?? l10n.songsSessionChoose,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.type.button.copyWith(
                color: colors.label,
                height: name == null ? null : 1.2,
              ),
            ),
            if (name != null)
              Text(
                isGone ? l10n.songsNotHere : l10n.songsSession,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.type.caption.copyWith(
                  color: isGone ? colors.attention : colors.sub,
                  height: 1.2,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// What the player chose in the dialog.
sealed class const _Choice();

/// [session], or none when it is null.
class const _Linked(final SessionItem? session) extends _Choice;

/// To find a console first.
class const _Connect() extends _Choice;

class const _SessionDialog() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<SongsCubit>().state;
    final song = state.song;
    // The song can only go with the dialog.
    if (song == null) return const SizedBox.shrink();
    final sessions = state.sessions;
    final text = switch (sessions) {
      null => l10n.songsSessionOff,
      SessionsInfo(items: []) => l10n.songsSessionEmpty,
      _ => l10n.songsSessionText,
    };
    return CompanionDialog(
      title: l10n.songsSessionTitle(song.name),
      closeLabel: l10n.close,
      actions: [
        if (sessions == null)
          CompanionButton(
            label: l10n.connectFind,
            ground: CompanionButtonGround.ink,
            onPressed: () => Navigator.pop(context, const _Connect()),
          ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: context.spacing.gap,
        children: [
          Text(
            text,
            style: context.type.label.copyWith(color: context.colors.sub),
          ),
          for (final session in sessions?.items ?? const <SessionItem>[])
            _SessionRow(
              name: session.name,
              detail: session.bpm > 0 ? l10n.tempo(session.bpm.round()) : null,
              isChosen: session.id == song.sessionId,
              onTap: () => Navigator.pop(context, _Linked(session)),
            ),
          if (song.sessionId != null)
            _SessionRow(
              name: l10n.songsSessionNone,
              isChosen: false,
              onTap: () => Navigator.pop(context, const _Linked(null)),
            ),
        ],
      ),
    );
  }
}

class const _SessionRow({
  required final String name,
  required final bool isChosen,
  required final VoidCallback onTap,
  final String? detail,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    return CompanionTap(
      onTap: onTap,
      selected: isChosen,
      radius: context.spacing.tileCorner,
      ground: isChosen ? colors.ink : colors.option,
      minSize: Size(44, scale(52)),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: scale(16),
          vertical: scale(8),
        ),
        child: Row(
          spacing: scale(10),
          children: [
            Expanded(
              child: Text(
                name,
                style: context.type.name.copyWith(
                  color: isChosen ? colors.onInk : colors.ink,
                ),
              ),
            ),
            if (detail case final detail?)
              Text(
                detail,
                style: context.type.small.copyWith(
                  color: isChosen ? colors.onInk : colors.sub,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
