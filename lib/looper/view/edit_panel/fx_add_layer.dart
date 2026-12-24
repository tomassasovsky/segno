import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/view/edit_panel/fx_add_sheet.dart';
import 'package:segno/looper/view/stage_top_bar.dart';
import 'package:segno/theme/theme.dart';

/// The add sheet and the scrim under it, which fade in over 160 ms; the
/// sheet also rises 24 px. A tap on the scrim is Cancel.
class FxAddLayer extends StatefulWidget {
  /// Creates an [FxAddLayer].
  const new({
    required this.destination,
    required this.rack,
    required this.reduced,
    required this.open,
    required this.onGone,
    super.key,
  });

  /// The chain the sheet adds to.
  final FxDestination destination;

  /// The rack the sheet adds into, or null for the chain.
  final String? rack;

  /// Whether motion is reduced: the sheet only fades.
  final bool reduced;

  /// Whether the sheet is wanted; false runs its 120 ms close.
  final bool open;

  /// The close has run.
  final VoidCallback onGone;

  @override
  State<FxAddLayer> createState() => _FxAddLayerState();
}

class _FxAddLayerState extends State<FxAddLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 160),
    reverseDuration: const Duration(milliseconds: 120),
  )..forward();

  late final CurvedAnimation _eased = CurvedAnimation(
    parent: _motion,
    curve: Curves.easeOut,
    reverseCurve: Curves.easeOut.flipped,
  );

  @override
  void didUpdateWidget(FxAddLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open && !oldWidget.open) _motion.forward();
    if (!widget.open && oldWidget.open) {
      unawaited(
        _motion.reverse().then((_) {
          if (mounted && !widget.open) widget.onGone();
        }),
      );
    }
  }

  @override
  void dispose() {
    _eased.dispose();
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Positioned.fill(
    top: StageTopBar.height,
    child: IgnorePointer(
      ignoring: !widget.open,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              key: const Key('fx_add_scrim'),
              behavior: HitTestBehavior.opaque,
              onTap: () {
                unawaited(context.read<FxCubit>().stopTrial());
                context.read<StageEditCubit>().stopAdding();
              },
              child: FadeTransition(
                opacity: _eased,
                child: ColoredBox(color: context.stagePalette.sheetScrim),
              ),
            ),
          ),
          Positioned(
            left: 60,
            right: 60,
            top: 140 - StageTopBar.height,
            bottom: 32,
            child: AnimatedBuilder(
              animation: _eased,
              builder: (context, child) => Opacity(
                opacity: _eased.value,
                child: widget.reduced
                    ? child
                    : Transform.translate(
                        offset: Offset(0, 24 * (1 - _eased.value)),
                        child: child,
                      ),
              ),
              child: FocusScope(
                autofocus: true,
                child: FxAddSheet(
                  destination: widget.destination,
                  rack: widget.rack,
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
