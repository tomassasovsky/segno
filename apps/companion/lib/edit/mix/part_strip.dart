import 'dart:async';
import 'dart:math' as math;

import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/cubit/playhead_cubit.dart';
import 'package:companion/edit/edit_text.dart';
import 'package:companion/edit/grid/edit_playhead.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The parts of the song beside each other, each as wide as it is long. A tap
/// goes there.
class const PartStrip({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final edit = context.select<EditCubit, TakeEdit>(
      (cubit) => (cubit.state as EditReady).edit,
    );
    return SizedBox(
      height: math.max(
        context.scale(46),
        MediaQuery.textScalerOf(context).scale(context.scale(24)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) =>
            _Parts(edit: edit, width: constraints.maxWidth),
      ),
    );
  }
}

class const _Parts({required final TakeEdit edit, required final double width})
    extends StatefulWidget {
  @override
  State<_Parts> createState() => _PartsState();
}

class _PartsState extends State<_Parts> {
  static const double _narrowest = 44;

  final ScrollController _scroll = ScrollController();

  /// The parts, and where each is.
  List<({EditPart part, double left, double width})> _places = const [];
  double _end = 0;

  double get _gap => context.isWide ? 5 : 3;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _place() {
    final parts = widget.edit.parts;
    final room = widget.width - _gap * (parts.length - 1);
    final count = widget.edit.columns.length;
    var left = 0.0;
    _places = [
      for (final part in parts)
        if (math.max(_narrowest, room * part.length / count) case final width)
          (
            part: part,
            left: (left += width + _gap) - width - _gap,
            width: width,
          ),
    ];
    _end = left - _gap;
  }

  double _xAt(double column) {
    final (:part, :left, :width) = _places.lastWhere(
      (place) => place.part.from <= column,
    );
    final into = (column - part.from) / part.length;
    return left + math.min<double>(into, 1) * width;
  }

  /// Keeps the music in sight, when there are more parts than fit.
  void _follow(BuildContext context, double column) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    if (position.maxScrollExtent == 0 || position.isScrollingNotifier.value) {
      return;
    }
    final x = _xAt(column);
    if (x >= position.pixels && x <= position.pixels + widget.width - 30) {
      return;
    }
    _scroll.jumpTo((x - 40).clamp(0, position.maxScrollExtent));
  }

  void _goTo(int column) {
    final cubit = context.read<EditCubit>();
    if ((cubit.state as EditReady).isPlaying) {
      unawaited(cubit.play(from: column.toDouble()));
    } else {
      context.read<PlayheadCubit>().goTo(column.toDouble());
      cubit.hearNext(column.toDouble());
    }
  }

  @override
  Widget build(BuildContext context) {
    _place();
    return BlocListener<PlayheadCubit, double>(
      listener: _follow,
      child: SingleChildScrollView(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: math.max(_end, widget.width),
          child: Stack(
            children: [
              for (final (:part, :left, :width) in _places)
                Positioned(
                  left: left,
                  width: width,
                  top: 0,
                  bottom: 0,
                  child: CompanionTap(
                    onTap: () => _goTo(part.from),
                    label: partText(context.l10n, part),
                    radius: context.scale(9),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: context.scale(context.isWide ? 10 : 5),
                        ),
                        child: Text(
                          part.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.type.button.copyWith(
                            fontSize: context.scale(context.isWide ? 15 : 13),
                            color: context.colors.label,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              Positioned.fill(
                child: EditPlayhead(
                  at: (column) => _xAt(column) / math.max(_end, widget.width),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
