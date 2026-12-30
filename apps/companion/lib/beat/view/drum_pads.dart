import 'package:companion/beat/view/pad_layout.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

extension on PadKind {
  String name(AppLocalizations l10n) => switch (this) {
    PadKind.kick => l10n.beatKick,
    PadKind.snare => l10n.beatSnare,
    PadKind.clap => l10n.beatClap,
    PadKind.hat => l10n.beatHats,
    _ => l10n.beatPad(_number),
  };

  CompanionIcons? get icon => switch (this) {
    PadKind.kick => CompanionIcons.kick,
    PadKind.snare => CompanionIcons.snare,
    PadKind.clap => CompanionIcons.clap,
    PadKind.hat => CompanionIcons.hats,
    // Nobody but the player knows what it plays.
    _ => null,
  };

  Color color(CompanionColors colors) => colors.track(switch (this) {
    PadKind.kick => 0,
    PadKind.snare => 1,
    PadKind.hat => 2,
    PadKind.clap => 4,
    _ => _number - 1,
  });

  int get _number => index - PadKind.pad1.index + 1;
}

/// The pads of a kit. A touch anywhere among them plays the nearest one, when
/// the finger comes down, for as many fingers as there are.
class const DrumPads({
  required final List<PadInfo> pads,

  /// Whether they lie beside the controls, and not over them.
  required final bool wide,

  /// Called with the note of a pad that is hit.
  required final ValueChanged<int> onHit,
  super.key,
}) extends StatefulWidget {
  @override
  State<DrumPads> createState() => _DrumPadsState();
}

class _DrumPadsState extends State<DrumPads> with TickerProviderStateMixin {
  static const Duration _flash = Duration(milliseconds: 240);

  late List<PadInfo> _pads;

  /// One for each pad: 1 when it was just hit, then down to 0.
  List<AnimationController> _glows = const [];

  @override
  void initState() {
    super.initState();
    _arrange();
  }

  @override
  void didUpdateWidget(DrumPads oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(oldWidget.pads, widget.pads)) _arrange();
  }

  void _arrange() {
    _pads = arrangedPads(widget.pads);
    _dropGlows();
    _glows = [
      for (final _ in _pads)
        AnimationController(
          vsync: this,
          duration: _flash,
          // The answer to a finger, and nothing moves in it.
          animationBehavior: AnimationBehavior.preserve,
        ),
    ];
  }

  void _dropGlows() {
    for (final glow in _glows) {
      glow.dispose();
    }
  }

  @override
  void dispose() {
    _dropGlows();
    super.dispose();
  }

  void _hit(int index) {
    widget.onHit(_pads[index].note);
    _glows[index].reverse(from: 1);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = widget.wide;
      final rects = padRects(
        _pads.length,
        constraints.biggest,
        gap: context.scale(wide ? 10 : 8),
        lastRow: wide ? 1.15 : 1.25,
        wide: wide,
      );
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) {
          final index = nearestPad(rects, event.localPosition);
          if (index != null) _hit(index);
        },
        child: Stack(
          children: [
            for (final (index, rect) in rects.indexed)
              Positioned.fromRect(
                rect: rect,
                child: _Pad(
                  kind: _pads[index].kind,
                  wide: wide,
                  glow: _glows[index],
                  onHit: () => _hit(index),
                ),
              ),
          ],
        ),
      );
    },
  );
}

class const _Pad({
  required final PadKind kind,
  required final bool wide,
  required final Animation<double> glow,

  /// For a key and a screen reader. A finger is heard by all the pads.
  required final VoidCallback onHit,
}) extends StatelessWidget {
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final isHit =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.space;
    if (!isHit) return KeyEventResult.ignored;
    if (event is KeyDownEvent) onHit();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final radius = scale(wide ? 18 : 14);
    final name = kind.name(context.l10n);
    return Semantics(
      container: true,
      button: true,
      label: name,
      onTap: onHit,
      excludeSemantics: true,
      child: FocusRing(
        radius: radius,
        child: Focus(
          onKeyEvent: _onKey,
          child: RepaintBoundary(
            child: AnimatedBuilder(
              animation: glow,
              builder: (context, _) => _PadFace(
                name: name,
                icon: kind.icon,
                color: kind.color(context.colors),
                // All of it at first, and out from about a fifth of the way.
                glow: (glow.value / .78).clamp(0.0, 1.0),
                wide: wide,
                radius: radius,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class const _PadFace({
  required final String name,
  required final CompanionIcons? icon,
  required final Color color,

  /// How much of a hit still shows, 0 to 1.
  required final double glow,
  required final bool wide,
  required final double radius,
}) extends StatelessWidget {
  /// The pad's colour laid over [ground].
  Color _tint(double amount, int ground) =>
      Color.lerp(Color(ground), color, amount + (.95 - amount) * glow)!;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final onColor = glow > .5;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [_tint(.3, 0xFF17171C), _tint(.11, 0xFF131317)],
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x66000000),
            offset: Offset(0, 10),
            blurRadius: 22,
          ),
        ],
      ),
      child: Padding(
        padding: EdgeInsets.all(scale(wide ? 18 : 12)),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final side = wide
                ? (constraints.maxWidth * .22).clamp(scale(40), scale(68))
                : scale(34);
            final style = context.type.name.copyWith(
              fontSize: scale(wide ? 21 : 17),
              color: onColor ? colors.onInk : colors.ink,
            );
            final word = MediaQuery.textScalerOf(context)
                .scale(style.fontSize! * style.height!);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // A pad that is too low for both keeps its name.
                if (icon case final icon?
                    when side + word <= constraints.maxHeight)
                  CompanionIcon(
                    icon,
                    size: side,
                    color: onColor ? colors.onInk : color,
                    stroke: 1.5,
                  ),
                Expanded(
                  child: Align(
                    alignment: Alignment.bottomLeft,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(name, maxLines: 1, style: style),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
