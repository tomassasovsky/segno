import 'dart:math' as math;

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:pedal_art/pedal_art.dart';

/// The first pedals of a track or an input as small pictures. One that is not
/// heard is pale.
class const SmallPedals({
  required final List<LookInfo> looks,

  /// How many of [looks] there is room for.
  required final int most,
  required final double height,

  /// How far they are apart.
  final double gap = 2,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: gap,
        children: [
          for (final LookInfo(:look, :on) in looks.take(most))
            Opacity(
              opacity: on ? 1 : .3,
              child: SizedBox(
                height: height,
                child: SmallPedal(look: look, on: on),
              ),
            ),
        ],
      ),
    ),
  );
}

@visibleForTesting
class const SmallPedal({
  required final String look,
  required final bool on,
  super.key,
}) extends StatelessWidget {
  /// The console says only which pedals there are, not where their knobs are:
  /// too small to read, but a pedal without any is none.
  static const List<FxStompKnob> _knobs = [
    FxStompKnob(label: '', setting: .35),
    FxStompKnob(label: '', setting: .6),
    FxStompKnob(label: '', setting: .45),
  ];

  @override
  Widget build(BuildContext context) {
    final spec = kFxStompSpecs[look];
    if (spec == null) return const _PlainBox();
    return FxStompPedal(
      face: FxStompFace(
        spec: spec,
        knobs: _knobs.sublist(0, math.min(_knobs.length, spec.face.maxKnobs)),
        led: on ? FxStompLed.on : FxStompLed.off,
        live: false,
      ),
    );
  }
}

/// A pedal without a drawing: an effect that somebody else made.
class const _PlainBox() extends StatelessWidget {
  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: FxStompFaceKind.box.size.aspectRatio,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: context.colors.raised,
        border: Border.all(color: context.colors.off),
        borderRadius: BorderRadius.circular(4),
      ),
    ),
  );
}
