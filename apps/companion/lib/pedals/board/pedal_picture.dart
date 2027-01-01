import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_art/pedal_art.dart';

/// A pedal on the board. A tap switches it on or off. One that is off lies in
/// the dark.
class const PedalSwitch({
  /// What a screen reader says.
  required final String name,

  /// Its drawing, or null for a plain box with its [name].
  required final FxStompFace? face,
  required final bool isOn,

  /// Null when nobody can switch it.
  required final VoidCallback? onTap,

  /// Whether a finger carries it, and no longer presses it.
  final bool isLifted = false,
  super.key,
}) extends StatefulWidget {
  @override
  State<PedalSwitch> createState() => _PedalSwitchState();
}

class _PedalSwitchState extends State<PedalSwitch> {
  /// Darker by 58 % and greyer by 40 %.
  static const ColorFilter _dark = ColorFilter.matrix([
    .2877, .1202, .0121, 0, 0, //
    .0357, .3722, .0121, 0, 0, //
    .0357, .1202, .2641, 0, 0, //
    0, 0, 0, 1, 0, //
  ]);

  bool _isDown = false;

  void _press({required bool down}) {
    // A finger can outlast the pedal under it.
    if (mounted) setState(() => _isDown = down);
  }

  @override
  Widget build(BuildContext context) {
    final PedalSwitch(:name, :face, :isOn, :onTap) = widget;
    final isStill = context.isStill;
    final picture = face == null
        ? PlainPedal(name: name, isOn: isOn)
        : FxStompPedal(face: face);
    return Listener(
      onPointerDown: (_) => _press(down: true),
      onPointerUp: (_) => _press(down: false),
      onPointerCancel: (_) => _press(down: false),
      child: AnimatedScale(
        scale: _isDown && onTap != null && !widget.isLifted && !isStill
            ? .95
            : 1,
        duration: const Duration(milliseconds: 80),
        child: CompanionTap(
          onTap: onTap,
          label: name,
          toggled: isOn,
          // Dark is a pedal that is off.
          disabledOpacity: 1,
          radius: context.spacing.tileCorner,
          child: ColorFiltered(
            // The filter stays when there is nothing to darken, or the switch
            // would draw the pedal from the start.
            colorFilter: isOn
                ? const ColorFilter.mode(Colors.transparent, BlendMode.dst)
                : _dark,
            child: picture,
          ),
        ),
      ),
    );
  }
}

/// A pedal that nobody drew: a hosted plugin, or one that is newer than this
/// app.
class const PlainPedal({
  required final String name,
  required final bool isOn,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 9),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.option,
          borderRadius: BorderRadius.circular(context.spacing.tileCorner),
          border: Border.all(color: colors.rail, width: 1.5),
        ),
        child: Padding(
          padding: EdgeInsets.all(scale(10)),
          child: Column(
            children: [
              StatusDot(on: isOn),
              Expanded(
                child: Center(
                  child: Text(
                    name,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: context.type.button.copyWith(color: colors.ink),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
