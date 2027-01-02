import 'dart:math' as math;

import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/grid/edit_grid.dart';
import 'package:companion/edit/grid/time_ruler.dart';
import 'package:companion/edit/mix/edit_mix.dart';
import 'package:companion/edit/mix/part_strip.dart';
import 'package:companion/edit/view/edit_docks.dart';
import 'package:companion/edit/view/edit_header.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The header, and the take: its loops with a dock for what is picked, or its
/// levels.
class const EditBoard({super.key}) extends StatefulWidget {
  @override
  State<EditBoard> createState() => _EditBoardState();
}

class _EditBoardState extends State<EditBoard> {
  static const double _step = 1.5;
  static const double _maxZoom = 4;

  /// How much wider the take is than the screen.
  double _zoom = 1;

  void _zoomBy(double factor) => setState(() {
    final zoom = (_zoom * factor).clamp(1.0, _maxZoom);
    // Steps back from the largest one would end a little beside 1.
    _zoom = zoom < 1.1 ? 1 : zoom;
  });

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final wide = context.isWide;
    final (hasLoops, layout) = context.select<EditCubit, (bool, EditLayout)>((
      cubit,
    ) {
      final ready = cubit.state as EditReady;
      return (ready.hasLoops, ready.layout);
    });
    final side = wide ? context.spacing.page : context.spacing.pagePhone;
    return Padding(
      padding: EdgeInsets.fromLTRB(side, 0, side, scale(wide ? 18 : 10)),
      child: Column(
        children: [
          EditHeader(
            onZoomOut: _zoom > 1 ? () => _zoomBy(1 / _step) : null,
            onZoomIn: _zoom < _maxZoom ? () => _zoomBy(_step) : null,
          ),
          if (layout == EditLayout.mix) ...[
            const PartStrip(),
            SizedBox(height: scale(wide ? 12 : 8)),
            const Expanded(child: EditMix()),
          ] else
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) => Column(
                  children: [
                    Expanded(
                      child: hasLoops
                          ? EditGrid(zoom: _zoom)
                          : TimeRuler(zoom: _zoom),
                    ),
                    SizedBox(height: scale(12)),
                    ConstrainedBox(
                      // On a low screen it can have all there is.
                      constraints: BoxConstraints(
                        maxHeight: math.max(
                          0,
                          constraints.maxHeight - scale(12),
                        ),
                      ),
                      child: const EditDocks(),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
