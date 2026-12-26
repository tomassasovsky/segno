import 'dart:typed_data';

import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/cubit/listening_cubit.dart';
import 'package:companion/takes/cubit/takes_cubit.dart';
import 'package:companion/takes/view/take_text.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The picture of a take with what is heard now on it. A tap plays from there,
/// and so does the end of a drag.
class const TakeWave({
  required final Take take,

  /// Plays from a place in what is heard of the take. Null when it cannot be
  /// played now.
  required final void Function([Duration from])? onListen,
  super.key,
}) extends StatefulWidget {
  @override
  State<TakeWave> createState() => _TakeWaveState();
}

class _TakeWaveState extends State<TakeWave> {
  final ValueNotifier<double?> _head = ValueNotifier(null);

  /// Where a finger has it, 0 to 1.
  double? _held;

  Take get _take => widget.take;

  @override
  void dispose() {
    _head.dispose();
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

  void _follow(ListeningState state) {
    if (_held != null) return;
    _head.value = state.isOn || state.position > Duration.zero
        ? _placeOf(state.position)
        : null;
  }

  void _turn(double place) {
    setState(() => _held = place);
    _head.value = place;
  }

  void _let() {
    if (!mounted) return;
    final held = _held;
    setState(() => _held = null);
    if (held != null) widget.onListen?.call(_positionAt(held));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    final picture = context.select<ListeningCubit, Uint8List?>(
      (cubit) => cubit.state.picture,
    );
    final wait = context.select<ListeningCubit, PictureWait?>(
      (cubit) => cubit.state.pictureWait,
    );
    // The line is as exact as the player. This is for the hand and the reader.
    final heard = context.select<ListeningCubit, int>(
      (cubit) => cubit.state.position.inSeconds,
    );
    final place = _held ?? _placeOf(Duration(seconds: heard));
    final listen = widget.onListen;
    String textAt(double place) => l10n.takesPosition(
      timeText(_positionAt(place)),
      timeText(_take.heardLength),
    );
    return BlocListener<ListeningCubit, ListeningState>(
      listener: (context, state) => _follow(state),
      child: LayoutBuilder(
        builder: (context, constraints) => Stack(
          fit: StackFit.expand,
          children: [
            if (picture == null) _NoPicture(wait),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTapUp: listen == null
                  ? null
                  : (details) => listen(
                      _positionAt(
                        details.localPosition.dx / constraints.maxWidth,
                      ),
                    ),
              child: CompanionDrag(
                axis: Axis.horizontal,
                value: place,
                label: l10n.takesPlace,
                text: textAt(place),
                textAt: textAt,
                onChanged: listen == null ? null : _turn,
                onEnd: _let,
                builder: (context, {required held}) => Stack(
                  fit: StackFit.expand,
                  children: [
                    if (picture != null)
                      StackedWave(
                        version: picture,
                        sharesAt: (at) => [
                          (color: colors.sub, loudness: peakAt(picture, at)),
                        ],
                      ),
                    Playhead(position: _head),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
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
