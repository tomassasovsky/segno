import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/view/setup_kit.dart';

/// The gap between two Loop blocks, across and down.
const double kLoopBlockGap = 12;

/// The height of one row of Loop blocks under the board's first screen,
/// the board's own row height.
const double kLoopBlockRowHeight = 221;

/// The foot every Loop block's controls sit in: 112 high at the block's
/// bottom, so the controls line up across a row whatever the heads above
/// them hold. A head with a help line leaves it a little less.
class LoopBlockFoot extends StatelessWidget {
  /// Creates a [LoopBlockFoot] holding [child], stretched to its height, or
  /// at its own height on the foot's floor when [ownHeight] is set.
  const new({required this.child, this.ownHeight = false, super.key});

  /// The block's controls.
  final Widget child;

  /// Whether [child] keeps its own height, at the bottom, rather than
  /// filling.
  final bool ownHeight;

  /// The board's foot height.
  static const double height = 112;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Align(
      alignment: Alignment.bottomCenter,
      child: SizedBox(
        height: height,
        child: ownHeight
            ? Align(alignment: Alignment.bottomCenter, child: child)
            : child,
      ),
    ),
  );
}

/// One of a [LoopBlockRow]'s blocks, [span] columns wide.
class LoopBlockSpan extends StatelessWidget {
  /// Creates a [LoopBlockSpan].
  const new({required this.child, this.span = 1, super.key});

  /// The block.
  final Widget child;

  /// How many of the row's three columns it covers.
  final int span;

  @override
  Widget build(BuildContext context) => child;
}

/// A row of the Loop page's three-column grid: each [LoopBlockSpan] as wide
/// as its columns and the gaps between them, as the board's grid places
/// them, and as tall as the row.
class LoopBlockRow extends StatelessWidget {
  /// Creates a [LoopBlockRow].
  const new({required this.children, super.key});

  /// The row's blocks, left to right.
  final List<LoopBlockSpan> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final column = (constraints.maxWidth - 2 * kLoopBlockGap) / 3;
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, block) in children.indexed) ...[
            if (i > 0) const SizedBox(width: kLoopBlockGap),
            SizedBox(
              width: block.span * column + (block.span - 1) * kLoopBlockGap,
              child: block,
            ),
          ],
        ],
      );
    },
  );
}

/// A track block's Use default, at the head's end while the track keeps a
/// setting of its own.
class LoopUseDefaultButton extends StatelessWidget {
  /// Creates a [LoopUseDefaultButton].
  const new({required this.onTap, super.key});

  /// Drops the track's own setting; null while that cannot be done.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) =>
      SetupButton(label: context.l10n.loopUseDefault, onTap: onTap);
}

/// The help under a track block's title: whether the setting is the
/// default, the track's own, or shared by every track in Multi.
String? loopScopeHelp(
  AppLocalizations l10n, {
  required int? track,
  required bool custom,
  bool shared = false,
}) {
  if (track == null) return null;
  if (shared) return l10n.loopSharedInMulti;
  return custom ? l10n.loopOriginCustom : l10n.loopOriginDefault;
}
