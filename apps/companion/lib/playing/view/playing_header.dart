import 'dart:async';

import 'package:companion/app/router/routes.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/playing/cubit/playing_cubit.dart';
import 'package:companion/playing/cubit/transport_cubit.dart';
import 'package:companion/playing/view/playing_tempo.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

extension on PlayHindrance {
  String text(AppLocalizations l10n) => switch (this) {
    PlayHindrance.off => l10n.segnoOff,
    PlayHindrance.recording => l10n.playingRecording,
    PlayHindrance.loading => l10n.playingLoading,
    PlayHindrance.noSound => l10n.playingNoSound,
    PlayHindrance.nothing => l10n.playingNothing,
  };
}

/// The song and the way to the next one, the tempo, undo, and the button that
/// starts and stops the music. In one row on a tablet, in two on a phone.
class const PlayingHeader({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    if (!context.isWide) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(12, 6, 12, 8),
        child: Column(
          children: [
            _SongSteps(),
            _Offer(),
            SizedBox(height: 8),
            Row(
              // The word beside them is longer in Spanish.
              spacing: 6,
              children: [
                PlayingTempo(),
                _Undo(),
                Expanded(child: _PlayOrStop()),
              ],
            ),
          ],
        ),
      );
    }
    final low = MediaQuery.heightOf(context) <= 790;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        scale(22),
        scale(low ? 2 : 6),
        scale(22),
        scale(low ? 6 : 8),
      ),
      child: Row(
        spacing: scale(8),
        children: const [
          Expanded(child: _SongSteps()),
          _Offer(),
          PlayingTempo(),
          _Undo(),
          _PlayOrStop(),
        ],
      ),
    );
  }
}

/// The song between the way back and the way on.
class const _SongSteps() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final wide = context.isWide;
    final playing = context.read<PlayingCubit>();
    final (hasPrevious, hasNext) = context.select<PlayingCubit, (bool, bool)>(
      (cubit) => (cubit.state.previous != null, cubit.state.next != null),
    );
    return Row(
      spacing: context.scale(wide ? 4 : 6),
      children: [
        CompanionButton.icon(
          icon: CompanionIcons.back,
          label: l10n.playingPrevious,
          onPressed: hasPrevious ? playing.previous : null,
        ),
        if (wide)
          const Flexible(child: _SongName())
        else
          const Expanded(child: _SongName()),
        CompanionButton.icon(
          icon: CompanionIcons.next,
          label: l10n.playingNext,
          onPressed: hasNext ? playing.next : null,
        ),
      ],
    );
  }
}

/// The song, and under it its place in the set, or what is in the way. A tap
/// leads to the connection.
class const _SongName() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final colors = context.colors;
    final wide = context.isWide;
    final playing = context.watch<PlayingCubit>().state;
    final (hindrance, isThere) = context
        .select<TransportCubit, (PlayHindrance?, bool)>(
          (cubit) => (cubit.state.hindrance, cubit.state.isThere),
        );
    // Without a console the words are still sung: their place says more than
    // that it is off, which the grey dot and the button say too.
    final notice = hindrance != null && hindrance != PlayHindrance.off
        ? hindrance.text(l10n)
        : playing.isElsewhere
        ? l10n.playingOtherOpen(playing.sessionName ?? '')
        : null;
    final place = switch (playing.number) {
      final number? => l10n.playingPlace(number, playing.count),
      null => l10n.playingNotInSet,
    };
    return CompanionTap(
      onTap: () => unawaited(const ConnectRoute().push<void>(context)),
      radius: scale(14),
      minSize: Size(wide ? scale(150) : 44, scale(wide ? 52 : 48)),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: scale(6)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: wide
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            Text(
              playing.song?.name ?? playing.sessionName ?? l10n.playingNoSong,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.headlineSmall
                  ?.copyWith(fontSize: wide ? null : scale(20)),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: scale(7),
              children: [
                StatusDot(
                  on: isThere,
                  color: hindrance == PlayHindrance.recording
                      ? colors.record
                      : null,
                ),
                Flexible(
                  child: Semantics(
                    liveRegion: notice != null,
                    child: Text(
                      notice ?? place,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.type.small.copyWith(color: colors.sub),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Opens the song's own session, while the console has another one open.
class const _Offer() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final name = context.select<PlayingCubit, String?>(
      (cubit) => cubit.state.offer?.name,
    );
    if (name == null) return const SizedBox.shrink();
    final button = CompanionButton(
      label: context.l10n.playingOpen(name),
      ground: CompanionButtonGround.raised,
      onPressed: context.read<PlayingCubit>().openOffer,
    );
    return context.isWide
        ? ConstrainedBox(
            // The song keeps the larger part of what is left.
            constraints: BoxConstraints(
              maxWidth: MediaQuery.widthOf(context) * .24,
            ),
            child: button,
          )
        : Padding(
            padding: const EdgeInsets.only(top: 8),
            child: SizedBox(width: double.infinity, child: button),
          );
  }
}

class const _Undo() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final canUndo = context.select<TransportCubit, bool>(
      (cubit) => cubit.state.isThere && cubit.state.canUndo,
    );
    return CompanionButton.icon(
      icon: CompanionIcons.undo,
      label: context.l10n.undo,
      onPressed: canUndo ? context.read<TransportCubit>().undo : null,
    );
  }
}

class const _PlayOrStop() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (isPlaying, hindrance) = context
        .select<TransportCubit, (bool, PlayHindrance?)>(
          (cubit) => (cubit.state.isPlaying, cubit.state.hindrance),
        );
    return MergeSemantics(
      child: Semantics(
        // The page says it under the song.
        hint: hindrance?.text(l10n),
        child: CompanionPlayButton(
          playing: isPlaying,
          label: isPlaying ? l10n.stop : l10n.play,
          onPressed: hindrance == null
              ? context.read<TransportCubit>().playOrStop
              : null,
        ),
      ),
    );
  }
}
