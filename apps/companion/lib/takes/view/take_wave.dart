import 'dart:typed_data';

import 'package:companion/edit/grid/track_rows.dart' show trackColor;
import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/cubit/balance_cubit.dart';
import 'package:companion/takes/cubit/listening_cubit.dart';
import 'package:companion/takes/cubit/takes_cubit.dart';
import 'package:companion/takes/cubit/trim_cubit.dart';
import 'package:companion/takes/view/seek_wave.dart';
import 'package:companion/takes/view/take_text.dart';
import 'package:companion/takes/view/trim_end.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The picture of a take with what is heard now on it, and its ends to trim it.
/// A tap plays from there, and so does the end of a drag.
class const TakeWave({
  required final Take take,

  /// Plays from a place in what is heard of the take. Null when it cannot be
  /// played now.
  required final void Function([Duration from])? onListen,

  /// The room at both sides of the picture.
  required final double inset,
  super.key,
}) extends StatefulWidget {
  @override
  State<TakeWave> createState() => _TakeWaveState();
}

class _TakeWaveState extends State<TakeWave> {
  late final ValueNotifier<double?> _heard = ValueNotifier(
    _lineOf(context.read<ListeningCubit>().state),
  );

  Take get _take => widget.take;

  @override
  void dispose() {
    _heard.dispose();
    super.dispose();
  }

  double _placeOf(Duration position) => _take.length == Duration.zero
      ? 0
      : ((_take.trimStart + position).inMicroseconds /
                _take.length.inMicroseconds)
            .clamp(0, 1);

  Duration _positionAt(double place) {
    final position = _take.length * place - _take.trimStart;
    return position < Duration.zero
        ? Duration.zero
        : position > _take.heardLength
        ? _take.heardLength
        : position;
  }

  double? _lineOf(ListeningState state) =>
      state.isOn || state.position > Duration.zero
      ? _placeOf(state.position)
      : null;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final picture = context.select<ListeningCubit, Uint8List?>(
      (cubit) => cubit.state.picture,
    );
    final wait = context.select<ListeningCubit, PictureWait?>(
      (cubit) => cubit.state.pictureWait,
    );
    final hasTracks = context.select<BalanceCubit, bool>(
      (cubit) => cubit.state.pictures?.isNotEmpty ?? false,
    );
    // The line is as exact as the player. This is for the hand and the reader.
    final heard = context.select<ListeningCubit, int>(
      (cubit) => cubit.state.position.inSeconds,
    );
    final listen = widget.onListen;
    return BlocListener<ListeningCubit, ListeningState>(
      listener: (context, state) => _heard.value = _lineOf(state),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            // The grips are a little higher than the picture.
            padding: EdgeInsets.symmetric(
              horizontal: widget.inset,
              vertical: 4,
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (picture == null && !hasTracks) _NoPicture(wait),
                SeekWave(
                  heard: _heard,
                  place: _placeOf(Duration(seconds: heard)),
                  textAt: (place) => l10n.takesPosition(
                    timeText(_positionAt(place)),
                    timeText(_take.heardLength),
                  ),
                  onSeek: listen == null
                      ? null
                      : (place) => listen(_positionAt(place)),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [_Picture(picture), const _TrimmedAway()],
                  ),
                ),
              ],
            ),
          ),
          _TrimEnds(inset: widget.inset),
        ],
      ),
    );
  }
}

/// The tracks on top of each other in their colours, or the [picture] of the
/// console as long as they are not here.
class const _Picture(final Uint8List? picture) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final state = context.watch<BalanceCubit>().state;
    if (state case BalanceState(:final take?, :final pictures?, :final balance)
        when pictures.isNotEmpty) {
      final tracks = [
        for (var track = 0; track < pictures.length; track++)
          (
            color: trackColor(context, take, track),
            peaks: pictures[track],
            gain: state.gainOf(track),
          ),
      ];
      return StackedWave(
        version: (pictures, balance),
        cuts: [
          for (final part in take.parts.skip(1))
            take.columns[part.from].start / take.frames,
        ],
        sharesAt: (at) => [
          for (final (:color, :peaks, :gain) in tracks)
            (color: color, loudness: peakAt(peaks, at) * gain),
        ],
      );
    }
    final picture = this.picture;
    return picture == null
        ? const SizedBox.shrink()
        : StackedWave(
            version: picture,
            sharesAt: (at) => [
              (color: colors.sub, loudness: peakAt(picture, at)),
            ],
          );
  }
}

/// Over what is not played.
class const _TrimmedAway() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final trim = context.watch<TrimCubit>().state;
    if (trim == null) return const SizedBox.shrink();
    final shade = ColoredBox(color: context.colors.well.withValues(alpha: .82));
    return Stack(
      fit: StackFit.expand,
      children: [
        FractionallySizedBox(
          alignment: Alignment.centerLeft,
          widthFactor: trim.from,
          child: shade,
        ),
        FractionallySizedBox(
          alignment: Alignment.centerRight,
          widthFactor: 1 - trim.to,
          child: shade,
        ),
      ],
    );
  }
}

class const _TrimEnds({required final double inset}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.watch<TrimCubit>();
    final trim = cubit.state;
    if (trim == null) return const SizedBox.shrink();
    String textAt(double place) => timeText(trim.timeAt(place));
    return Stack(
      fit: StackFit.expand,
      children: [
        TrimEnd(
          value: trim.from,
          isStart: true,
          inset: inset,
          label: l10n.takesStartsAt,
          textAt: textAt,
          onChanged: cubit.turnStart,
          onEnd: cubit.release,
        ),
        TrimEnd(
          value: trim.to,
          isStart: false,
          inset: inset,
          label: l10n.takesEndsAt,
          textAt: textAt,
          onChanged: cubit.turnEnd,
          onEnd: cubit.release,
        ),
      ],
    );
  }
}

/// The place of the picture, and why it is empty.
class const _NoPicture(final PictureWait? wait) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: context.colors.emptySquare,
      borderRadius: BorderRadius.circular(context.spacing.tileCorner),
    ),
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          wait?.text(context.l10n) ?? '',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(color: context.colors.sub),
        ),
      ),
    ),
  );
}
