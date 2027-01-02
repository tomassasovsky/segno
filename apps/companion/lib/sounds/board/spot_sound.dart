import 'dart:typed_data';

import 'package:companion/common/device_time.dart';
import 'package:companion/common/loop_sound.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Gives a control of the board what is heard of the chosen track. Anything
/// else has no loop, and its controls stand still.
class const SpotSound({
  required final Widget Function(BuildContext context, LoopSound? sound)
  builder,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final (loop, picture, isSilent) = context
        .select<SoundsCubit, (LoopAnchor?, Uint8List?, bool)>(
          (cubit) => (
            cubit.state.loop,
            cubit.state.picture,
            switch (cubit.state) {
              SoundsState(:final track?, :final spot!, :final isSilenced) =>
                track.muted || isSilenced(spot.index),
              _ => true,
            },
          ),
        );
    return builder(
      context,
      soundOfLoop(
        loop,
        picture,
        isSilent: isSilent,
        now: DeviceTime.of(context),
      ),
    );
  }
}
