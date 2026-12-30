import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/view/setup_kit.dart';

/// The gap between two Loop blocks, across and down.
const double kLoopBlockGap = 12;

/// The height of one row of Loop blocks under the board's first screen,
/// the board's own row height.
const double kLoopBlockRowHeight = 221;

/// The foot every Loop block's controls sit in, at the block's bottom: 112
/// high, or what the row's tallest head leaves when that is less
/// ([LoopBlockRow]), so the controls start and end on the same lines across a
/// row whatever the heads above them hold.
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
    child: _FootBox(
      child: ownHeight
          ? Align(alignment: Alignment.bottomCenter, child: child)
          : child,
    ),
  );
}

class _FootBox extends SingleChildRenderObjectWidget {
  const new({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderFoot();
}

/// Lays its child out at the row's foot height, on the floor of the room the
/// head leaves.
class _RenderFoot extends RenderShiftedBox {
  new() : super(null);

  _RenderBlockRow? _row;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    var above = parent;
    while (above != null && above is! _RenderBlockRow) {
      above = above.parent;
    }
    _row = above as _RenderBlockRow?;
    _row?._feet.add(this);
  }

  @override
  void detach() {
    _row?._feet.remove(this);
    _row = null;
    super.detach();
  }

  // The foot asks for no height: the row measures what stands above it.
  @override
  double computeMinIntrinsicHeight(double width) => 0;

  @override
  double computeMaxIntrinsicHeight(double width) => 0;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void performLayout() {
    size = constraints.biggest;
    final child = this.child;
    if (child == null) return;
    final height = math.min(_row?._foot ?? LoopBlockFoot.height, size.height);
    child.layout(BoxConstraints.tight(Size(size.width, height)));
    (child.parentData! as BoxParentData).offset = Offset(
      0,
      size.height - height,
    );
  }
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
/// them, and as tall as the row. Every [LoopBlockFoot] in the row gets the
/// same height: the board's, or what the tallest head leaves, and never less
/// than the row's controls need. A block whose own head leaves less than that
/// (a refusal of three lines) keeps what it has, since the row cannot grow.
class LoopBlockRow extends MultiChildRenderObjectWidget {
  /// Creates a [LoopBlockRow].
  const new({required List<LoopBlockSpan> super.children, super.key});

  List<int> get _spans => [
    for (final block in children.cast<LoopBlockSpan>()) block.span,
  ];

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderBlockRow(_spans);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) => (renderObject as _RenderBlockRow).spans = _spans;
}

class _BlockParentData extends ContainerBoxParentData<RenderBox>;

class _RenderBlockRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _BlockParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _BlockParentData> {
  new(this._spans);

  /// The columns each block covers, left to right.
  List<int> _spans;
  List<int> get spans => _spans;
  set spans(List<int> value) {
    if (listEquals(value, _spans)) return;
    _spans = value;
    markNeedsLayout();
  }

  /// The feet of the row's blocks.
  final Set<_RenderFoot> _feet = {};

  /// Every foot's height.
  double _foot = LoopBlockFoot.height;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _BlockParentData) {
      child.parentData = _BlockParentData();
    }
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void performLayout() {
    size = constraints.biggest;
    final column = (size.width - 2 * kLoopBlockGap) / 3;
    final blocks = [
      for (final (i, block) in getChildrenAsList().indexed)
        (block, _spans[i] * column + (_spans[i] - 1) * kLoopBlockGap),
    ];
    // A foot asks for no height, so a block's own height is its head's.
    double tallestHead() => [
      for (final (block, width) in blocks) block.getMinIntrinsicHeight(width),
    ].fold(0, math.max);
    final head = tallestHead();
    // Never less than any of the row's controls need: at a large text size
    // the tallest head can leave less than a slider takes. No control wraps,
    // so the width does not matter.
    var needed = 0.0;
    for (final foot in _feet) {
      final controls = foot.child?.getMinIntrinsicHeight(double.infinity);
      needed = math.max(needed, controls ?? 0);
    }
    final foot = math.max(
      needed,
      math.min(size.height - head, LoopBlockFoot.height),
    );
    if (foot != _foot) {
      invokeLayoutCallback<BoxConstraints>((_) {
        _foot = foot;
        for (final foot in _feet) {
          foot.markNeedsLayout();
        }
      });
      // Marking a foot drops the measured heights over it, and a head that
      // changes later only reaches this row while they stand.
      tallestHead();
    }
    var x = 0.0;
    for (final (block, width) in blocks) {
      block.layout(BoxConstraints.tight(Size(width, size.height)));
      (block.parentData! as _BlockParentData).offset = Offset(x, 0);
      x += width + kLoopBlockGap;
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);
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
