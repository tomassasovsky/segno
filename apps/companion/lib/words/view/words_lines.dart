import 'dart:math' as math;

import 'package:companion/l10n/l10n.dart';
import 'package:companion/words/cubit/words_cubit.dart';
import 'package:companion/words/words_place.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// How long the next line takes to become the white one.
const Duration _change = Duration(milliseconds: 200);

typedef _Shown = ({
  String song,
  int part,
  String name,
  List<String> lines,
  int line,
  bool isByHand,
  String? after,
});

/// The lines of the part, the one that is sung in white, and under them the
/// first line of the next part.
class const WordsLines({super.key}) extends StatelessWidget {
  static _Shown _shown(WordsState state) {
    final WordsState(:song, :part, :place) = state;
    final lines = part.lines;
    final isStaying = place.isStaying && place.goingTo == null;
    return (
      song: song!.id,
      part: place.part,
      name: part.name,
      lines: lines,
      line: place.line,
      isByHand: state.isByHand,
      after: isStaying && lines.isNotEmpty
          ? null
          : state.nextPart?.lines.firstOrNull,
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<WordsCubit>().state;
    final shown = _shown(state);
    return _Lines(
      // A new part begins at its top.
      key: ValueKey((shown.song, shown.part)),
      shown: shown,
      size: _sizeOf(context) * state.size,
    );
  }

  static double _sizeOf(BuildContext context) {
    final Size(:width, :height) = MediaQuery.sizeOf(context);
    return context.isWide
        ? (width * .045).clamp(24, 76)
        : math.min(width * .076, height * .046).clamp(26, 60);
  }
}

class const _Lines({
  required final _Shown shown,
  required final double size,
  super.key,
}) extends StatefulWidget {
  @override
  State<_Lines> createState() => _LinesState();
}

class _LinesState extends State<_Lines> {
  final GlobalKey _sung = GlobalKey();

  @override
  void initState() {
    super.initState();
    _bringSoon();
  }

  @override
  void didUpdateWidget(_Lines oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.shown.line != widget.shown.line ||
        oldWidget.size != widget.size) {
      _bringSoon();
    }
  }

  void _bringSoon() =>
      WidgetsBinding.instance.addPostFrameCallback((_) => _bringIntoView());

  /// A long part does not fit. The line that is sung stays in the middle.
  void _bringIntoView() {
    final sung = _sung.currentContext;
    if (!mounted || sung == null) return;
    Scrollable.ensureVisible(
      sung,
      alignment: .5,
      duration: context.isStill ? Duration.zero : _change,
    );
  }

  @override
  Widget build(BuildContext context) {
    final _Shown(:name, :lines, :line, :isByHand, :after) = widget.shown;
    final colors = context.colors;
    final size = widget.size;
    final none = lines.isEmpty;
    final under = after ?? (none ? context.l10n.wordsNone : null);
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: constraints.maxHeight,
            minWidth: constraints.maxWidth,
          ),
          child: Padding(
            padding: EdgeInsets.only(left: context.scale(6)),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: size * .34,
              children: [
                if (none)
                  _Line(name, color: colors.ink, size: size * 1.5)
                else
                  for (final (index, text) in lines.indexed)
                    _Line(
                      text,
                      key: index == line ? _sung : null,
                      size: size,
                      // By hand nobody knows which line it is.
                      color: isByHand || index == line
                          ? colors.ink
                          : index < line
                          ? const Color(0xFF3A3A44)
                          : colors.dim,
                    ),
                if (under != null)
                  Padding(
                    padding: EdgeInsets.only(top: size * .39),
                    child: _Line(under, size: size * .56, color: colors.off),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class const _Line(
  final String text, {
  required final double size,
  required final Color color,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => AnimatedDefaultTextStyle(
    duration: context.isStill ? Duration.zero : _change,
    curve: Curves.ease,
    style: Theme.of(context).textTheme.headlineSmall!
        .copyWith(color: color, fontSize: size, height: 1.14, letterSpacing: 0),
    child: Text(text),
  );
}
