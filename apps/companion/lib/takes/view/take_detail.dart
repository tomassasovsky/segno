import 'dart:async';

import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/balance/balance_section.dart';
import 'package:companion/takes/cubit/balance_cubit.dart';
import 'package:companion/takes/cubit/listening_cubit.dart';
import 'package:companion/takes/cubit/takes_cubit.dart';
import 'package:companion/takes/cubit/trim_cubit.dart';
import 'package:companion/takes/send/send_dialog.dart';
import 'package:companion/takes/view/take_notes.dart';
import 'package:companion/takes/view/take_text.dart';
import 'package:companion/takes/view/take_wave.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:takes_repository/takes_repository.dart';

/// One take: its picture, and the buttons that play and edit it. It has the key
/// of its take, so that another take starts anew.
class const TakeDetail({
  required final Take take,

  /// Opens the take to change it, once every track of it is here.
  required final VoidCallback onEdit,

  /// Gets every track of it, and stays here.
  required final VoidCallback onDownload,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => MultiBlocProvider(
    providers: [
      BlocProvider(
        create: (context) => ListeningCubit(
          console: context.read<ConsoleRepository>(),
          takes: context.read<TakesRepository>(),
          edits: context.read<EditRepository>(),
          takeId: take.id,
        ),
      ),
      BlocProvider(
        create: (context) =>
            TrimCubit(takes: context.read<TakesRepository>(), takeId: take.id),
      ),
      BlocProvider(
        create: (context) => BalanceCubit(
          takes: context.read<TakesRepository>(),
          edits: context.read<EditRepository>(),
          takeId: take.id,
        ),
      ),
    ],
    child: TakeDetailView(take: take, onEdit: onEdit, onDownload: onDownload),
  );
}

class const TakeDetailView({
  required final Take take,
  required final VoidCallback onEdit,
  required final VoidCallback onDownload,
  super.key,
}) extends StatefulWidget {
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

  void _listen([Duration from = Duration.zero]) {
    // A newer take does not come in its place now.
    context.read<TakesCubit>().open(widget.take);
    unawaited(
      context.read<ListeningCubit>().listen(
        name: widget.take.name,
        at: widget.take.at,
        from: from,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final take = widget.take;
    final scale = context.scale;
    final wide = context.isWide;
    final isThere = context.select<TakesCubit, bool>(
      (cubit) => cubit.state.link == ConsoleLinkStatus.online,
    );
    final canListen = take.here != null || isThere;
    final onEdit = take.canHaveTracks ? widget.onEdit : null;
    final side = EdgeInsets.symmetric(horizontal: scale(wide ? 32 : 16));
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _TakeHeader(
            take: take,
            send: CompanionButton(
              label: l10n.takesSend,
              icon: CompanionIcons.send,
              onPressed: () => unawaited(showSendDialog(context, take)),
            ),
            actions: [
              CompanionButton(
                label: l10n.takesEdit,
                icon: CompanionIcons.edit,
                onPressed: onEdit,
              ),
              _ListenButton(onListen: canListen ? _listen : null),
            ],
          ),
          SizedBox(
            height:
                8 +
                (wide
                    ? (MediaQuery.heightOf(context) * .322).clamp(150, 330)
                    : 180),
            child: TakeWave(
              take: take,
              onListen: canListen ? _listen : null,
              inset: scale(wide ? 32 : 22),
            ),
          ),
          if (wide) Padding(padding: side, child: const _PartNames()),
          Padding(
            padding: side.add(EdgeInsets.only(top: scale(12))),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: scale(12),
              runSpacing: scale(4),
              children: [
                _Position(take: take),
                const _TrimText(),
              ],
            ),
          ),
          Padding(
            padding: side.add(EdgeInsets.only(top: scale(12))),
            child: TakeNotes(take: take, canListen: canListen),
          ),
          Padding(
            padding: side.add(EdgeInsets.only(top: scale(14), bottom: 26)),
            child: BalanceSection(
              onDownload:
                  take.here == TakeFiles.everyTrack || !take.canHaveTracks
                  ? null
                  : widget.onDownload,
            ),
          ),
        ],
      ),
    );
  }
}

/// The letters of the parts, each under its own.
class const _PartNames() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final take = context.select<BalanceCubit, TakeEdit?>(
      (cubit) => cubit.state.take,
    );
    if (take == null) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(top: context.scale(4)),
      child: Row(
        children: [
          for (final part in take.parts)
            Expanded(
              flex: take.columns
                  .sublist(part.from, part.to)
                  .fold(0, (frames, column) => frames + column.length),
              child: Text(
                part.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.type.caption.copyWith(color: context.colors.dim),
              ),
            ),
        ],
      ),
    );
  }
}

/// How to trim it, and what is left of it now.
class const _TrimText() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final trim = context.watch<TrimCubit>().state;
    if (trim == null) return const SizedBox.shrink();
    final text = context.l10n.takesTrim(
      timeText(trim.timeAt(trim.from)),
      timeText(trim.timeAt(trim.to)),
    );
    // The times are after the dot in every language.
    final times = text.lastIndexOf('·') + 1;
    return Text.rich(
      TextSpan(
        text: text.substring(0, times),
        children: [
          TextSpan(
            text: text.substring(times),
            style: TextStyle(
              color: context.colors.ink,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: context.colors.sub,
        fontFeatures: const [FontFeature.tabularFigures()],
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

  /// Always beside the name.
  final Widget? send,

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
              ?send,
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
