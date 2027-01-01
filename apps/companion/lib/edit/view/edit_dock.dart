import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The card under the take, for what is picked: its name, how far a change
/// goes, and what can be done with it.
class const EditDock({
  required final String title,
  required final Widget child,

  /// Small beside [title].
  final String subtitle = '',

  /// Beside the title, or under it on a phone.
  final Widget? beside,

  /// Whether [beside] is small enough to stay beside the title on a phone.
  final bool isBesideSmall = false,

  /// At the end of the title, where [isOneRow].
  final Widget? action,

  /// Under the title, where it is not [isOneRow].
  final Widget? under,

  /// How high it is, when [child] fills it to its sides and has its own
  /// padding. It is as high as [child] needs when null.
  final double? height,

  /// Whether there is something to let go of.
  final bool canClose = true,
  super.key,
}) extends StatelessWidget {
  /// Whether the title has room for all the buttons beside it, as it has on a
  /// phone held sideways.
  static bool isOneRow(BuildContext context) =>
      MediaQuery.widthOf(context) >= 640;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final size = MediaQuery.sizeOf(context);
    final wide = context.isWide;
    final hasRow = isOneRow(context);
    final EditDock(:beside, :height) = this;
    final padding = wide
        ? EdgeInsets.fromLTRB(scale(20), scale(12), scale(20), scale(18))
        : EdgeInsets.all(scale(14));
    final gap = scale(wide ? 12 : 8);
    final head = [
      ConstrainedBox(
        // As high as a button only where there can be one.
        constraints: BoxConstraints(minHeight: canClose ? scale(52) : 0),
        child: Row(
          spacing: scale(wide ? 12 : 4),
          children: [
            if (wide)
              ConstrainedBox(
                // A long name leaves room for what is beside it.
                constraints: BoxConstraints(maxWidth: size.width * .4),
                child: _Title(title: title, subtitle: subtitle),
              )
            else
              Expanded(
                child: _Title(title: title, subtitle: subtitle),
              ),
            if (wide)
              Expanded(
                child: Align(alignment: Alignment.centerLeft, child: beside),
              )
            else if (isBesideSmall)
              ConstrainedBox(
                // Something of the title stays with large text.
                constraints: BoxConstraints(maxWidth: size.width * .6),
                child: beside,
              ),
            if (hasRow) ?action,
            if (canClose)
              CompanionButton.icon(
                icon: CompanionIcons.close,
                label: context.l10n.editDone,
                onPressed: context.read<EditCubit>().letGo,
              ),
          ],
        ),
      ),
      if (!wide && !isBesideSmall) ?beside,
      if (!hasRow) ?under,
    ];
    return ConstrainedBox(
      constraints: height == null
          ? BoxConstraints(
              minHeight: wide ? scale(size.width < 1100 ? 216 : 250) : 0,
              maxHeight: size.height * (wide ? .5 : .46),
            )
          : BoxConstraints.tightFor(height: height),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.card,
          borderRadius: BorderRadius.circular(
            wide ? context.spacing.dockCorner : 18,
          ),
          border: Border.all(color: colors.pressed),
        ),
        child: SizedBox(
          width: double.infinity,
          child: height == null
              ? SingleChildScrollView(
                  padding: padding,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: gap,
                    children: [...head, child],
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: padding.copyWith(bottom: gap),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: gap,
                        children: head,
                      ),
                    ),
                    Expanded(child: child),
                  ],
                ),
        ),
      ),
    );
  }
}

/// Buttons that go on in the next line, or to the side on a phone.
class const DockButtons({
  required final List<Widget> children,

  /// How high each is, when that is more than a button is by itself.
  final double minHeight = 0,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final gap = context.scale(context.isWide ? 8 : 6);
    final buttons = [
      for (final child in children)
        ConstrainedBox(
          constraints: BoxConstraints(minHeight: minHeight),
          child: child,
        ),
    ];
    return context.isWide
        ? Wrap(
            spacing: gap,
            runSpacing: gap,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: buttons,
          )
        : SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(spacing: gap, children: buttons),
          );
  }
}

class const _Title({
  required final String title,
  required final String subtitle,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Text.rich(
      TextSpan(
        text: title,
        children: [
          if (subtitle.isNotEmpty)
            TextSpan(
              text: '  $subtitle',
              style: context.type.label.copyWith(color: context.colors.sub),
            ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: context.type.dialog.copyWith(
        fontSize: context.scale(context.isWide ? 23 : 21),
      ),
    ),
  );
}
