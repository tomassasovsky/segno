import 'dart:math' as math;

import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/mix/mix_track.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The levels of the tracks of an edit: beside each other on a tablet, under
/// each other on a phone. They scroll where they would get too small.
class const EditMix({super.key}) extends StatelessWidget {
  static const double _narrowest = 104;
  static const double _tallest = 110;

  @override
  Widget build(BuildContext context) {
    final count = context.select<EditCubit, int>(
      (cubit) => (cubit.state as EditReady).edit.tracks.length,
    );
    final wide = context.isWide;
    final gap = wide ? 7.0 : 6.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final room = wide ? constraints.maxWidth : constraints.maxHeight;
        final least = wide
            ? context.scale(_narrowest)
            : MixTrack.minRowHeight(context);
        final shared = (room - gap * (count - 1)) / count;
        final size = math.max(
          least,
          wide ? shared : math.min(shared, _tallest),
        );
        return ListView.separated(
          padding: EdgeInsets.zero,
          scrollDirection: wide ? Axis.horizontal : Axis.vertical,
          physics: shared < least ? null : const NeverScrollableScrollPhysics(),
          itemCount: count,
          separatorBuilder: (_, _) => SizedBox.square(dimension: gap),
          itemBuilder: (context, track) => SizedBox(
            width: wide ? size : null,
            height: wide ? null : size,
            child: MixTrack(track: track),
          ),
        );
      },
    );
  }
}
