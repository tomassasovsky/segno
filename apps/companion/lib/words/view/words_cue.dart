import 'package:companion/l10n/l10n.dart';
import 'package:companion/words/cubit/words_cubit.dart';
import 'package:companion/words/view/words_view.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// What comes next, in how many bars, and which tracks to bring in or to take
/// out for it. In the last bar before it the whole card is white.
class const WordsCue({
  /// Whether it stands beside the words, as high as they are.
  final bool isTall = false,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<WordsCubit>().state;
    final WordsState(:place, :nextPart, :nextSong) = state;
    final isStaying = place.isStaying && place.goingTo == null;
    final begins = !place.isOn && !state.isByHand;
    final (String label, String title) = switch (nextPart) {
      _ when begins => (l10n.wordsBeginsWith, state.part.name),
      _ when isStaying => (l10n.wordsStayingOn, state.part.name),
      final next? => (l10n.wordsNext, next.name),
      null => (
        l10n.wordsLast,
        nextSong == null ? l10n.wordsEndOfSet : l10n.wordsThen(nextSong.name),
      ),
    };
    final chips = !state.hasTracks || isStaying
        ? const <_Chip>[]
        : begins
        ? [
            for (final track in state.part.tracks.toList()..sort())
              _Chip(track: track),
          ]
        : [
            for (final track in state.comingIn)
              _Chip(track: track, comesIn: true),
            for (final track in state.goingOut)
              _Chip(track: track, comesIn: false),
          ];
    final hint = isStaying
        ? l10n.wordsStayHint
        : state.hasTracks && chips.isEmpty && !begins && nextPart != null
        ? l10n.wordsSameTracks
        : null;
    final count = place.isOn && !state.isByHand && !isStaying
        ? place.barsLeft
        : null;
    return _Card(
      isSoon: state.isSoon,
      isTall: isTall,
      label: label,
      title: title,
      count: count,
      hint: hint,
      chips: chips,
    );
  }
}

class const _Card({
  required final bool isSoon,
  required final bool isTall,
  required final String label,
  required final String title,

  /// The bars that are left, or null when nobody counts them.
  required final int? count,
  required final String? hint,
  required final List<_Chip> chips,
}) extends StatelessWidget {
  static const Color _ink = Color(0xFF050506);
  static const Color _sub = Color(0xFF3A3A42);

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final scale = context.scale;
    final isTight = isWordsTight(context);
    final isLow = MediaQuery.heightOf(context) <= 790;
    final sub = isSoon ? _sub : colors.sub;
    final name = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: isTall ? scale(8) : 2,
      children: [
        Text(
          label,
          style: context.type.label.copyWith(
            color: sub,
            fontSize: isTall ? scale(20) : 15,
            fontWeight: FontWeight.w700,
          ),
        ),
        Text(
          title,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: context.type.page.copyWith(
            color: isSoon ? _ink : colors.ink,
            fontSize: isTall ? scale(isTight ? 36 : 44) : 27,
            letterSpacing: -1,
          ),
        ),
      ],
    );
    final bars = switch (count) {
      null => null,
      final count => MergeSemantics(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: isTall
              ? CrossAxisAlignment.baseline
              : CrossAxisAlignment.center,
          textBaseline: TextBaseline.alphabetic,
          spacing: scale(10),
          children: [
            Text(
              '$count',
              textScaler: TextScaler.noScaling,
              style: context.type.level.copyWith(
                color: isSoon ? _ink : colors.ink,
                fontSize: isTall
                    ? scale(
                        isLow
                            ? 120
                            : isTight
                            ? 150
                            : 200,
                      )
                    : 62,
                height: .95,
                letterSpacing: isTall ? -8 : -2,
              ),
            ),
            Text(
              context.l10n.wordsBars(count),
              style: context.type.label.copyWith(
                color: sub,
                fontSize: isTall ? scale(28) : 16,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    };
    final hint = switch (this.hint) {
      null => null,
      final hint => Text(
        hint,
        style: context.type.label.copyWith(color: sub, fontSize: scale(17)),
      ),
    };
    final tracks = chips.isEmpty
        ? null
        : Wrap(spacing: scale(7), runSpacing: scale(7), children: chips);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: isSoon ? colors.ink : colors.card,
        borderRadius: BorderRadius.circular(scale(isTall ? 20 : 22)),
      ),
      child: Padding(
        padding: isTall
            ? isTight
                  ? const EdgeInsets.all(20)
                  : EdgeInsets.fromLTRB(
                      scale(26),
                      scale(28),
                      scale(26),
                      scale(24),
                    )
            : const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        child: isTall
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  name,
                  Expanded(
                    child: Align(
                      // Nearer to the name than to the tracks.
                      alignment: const Alignment(-1, -1 / 3),
                      child: FittedBox(fit: BoxFit.scaleDown, child: bars),
                    ),
                  ),
                  ?hint,
                  ?tracks,
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                spacing: 10,
                children: [
                  Row(
                    spacing: 12,
                    children: [
                      Expanded(child: name),
                      ?bars,
                    ],
                  ),
                  ?hint,
                  ?tracks,
                ],
              ),
      ),
    );
  }
}

/// A track of the next part, in its colour.
class const _Chip({
  required final int track,

  /// Whether it is to come in or to go out. Null when it is only named.
  final bool? comesIn,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final colors = context.colors;
    final wide = context.isWide;
    final (known, isSoon) = context.select<WordsCubit, (String?, bool)>(
      (cubit) => (cubit.state.tracks[track]?.name, cubit.state.isSoon),
    );
    final name = known == null || known.isEmpty
        ? l10n.wordsTrack(track + 1)
        : known;
    final isOut = comesIn == false;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: isOut ? null : colors.track(track),
        borderRadius: BorderRadius.circular(scale(wide ? 10 : 11)),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: isOut ? scale(4) : scale(wide ? 16 : 11),
          vertical: scale(wide ? 11 : 7),
        ),
        child: Text(
          switch (comesIn) {
            true => l10n.wordsComesIn(name),
            false => l10n.wordsGoesOut(name),
            null => name,
          },
          style: context.type.button.copyWith(
            fontSize: scale(wide ? 18 : 15),
            color: isOut
                ? isSoon
                      ? const Color(0xFF6B6B75)
                      : colors.track(track).withValues(alpha: .7)
                : colors.onInk,
          ),
        ),
      ),
    );
  }
}
