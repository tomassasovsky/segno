import 'dart:async';

import 'package:companion/app/router/routes.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/cubit/download_cubit.dart';
import 'package:companion/takes/cubit/listening_cubit.dart';
import 'package:companion/takes/cubit/takes_cubit.dart';
import 'package:companion/takes/view/take_notes.dart';
import 'package:companion/takes/view/take_text.dart';
import 'package:companion/takes/view/take_wave.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:takes_repository/takes_repository.dart';

/// One take: its picture, and the buttons that play and edit it. It has the key
/// of its take, so that another take starts anew.
class const TakeDetail({required final Take take, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) => ListeningCubit(
      console: context.read<ConsoleRepository>(),
      takes: context.read<TakesRepository>(),
      edits: context.read<EditRepository>(),
      takeId: take.id,
    ),
    child: TakeDetailView(take: take),
  );
}

class const TakeDetailView({required final Take take, super.key})
    extends StatefulWidget {
  @override
  State<TakeDetailView> createState() => _TakeDetailViewState();
}

class _TakeDetailViewState extends State<TakeDetailView> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Another tab or Edit shows. The page stays, its sound does not.
    if (!TickerMode.valuesOf(context).enabled) {
      unawaited(context.read<ListeningCubit>().leave());
    }
  }

  void _listen([Duration from = Duration.zero]) => unawaited(
    context.read<ListeningCubit>().listen(
      name: widget.take.name,
      at: widget.take.at,
      from: from,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final take = widget.take;
    final scale = context.scale;
    final wide = context.isWide;
    final isThere = context.select<TakesCubit, bool>(
      (cubit) => cubit.state.link == ConsoleLinkStatus.online,
    );
    final canListen = take.here != null || isThere;
    final side = scale(wide ? 32 : 16);
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _TakeHeader(
            take: take,
            actions: [
              _EditButton(take: take),
              _ListenButton(onListen: canListen ? _listen : null),
            ],
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(side, scale(4), side, 0),
            child: SizedBox(
              height: wide
                  ? (MediaQuery.heightOf(context) * .33).clamp(150, 330)
                  : 180,
              child: TakeWave(take: take, onListen: canListen ? _listen : null),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(side, scale(12), side, scale(20)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: scale(12),
              children: [
                _Position(take: take),
                TakeNotes(take: take, canListen: canListen),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// In place of a take that is nowhere any more.
class const TakeGone({required final Take take, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _TakeHeader(take: take),
      Padding(
        padding: EdgeInsets.symmetric(
          horizontal: context.scale(context.isWide ? 20 : 16),
          vertical: context.scale(8),
        ),
        child: TakeNote(context.l10n.takesGone),
      ),
    ],
  );
}

class const _TakeHeader({
  required final Take take,

  /// Beside the name, or under it on a phone.
  final List<Widget> actions = const [],
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final wide = context.isWide;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        scale(wide ? 20 : 12),
        scale(wide ? 28 : 10),
        scale(wide ? 20 : 12),
        scale(wide ? 12 : 10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: scale(10),
        children: [
          Row(
            spacing: scale(10),
            children: [
              if (!wide)
                CompanionButton.icon(
                  icon: CompanionIcons.back,
                  label: l10n.takesBack,
                  onPressed: context.read<TakesCubit>().back,
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        take.name,
                        maxLines: wide ? 1 : 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.headlineSmall
                            ?.copyWith(fontSize: wide ? null : scale(20)),
                      ),
                    ),
                    Text(
                      takeFacts(l10n, take, now: DateTime.now()),
                      style: context.type.small.copyWith(
                        color: context.colors.dim,
                      ),
                    ),
                  ],
                ),
              ),
              if (wide) ...actions,
            ],
          ),
          if (!wide && actions.isNotEmpty)
            Wrap(spacing: scale(10), runSpacing: scale(10), children: actions),
        ],
      ),
    );
  }
}

/// Opens the take to change it. That takes every track of it, so it gets them
/// first.
class const _EditButton({required final Take take}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (take.here == TakeFiles.everyTrack) {
      return CompanionButton(
        label: l10n.takesEdit,
        icon: CompanionIcons.edit,
        onPressed: () => EditRoute(takeId: take.id).go(context),
      );
    }
    final isThere = context.select<TakesCubit, bool>(
      (cubit) => cubit.state.link == ConsoleLinkStatus.online,
    );
    final isComing = context.select<DownloadCubit, bool>(
      (cubit) =>
          cubit.state.isComing(take.id) &&
          cubit.state.of(take.id)?.files == TakeFiles.everyTrack,
    );
    final canGet = isThere && !isComing && take.stems == StemsStatus.ready;
    return CompanionButton(
      label: l10n.takesDownload,
      icon: CompanionIcons.download,
      onPressed: canGet
          ? () => unawaited(
              context.read<DownloadCubit>().getTracks(
                take.id,
                name: take.name,
                at: take.at,
              ),
            )
          : null,
    );
  }
}

class const _ListenButton({
  required final void Function([Duration from])? onListen,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final listening = context.read<ListeningCubit>();
    final isOn = context.select<ListeningCubit, bool>(
      (cubit) => cubit.state.isOn,
    );
    return CompanionPlayButton(
      playing: isOn,
      label: isOn ? l10n.stop : l10n.takesListen,
      onPressed: isOn
          ? () => unawaited(listening.stop())
          : switch (onListen) {
              // It goes on from where it was stopped.
              final listen? => () => listen(listening.state.position),
              null => null,
            },
    );
  }
}

/// What is heard now. It changes once a second.
class const _Position({required final Take take}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final at = context.select<ListeningCubit, int>(
      (cubit) => cubit.state.position.inSeconds,
    );
    return Text(
      context.l10n.takesPosition(
        timeText(Duration(seconds: at)),
        timeText(take.heardLength),
      ),
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: context.colors.sub,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}
