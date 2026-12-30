import 'dart:async';
import 'dart:typed_data';

import 'package:companion/edit/edit_places.dart';
import 'package:companion/edit/edit_text.dart' show framesText;
import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/balance/balance_section.dart';
import 'package:companion/takes/balance/track_faders.dart';
import 'package:companion/takes/cubit/balance_cubit.dart';
import 'package:companion/takes/cubit/edited_cubit.dart';
import 'package:companion/takes/cubit/listening_cubit.dart';
import 'package:companion/takes/cubit/takes_cubit.dart';
import 'package:companion/takes/cubit/trim_cubit.dart';
import 'package:companion/takes/edited_loudness.dart';
import 'package:companion/takes/send/send_dialog.dart';
import 'package:companion/takes/view/edited_wave.dart';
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
      BlocProvider(
        create: (context) => EditedCubit(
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
  bool? _isShown;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final isShown = TickerMode.valuesOf(context).enabled;
    // What build selects from the cubits ends up here too.
    if (isShown == _isShown) return;
    _isShown = isShown;
    final edited = context.read<EditedCubit>();
    if (isShown) {
      // Back from Edit, maybe.
      unawaited(edited.refresh());
    } else {
      // Another tab or Edit shows. The page stays, its sound does not.
      unawaited(context.read<ListeningCubit>().leave());
      unawaited(edited.stop());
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

  void _choose({required bool edited}) {
    unawaited(context.read<ListeningCubit>().leave());
    unawaited(context.read<EditedCubit>().choose(edited: edited));
  }

  void _send(TakeEdit? edit) {
    final l10n = context.l10n;
    final take = widget.take;
    unawaited(
      showSendDialog(
        context,
        takeId: take.id,
        name: take.name,
        at: take.at,
        songText: edit == null
            ? songText(l10n, take)
            : l10n.takesSendEdited(framesText(edit, edit.length)),
        here: take.here,
        edit: edit,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final take = widget.take;
    final scale = context.scale;
    final wide = context.isWide;
    final hasEdit = context.select<EditedCubit, bool>(
      (cubit) => cubit.state.edit != null,
    );
    final edit = context.select<EditedCubit, TakeEdit?>(
      (cubit) => cubit.state.shown,
    );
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
              onPressed: () => _send(edit),
            ),
            actions: [
              CompanionButton(
                label: l10n.takesEdit,
                icon: CompanionIcons.edit,
                onPressed: onEdit,
              ),
              if (edit == null)
                _ListenButton(onListen: canListen ? _listen : null)
              else
                const _ListenEditedButton(),
            ],
          ),
          if (hasEdit)
            Padding(
              padding: side.add(EdgeInsets.only(bottom: scale(12))),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: CompanionSegmented<bool>(
                  segments: {true: l10n.takesEdited, false: l10n.takesAsPlayed},
                  selected: edit != null,
                  onSelected: (edited) => _choose(edited: edited),
                ),
              ),
            ),
          SizedBox(
            height:
                8 +
                (wide
                    ? (MediaQuery.heightOf(context) * .322).clamp(150, 330)
                    : 180),
            child: edit == null
                ? TakeWave(
                    take: take,
                    onListen: canListen ? _listen : null,
                    inset: scale(wide ? 32 : 22),
                  )
                : Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: scale(wide ? 32 : 22),
                      vertical: 4,
                    ),
                    child: EditedWave(edit: edit),
                  ),
          ),
          if (wide) Padding(padding: side, child: _PartNames(edit)),
          Padding(
            padding: side.add(EdgeInsets.only(top: scale(12))),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: scale(12),
              runSpacing: scale(4),
              children: edit == null
                  ? [_Position(take: take), const _TrimText()]
                  : [_EditedPosition(edit), const _NeverChanged()],
            ),
          ),
          Padding(
            padding: side.add(EdgeInsets.only(top: scale(12))),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const _EditedNote(),
                if (edit == null) TakeNotes(take: take, canListen: canListen),
              ],
            ),
          ),
          Padding(
            padding: side.add(EdgeInsets.only(top: scale(14), bottom: 26)),
            child: edit == null
                ? BalanceSection(
                    listened: take,
                    onDownload:
                        take.here == TakeFiles.everyTrack || !take.canHaveTracks
                        ? null
                        : widget.onDownload,
                  )
                : _EditedBalance(edit),
          ),
        ],
      ),
    );
  }
}

/// The names of the parts, each under its own: those of the edit, or the
/// letters of the take as it was played.
class const _PartNames(final TakeEdit? edit) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final take =
        edit ??
        context.select<BalanceCubit, TakeEdit?>((cubit) => cubit.state.take);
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

class const _ListenEditedButton() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final edited = context.read<EditedCubit>();
    final isPlaying = context.select<EditedCubit, bool>(
      (cubit) => cubit.state.isPlaying,
    );
    return CompanionPlayButton(
      playing: isPlaying,
      label: isPlaying ? l10n.stop : l10n.takesListen,
      onPressed: () => unawaited(
        isPlaying
            ? edited.stop()
            // It goes on from where it was stopped.
            : edited.play(from: edited.state.position),
      ),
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
    return _Quiet(
      context.l10n.takesPosition(
        timeText(Duration(seconds: at)),
        timeText(take.heardLength),
      ),
    );
  }
}

class const _EditedPosition(final TakeEdit edit) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final at = context.select<EditedCubit, int>(
      (cubit) => cubit.state.position.inSeconds,
    );
    return _Quiet(
      context.l10n.takesPosition(
        timeText(Duration(seconds: at)),
        framesText(edit, edit.length),
      ),
    );
  }
}

class const _NeverChanged() extends StatelessWidget {
  @override
  Widget build(BuildContext context) => _Quiet(context.l10n.takesNeverChanged);
}

/// A line under the picture.
class const _Quiet(final String text) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Text(
    text,
    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
      color: context.colors.sub,
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
  );
}

/// What went wrong with the edit.
class const _EditedNote() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final trouble = context.select<EditedCubit, EditedTrouble?>(
      (cubit) => cubit.state.trouble,
    );
    return switch (trouble) {
      EditedTrouble.unread => TakeNote(l10n.editUnread),
      EditedTrouble.unkept => TakeNote(l10n.editUnkept),
      EditedTrouble.noFile => TakeNote(l10n.editNoFile),
      null => const SizedBox.shrink(),
    };
  }
}

/// How loud each track of the edit is.
class const _EditedBalance(final TakeEdit edit) extends StatefulWidget {
  @override
  State<_EditedBalance> createState() => _EditedBalanceState();
}

class _EditedBalanceState extends State<_EditedBalance> {
  EditedLoudness? _loudness;
  List<Uint8List> _peaks = const [];

  /// The same ones as before while a finger turns a level: the faders begin
  /// anew with others.
  List<Uint8List> _peaksOf(EditedLoudness loudness) {
    if (loudness != _loudness) {
      _loudness = loudness;
      _peaks = [
        for (var track = 0; track < widget.edit.tracks.length; track++)
          loudness.peaksOf(track),
      ];
    }
    return _peaks;
  }

  @override
  Widget build(BuildContext context) {
    final edit = widget.edit;
    final cubit = context.read<EditedCubit>();
    final (isPlaying, dry) = context
        .select<EditedCubit, (bool, Map<int, EditPicture>)>(
          (cubit) => (cubit.state.isPlaying, cubit.state.dry),
        );
    final pictures = context.select<BalanceCubit, List<Uint8List>?>(
      (cubit) => cubit.state.pictures,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: context.scale(8),
      children: [
        const BalanceTitle(),
        TrackFaders(
          edit: edit,
          sounds: [
            // An edit that does not play has no place to show.
            if (isPlaying &&
                pictures != null &&
                pictures.length == edit.tracks.length)
              for (final (track, peaks) in _peaksOf(
                EditedLoudness(edit: edit, pictures: pictures, dry: dry),
              ).indexed)
                LoopSound(
                  peaks: peaks,
                  position: () => edit.placeOf(cubit.state.position),
                  isPlaying: isHeard(edit, track),
                  repeats: false,
                ),
          ],
          gains: [for (final track in edit.tracks) track.level],
          onChanged: cubit.turn,
          onEnd: () => unawaited(cubit.release()),
        ),
      ],
    );
  }
}
