import 'package:companion/common/dialog_scroll.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/pedals/board/pedal_look.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// Every control of [pedal], and its switch.
///
/// Its owner makes what a finger turns, so that this is not built again with
/// each move of it.
class const KnobsDialog({
  required final PedalInfo pedal,

  /// The pedal itself, with its switch.
  required final Widget picture,

  /// Makes a control, which is a [PedalKnob].
  required final Widget Function(BuildContext context, PedalControl control)
  knobBuilder,

  /// What else there is to set for it, under the controls.
  final Widget? settings,

  /// The buttons at the end, which are always in sight.
  final List<Widget> actions = const [],
  super.key,
}) extends StatelessWidget {
  /// From here on the picture is beside the controls, as on a phone held
  /// sideways, where they would be out of sight under it.
  static const double _besideFrom = 700;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final controls = TileRows(
      count: pedal.controls.length,
      tileWidth: scale(140),
      rowGap: scale(18),
      builder: (context, index) => Align(
        // No wider than its ring, also with a long name: a finger beside it
        // scrolls.
        alignment: Alignment.topCenter,
        child: SizedBox(
          width: scale(132),
          child: knobBuilder(context, pedal.controls[index]),
        ),
      ),
    );
    final under = SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.only(top: settings == null ? 0 : scale(18)),
        child: settings,
      ),
    );
    return CompanionDialog(
      title: pedal.name,
      closeLabel: l10n.close,
      scrolls: false,
      actions: actions,
      child: MediaQuery.widthOf(context) >= _besideFrom
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: scale(14),
              children: [
                Flexible(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: context.isWide ? scale(340) : 0,
                    ),
                    child: Row(
                      spacing: scale(22),
                      children: [
                        SizedBox(
                          width: scale(210),
                          child: Center(
                            heightFactor: 1,
                            child: _Picture(
                              pedal: pedal,
                              height: scale(385),
                              child: picture,
                            ),
                          ),
                        ),
                        Expanded(
                          child: DialogScroll(
                            slivers: [
                              controls,
                              // A phone on its side has no room under them.
                              if (!context.isWide) under,
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (context.isWide) ?settings,
              ],
            )
          : DialogScroll(
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.only(bottom: scale(22)),
                    child: Center(
                      child: _Picture(
                        pedal: pedal,
                        height: scale(180),
                        child: picture,
                      ),
                    ),
                  ),
                ),
                controls,
                under,
              ],
            ),
    );
  }
}

/// Takes the pedal of a dialog off the board, and closes the dialog.
class const RemovePedalButton({required final VoidCallback onRemove, super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) => CompanionButton(
    label: context.l10n.soundsRemove,
    icon: CompanionIcons.remove,
    ground: CompanionButtonGround.raised,
    onPressed: () {
      onRemove();
      Navigator.pop(context);
    },
  );
}

/// Gives the picture of a [pedal] its shape.
class const _Picture({
  required final PedalInfo pedal,

  /// The most height it takes.
  required final double height,
  required final Widget child,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(maxHeight: height),
    child: AspectRatio(
      aspectRatio: pedal.faceKind.size.aspectRatio,
      child: child,
    ),
  );
}

/// One [control] of a pedal.
class const PedalKnob({
  required final PedalControl control,

  /// Where it stands, or null until the console says it.
  required final KnobValue? value,

  /// That of the pedal, or null when nobody drew it.
  required final Color? color,

  /// What is heard through it, or null.
  required final LoopSound? sound,
  required final ValueChanged<double> onChanged,
  required final VoidCallback onEnd,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => CompanionKnob(
    loop: sound,
    label: control.label,
    value: value?.setting ?? control.rest,
    text: control.textOf(value),
    textAt: control.words,
    steps: control.steps,
    color: color ?? context.colors.noTrack,
    resetValue: control.rest,
    onChanged: value == null ? null : onChanged,
    onEnd: onEnd,
  );
}
