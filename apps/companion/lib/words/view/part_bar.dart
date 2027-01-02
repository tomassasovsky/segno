import 'package:companion/l10n/l10n.dart';
import 'package:companion/words/cubit/words_cubit.dart';
import 'package:companion/words/words_place.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:songs_repository/songs_repository.dart';

/// The parts of the song, each as wide as it is long, which fill as they are
/// sung. A tap goes there.
class const PartBar({
  /// The time that the place in the song is on, in µs.
  required final ValueGetter<int> now,
  super.key,
}) extends StatefulWidget {
  @override
  State<PartBar> createState() => _PartBarState();
}

class _PartBarState extends State<PartBar> with SingleTickerProviderStateMixin {
  /// How much of the part has been sung.
  final ValueNotifier<double> _progress = ValueNotifier(0);
  late final Ticker _ticker = createTicker((_) => _move());
  late final WordsCubit _words = context.read<WordsCubit>();
  bool _still = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = context.isStill;
    _run(_words.state.place);
  }

  void _run(WordsPlace place) {
    final runs = place.span != null && !_still;
    if (runs && !_ticker.isActive) {
      _ticker.start();
    } else if (!runs) {
      _ticker.stop();
    }
    _move();
  }

  void _move() => _progress.value = _words.state.place.progressAt(widget.now());

  @override
  void dispose() {
    _ticker.dispose();
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final wide = context.isWide;
    final gap = context.scale(wide ? 5 : 3);
    return BlocListener<WordsCubit, WordsState>(
      listenWhen: (previous, current) => previous.place != current.place,
      listener: (context, state) => _run(state.place),
      child: BlocSelector<WordsCubit, WordsState, (Song?, int)>(
        selector: (state) => (state.song, state.place.part),
        builder: (context, shown) {
          final (song, current) = shown;
          // The page takes this away then, a moment later.
          if (song == null) return const SizedBox.shrink();
          return Padding(
            padding: wide
                ? EdgeInsets.fromLTRB(
                    context.scale(6),
                    context.scale(6),
                    context.scale(6),
                    0,
                  )
                : const EdgeInsets.fromLTRB(4, 4, 4, 0),
            child: Stack(
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: gap,
                  children: [
                    for (final (index, part) in song.parts.indexed)
                      Expanded(
                        flex: part.bars,
                        child: _Part(
                          part: part,
                          isCurrent: index == current,
                          isSung: index < current,
                          progress: index == current ? _progress : null,
                          onTap: () => _words.goTo(index),
                        ),
                      ),
                  ],
                ),
                // Only one name fits on a phone. It may be wider than its
                // part.
                if (!wide)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: ExcludeSemantics(
                        child: CustomSingleChildLayout(
                          delegate: _UnderPart(
                            bars: [for (final part in song.parts) part.bars],
                            part: current,
                            gap: gap,
                          ),
                          child: Text(
                            song.parts[current].name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.type.caption.copyWith(
                              color: context.colors.ink,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class const _Part({
  required final SongPart part,
  required final bool isCurrent,
  required final bool isSung,

  /// Only of the current part.
  required final ValueListenable<double>? progress,
  required final VoidCallback onTap,
}) extends StatelessWidget {
  static const Color _otherName = Color(0xFF6B6B75);

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final scale = context.scale;
    return CompanionTap(
      onTap: onTap,
      label: context.l10n.wordsGoTo(part.name),
      selected: isCurrent,
      radius: scale(4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        spacing: scale(7),
        children: [
          RepaintBoundary(
            child: CustomPaint(
              size: Size(double.infinity, scale(3)),
              painter: PartLinePainter(
                progress: progress ?? AlwaysStoppedAnimation(isSung ? 1 : 0),
                fill: colors.ink,
                ground: colors.faderWell,
              ),
            ),
          ),
          // On a phone the name lies over all parts.
          if (!context.isWide)
            const SizedBox(height: 18)
          else
            Text(
              part.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.type.small.copyWith(
                color: isCurrent ? colors.ink : _otherName,
                fontWeight: FontWeight.w700,
              ),
            ),
        ],
      ),
    );
  }
}

/// Puts the name of a part under its line, and moves it to the left where it
/// would leave the screen.
class _UnderPart extends SingleChildLayoutDelegate {
  new({required this.bars, required this.part, required this.gap});

  static const double _top = 17;

  final List<int> bars;
  final int part;
  final double gap;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    int sum(Iterable<int> of) => of.fold(0, (sum, bars) => sum + bars);
    final room = size.width - gap * (bars.length - 1);
    final left = room * sum(bars.take(part)) / sum(bars) + gap * part;
    return Offset(clampDouble(left, 0, size.width - childSize.width), _top);
  }

  @override
  bool shouldRelayout(_UnderPart oldDelegate) =>
      part != oldDelegate.part ||
      gap != oldDelegate.gap ||
      !listEquals(bars, oldDelegate.bars);
}

@visibleForTesting
class PartLinePainter extends CustomPainter {
  new({required this.progress, required this.fill, required this.ground})
    : super(repaint: progress);

  /// How much of the line is filled, from 0 to 1.
  final ValueListenable<double> progress;
  final Color fill;
  final Color ground;

  @override
  void paint(Canvas canvas, Size size) {
    final line = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(size.height),
    );
    canvas
      ..drawRRect(line, Paint()..color = ground)
      ..save()
      ..clipRect(Rect.fromLTWH(0, 0, size.width * progress.value, size.height))
      ..drawRRect(line, Paint()..color = fill)
      ..restore();
  }

  @override
  bool shouldRepaint(PartLinePainter oldDelegate) =>
      progress != oldDelegate.progress ||
      fill != oldDelegate.fill ||
      ground != oldDelegate.ground;
}
