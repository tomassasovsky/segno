import 'dart:async';

import 'package:companion/app/router/routes.dart';
import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/cubit/playhead_cubit.dart';
import 'package:companion/edit/grid/trim.dart';
import 'package:companion/edit/view/edit_board.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:takes_repository/takes_repository.dart';

/// One take as loops and tracks, to change and to hear.
class const EditPage({required final String takeId, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final language = context.l10n.localeName;
    return MultiBlocProvider(
      providers: [
        BlocProvider(
          create: (context) {
            final cubit = EditCubit(
              takeId: takeId,
              takes: context.read<TakesRepository>(),
              edits: context.read<EditRepository>(),
              console: context.read<ConsoleRepository>(),
              language: language,
            );
            unawaited(cubit.open());
            return cubit;
          },
        ),
        BlocProvider(
          create: (context) =>
              PlayheadCubit(edits: context.read<EditRepository>()),
        ),
      ],
      child: const EditView(),
    );
  }
}

class const EditView({super.key}) extends StatelessWidget {
  void _onNotice(BuildContext context, EditState state) {
    if (state case EditReady(:final notice?)) {
      CompanionToasts.of(context)
          .show(_wordsFor(context.l10n, notice), atTop: true);
    }
  }

  /// While it stands still, it is to play from what the player looks at.
  void _follow(BuildContext context, EditState state) {
    if (state is! EditReady || state.isPlaying) return;
    final playhead = context.read<PlayheadCubit>();
    switch (state.pick) {
      case SquarePick(square: (:final column, track: _)):
      case PartPick(:final column):
        playhead.goTo(column.toDouble());
      case TrackPick() || null:
        final end = state.edit.columns.length.toDouble();
        if (playhead.state > end) playhead.goTo(end);
    }
  }

  static (Object?, int)? _placeOf(EditState state) => switch (state) {
    EditReady(:final pick, :final edit) => (
      // Another bar of the same square is no other place.
      pick is SquarePick ? pick.square : pick,
      edit.columns.length,
    ),
    _ => null,
  };

  static FrameRange? _keptOf(EditState state) => switch (state) {
    EditReady(hasLoops: false, :final edit) => edit.kept,
    _ => null,
  };

  @override
  Widget build(BuildContext context) => MultiBlocListener(
    listeners: [
      BlocListener<EditCubit, EditState>(
        listenWhen: (before, now) =>
            now is EditReady &&
            (before is! EditReady || before.notice != now.notice),
        listener: _onNotice,
      ),
      BlocListener<EditCubit, EditState>(
        listenWhen: (before, now) => _placeOf(before) != _placeOf(now),
        listener: _follow,
      ),
      BlocListener<EditCubit, EditState>(
        listenWhen: (before, now) => _keptOf(before) != _keptOf(now),
        listener: (context, state) {
          if (_keptOf(state) case final kept?) {
            context.read<PlayheadCubit>().keepIn(kept);
          }
        },
      ),
    ],
    child: Scaffold(
      body: SafeArea(
        child: BlocBuilder<EditCubit, EditState>(
          buildWhen: (before, now) => before is! EditReady || now is! EditReady,
          builder: (context, state) => switch (state) {
            EditOpening() => _EditMessage(title: context.l10n.editOpening),
            EditUnavailable(hindrance: EditHindrance.notHere) => _EditMessage(
              title: context.l10n.editNotHere,
              text: context.l10n.editNotHereText,
            ),
            EditUnavailable(hindrance: EditHindrance.broken) => _EditMessage(
              title: context.l10n.editBroken,
              text: context.l10n.editBrokenText,
            ),
            EditReady() => const EditBoard(),
          },
        ),
      ),
    ),
  );
}

String _wordsFor(AppLocalizations l10n, EditNotice notice) {
  final track = notice.track;
  return switch (notice.kind) {
    EditNoticeKind.unread => l10n.editUnread,
    EditNoticeKind.unkept => l10n.editUnkept,
    EditNoticeKind.noFile => l10n.editNoFile,
    EditNoticeKind.nothingHere => l10n.editNothingHere(track),
    EditNoticeKind.nothingPlayed => l10n.editNothingPlayed(track),
    EditNoticeKind.dryNeedsConsole => l10n.editDryNeedsConsole(track),
    EditNoticeKind.dryBusy => l10n.editDryBusy(track),
    EditNoticeKind.dryGone => l10n.editDryGone(track),
    EditNoticeKind.drySpace => l10n.editSoundNoRoom(track),
    EditNoticeKind.pedalsFailed => l10n.editPedalsFailed(track),
    EditNoticeKind.pedalsConsoleSpace => l10n.editPedalsConsoleSpace(track),
  };
}

/// In place of the take, with the way back.
class const _EditMessage({required final String title, final String text = ''})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            context.isWide ? context.spacing.page : context.spacing.pagePhone,
            scale(14),
            0,
            0,
          ),
          child: const EditBack(),
        ),
        Expanded(
          child: Center(
            child: Semantics(
              liveRegion: true,
              child: Padding(
                padding: EdgeInsets.all(scale(24)),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: scale(10),
                  children: [
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    if (text.isNotEmpty)
                      ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: scale(420)),
                        child: Text(
                          text,
                          textAlign: TextAlign.center,
                          style: context.type.label.copyWith(
                            color: context.colors.sub,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The way back to the takes. The page can be the first one that opens.
class const EditBack({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => CompanionButton.icon(
    icon: CompanionIcons.back,
    label: context.l10n.takesBack,
    onPressed: () => const TakesRoute().go(context),
  );
}
