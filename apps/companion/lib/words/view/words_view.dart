import 'package:companion/app/router/routes.dart';
import 'package:companion/common/device_time.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/words/cubit/words_cubit.dart';
import 'package:companion/words/view/part_bar.dart';
import 'package:companion/words/view/words_buttons.dart';
import 'package:companion/words/view/words_cue.dart';
import 'package:companion/words/view/words_keys.dart';
import 'package:companion/words/view/words_lines.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

class const WordsView({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final (isReady, hasSong) = context.select<WordsCubit, (bool, bool)>(
      (cubit) => (cubit.state.isReady, cubit.state.song != null),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const WordsNotices(),
        Expanded(
          child: hasSong
              ? const WordsKeys(child: _WordsAndCue())
              : isReady
              ? const _NoSong()
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

/// The words beside the card with what comes next. On a phone the card is
/// above them.
class const _WordsAndCue() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    if (context.isWide) {
      return Padding(
        padding: EdgeInsets.fromLTRB(scale(24), scale(4), scale(24), scale(18)),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: scale(20),
          children: [
            const Expanded(child: _Words()),
            SizedBox(
              width: scale(isWordsTight(context) ? 270 : 330),
              child: const WordsCue(isTall: true),
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      // A phone on its side has no height for the card above the words.
      child: MediaQuery.orientationOf(context) == Orientation.landscape
          ? const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 10,
              children: [
                Expanded(child: _Words()),
                SizedBox(
                  width: 250,
                  child: SingleChildScrollView(child: WordsCue()),
                ),
              ],
            )
          : const Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                WordsCue(),
                Expanded(child: _Words()),
              ],
            ),
    );
  }
}

class const _Words() extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      PartBar(now: DeviceTime.of(context)),
      const Expanded(child: WordsLines()),
      const WordsButtons(),
    ],
  );
}

/// Whether a wide screen is so narrow that the card and the buttons are
/// smaller.
bool isWordsTight(BuildContext context) => MediaQuery.widthOf(context) <= 1100;

/// What the player should know about the console, in one quiet line.
class const WordsNotices({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // By value: a list is another one each time.
    final text = context.select<WordsCubit, String>(
      (cubit) => cubit.state.notices
          .map(
            (notice) => switch (notice) {
              WordsNotice.off => l10n.segnoOff,
              WordsNotice.runsOn => l10n.wordsNotFollowing,
              WordsNotice.noBars => l10n.wordsNoBars,
            },
          )
          .join(' · '),
    );
    if (text.isEmpty) return const SizedBox.shrink();
    return Semantics(
      container: true,
      liveRegion: true,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          context.spacing.pagePhone,
          0,
          context.spacing.pagePhone,
          context.scale(8),
        ),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: context.type.small.copyWith(color: context.colors.attention),
        ),
      ),
    );
  }
}

class const _NoSong() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.all(context.spacing.page),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: scale(440)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CompanionIcon(
                CompanionIcons.words,
                size: scale(54),
                color: context.colors.dim,
              ),
              SizedBox(height: scale(16)),
              Semantics(
                header: true,
                child: Text(
                  l10n.wordsNoSong,
                  textAlign: TextAlign.center,
                  style: context.type.page,
                ),
              ),
              SizedBox(height: scale(10)),
              Text(
                l10n.wordsNoSongText,
                textAlign: TextAlign.center,
                style: context.type.label.copyWith(color: context.colors.sub),
              ),
              SizedBox(height: scale(20)),
              CompanionButton(
                label: l10n.wordsToSongs,
                ground: CompanionButtonGround.raised,
                onPressed: () => const SongsRoute().go(context),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
