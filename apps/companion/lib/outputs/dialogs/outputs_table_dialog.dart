import 'dart:math' as math;

import 'package:companion/common/cubit_dialog.dart';
import 'package:companion/common/dialog_scroll.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/outputs/cubit/outputs_cubit.dart';
import 'package:companion/outputs/view/source_look.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Everything that plays against every output. A tap on a square changes
/// whether that plays there.
class const OutputsTableDialog({super.key}) extends StatelessWidget {
  /// Opens it over the page, for as long as the console has outputs.
  static Future<void> show(BuildContext context) =>
      showCubitDialog<OutputsCubit, OutputsState>(
        context,
        const OutputsTableDialog(),
        staysWhile: (state) => state.hasOutputs,
      );

  @override
  Widget build(BuildContext context) => CompanionDialog(
    title: context.l10n.outputsTitle,
    closeLabel: context.l10n.close,
    scrolls: false,
    child: LayoutBuilder(
      builder: (context, room) => BlocBuilder<OutputsCubit, OutputsState>(
        builder: (context, state) => _Table(
          state: state,
          sizes: _Sizes.of(
            context,
            width: room.maxWidth,
            outputs: state.outputs.length,
          ),
        ),
      ),
    ),
  );
}

/// How wide the columns are. The squares get smaller where there are many
/// outputs, and where even the smallest need more room they scroll sideways.
class const _Sizes._({
  required final double name,
  required final double square,

  /// Whether a row has more squares than there is room for.
  required final bool scrolls,
  required final double height,
}) {
  factory of(
    BuildContext context, {
    required double width,
    required int outputs,
  }) {
    final scale = context.scale;
    final isWide = context.isWide;
    // Room for a name as “Vocal mic”, and for “Outputs” over a square, in the
    // player's size of letters.
    final letters = MediaQuery.textScalerOf(context).scale(1);
    final least = scale(64) * letters;
    // The names give way to a whole square.
    final names = math.min(
      scale(isWide ? 180 : 124) * letters,
      width - least - gap,
    );
    final room = width - names;
    final square = (room / math.max(outputs, 1) - gap).clamp(
      least,
      scale(isWide ? 136 : 84) * letters,
    );
    final squares = (square + gap) * outputs;
    return _Sizes._(
      name: width - math.min(squares, room),
      square: square,
      scrolls: squares > room,
      height: scale(48),
    );
  }

  /// Between two squares, and before the first of a row.
  static const double gap = 6;

  /// Over the first track, and over the backing track.
  static const double between = 18;
}

class const _Table({
  required final OutputsState state,
  required final _Sizes sizes,
}) extends StatefulWidget {
  @override
  State<_Table> createState() => _TableState();
}

class _TableState extends State<_Table> {
  final ScrollController _squares = ScrollController();
  final ScrollController _heads = ScrollController();

  @override
  void initState() {
    super.initState();
    _squares.addListener(() => _heads.jumpTo(_squares.offset));
  }

  @override
  void dispose() {
    _squares.dispose();
    _heads.dispose();
    super.dispose();
  }

  /// The room over the row at [index].
  double _before(int index) {
    final sources = widget.state.sources;
    if (index == 0) return 0;
    final kind = sources[index].source.kind;
    return kind != sources[index - 1].source.kind &&
            kind != PlaySourceKind.click
        ? _Sizes.between
        : _Sizes.gap;
  }

  @override
  Widget build(BuildContext context) {
    final _Table(:sizes, :state) = widget;
    final OutputsState(:outputs, :sources) = state;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: context.scale(8),
      children: [
        Padding(
          padding: EdgeInsets.only(left: sizes.name),
          child: SingleChildScrollView(
            controller: _heads,
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final output in outputs)
                  _Head(output: output, width: sizes.square),
              ],
            ),
          ),
        ),
        Flexible(
          child: DialogScroll(
            slivers: [
              SliverToBoxAdapter(
                child: Row(
                  children: [
                    SizedBox(
                      width: sizes.name,
                      child: Column(
                        children: [
                          for (final (index, source) in sources.indexed)
                            Padding(
                              padding: EdgeInsets.only(top: _before(index)),
                              child: _Name(
                                source: source,
                                height: sizes.height,
                              ),
                            ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        controller: _squares,
                        scrollDirection: Axis.horizontal,
                        // The ring of the keyboard goes around a square.
                        clipBehavior: sizes.scrolls ? Clip.hardEdge : Clip.none,
                        child: Column(
                          children: [
                            for (final (index, source) in sources.indexed)
                              Padding(
                                padding: EdgeInsets.only(top: _before(index)),
                                child: Row(
                                  children: [
                                    for (final output in outputs)
                                      _Square(
                                        source: source,
                                        output: output,
                                        size: Size(sizes.square, sizes.height),
                                      ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// An output over its squares.
class const _Head({
  required final OutputInfo output,
  required final double width,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final OutputInfo(:name, :jacks) = output;
    return Padding(
      padding: const EdgeInsets.only(left: _Sizes.gap),
      child: SizedBox(
        width: width,
        child: Column(
          children: [
            CompanionIcon(
              CompanionIcons.speaker,
              size: scale(22),
              color: colors.sub,
              stroke: 1.8,
            ),
            SizedBox(height: scale(2)),
            Text(
              name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: context.type.button.copyWith(color: colors.ink),
            ),
            // An output without a name has that of its jacks.
            if (context.isWide && jacks != name)
              // The numbers are at its end.
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  jacks,
                  style: context.type.caption.copyWith(
                    color: colors.dim,
                    fontSize: scale(12),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class const _Name({
  required final OutputSource source,
  required final double height,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final name = Text(
      source.nameIn(context.l10n),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: context.type.button.copyWith(color: context.colors.ink),
    );
    return SizedBox(
      height: height,
      child: Row(
        spacing: context.scale(12),
        children: [
          SourceMark(source: source, color: source.colorIn(context.colors)),
          Expanded(
            // The words of the app are whole in every language. A name of the
            // player can be too long to read small.
            child: source.name == null
                ? FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: name,
                  )
                : name,
          ),
        ],
      ),
    );
  }
}

/// Whether [source] plays in [output].
class const _Square({
  required final OutputSource source,
  required final OutputInfo output,
  required final Size size,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final isOn = source.plays.contains(output.id);
    return Padding(
      padding: const EdgeInsets.only(left: _Sizes.gap),
      child: CompanionTap(
        onTap: () =>
            context.read<OutputsCubit>().switchPlays(source.source, output),
        label: context.l10n.outputsPlaysIn(
          source.nameIn(context.l10n),
          output.name,
        ),
        toggled: isOn,
        radius: scale(10),
        ground: isOn ? source.colorIn(colors) : colors.faderWell,
        child: SizedBox.fromSize(
          size: size,
          child: isOn
              ? Center(
                  child: CompanionIcon(
                    CompanionIcons.check,
                    size: scale(22),
                    color: colors.onInk,
                    stroke: 2.6,
                  ),
                )
              : null,
        ),
      ),
    );
  }
}
