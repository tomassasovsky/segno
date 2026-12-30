import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/view/fx/fx_thumb.dart';
import 'package:segno/looper/view/fx/stomp/fx_stomp_face.dart';
import 'package:segno/looper/view/fx/stomp/fx_stomp_pedal.dart';
import 'package:segno/looper/view/fx/stomp/fx_stomp_spec.dart';
import 'package:segno/looper/view/sound/board/board_cables.dart';
import 'package:segno/looper/view/sound/board/board_layout.dart';
import 'package:segno/looper/view/sound/board/board_motion.dart';
import 'package:segno/looper/view/sound/board/board_touch.dart';
import 'package:segno/theme/sound_board_palette.dart';
import 'package:segno/theme/theme.dart';

/// One pedal of a board.
class BoardPedal {
  /// Creates a [BoardPedal]: [fx], an entry of [home]'s chain, which is
  /// switched on when [chainOn].
  const new({required this.fx, required this.home, required this.chainOn});

  /// The effect.
  final TrackEffect fx;

  /// Whose chain it is in.
  final FxDestination home;

  /// Whether that chain is switched on.
  final bool chainOn;

  /// Its identity on the board.
  String get id => fx.slotId ?? '$home/${fx.typeCode}';

  /// Whether it works on the sound now.
  bool get on => chainOn && fx.effectiveEnabled;

  /// Its picture, or null for one with no look of its own.
  FxPedalPicture? get art => fxEntryArt(fx, live: true, chainOn: on);

  /// The shape of its face.
  FxStompFaceKind get kind =>
      kFxStompSpecs[art?.look]?.face ?? FxStompFaceKind.box;

  /// What the layout needs to know.
  BoardPedalSize get size => (id: id, kind: kind);
}

/// Whether the effects of [pedals] are off as a whole: none is lit, and a
/// chain or a rack that is off keeps some of them dark.
bool boardEffectsOff(Iterable<BoardPedal> pedals) =>
    !pedals.any((pedal) => pedal.on) &&
    pedals.any((pedal) => !pedal.chainOn || pedal.fx.enabled);

/// A pedal where its [mote] has it, with its two sockets.
class BoardPedalView extends StatelessWidget {
  /// Creates a [BoardPedalView].
  const new({
    required this.pedal,
    required this.mote,
    required this.motion,
    required this.onDown,
    required this.onOpen,
    this.pressed = false,
    this.close = false,
    this.lifted = false,
    this.folded = false,
    this.onDeck = false,
    super.key,
  });

  /// The pedal.
  final BoardPedal pedal;

  /// Where it is.
  final BoardMote mote;

  /// What moves it.
  final BoardMotion motion;

  /// Told a finger went down on it.
  final VoidCallback onDown;

  /// Opens it close up, for a screen reader.
  final VoidCallback onOpen;

  /// Whether a finger is on it.
  final bool pressed;

  /// Whether it is seen close up.
  final bool close;

  /// Whether it is in the player's hand.
  final bool lifted;

  /// Whether it is a small picture in a case, which a tap opens.
  final bool folded;

  /// Whether it is on a deck, where plugs go straight into its sides.
  final bool onDeck;

  @override
  Widget build(BuildContext context) {
    final kind = mote.kind;
    final size = kind.size;
    final body = boardBodyInset(kind) * size.width;
    final jack = boardJackY(kind) - 30;
    return Positioned(
      left: 0,
      top: 0,
      width: size.width,
      height: size.height,
      child: AnimatedBuilder(
        animation: motion,
        builder: (context, child) => Transform(
          transform: boardTransform(mote.x, mote.y, mote.scale),
          child: Opacity(opacity: mote.opacity.clamp(0.0, 1.0), child: child),
        ),
        child: IgnorePointer(
          ignoring: mote.leaving || folded,
          child: ExcludeSemantics(
            excluding: folded,
            child: Semantics(
              button: true,
              toggled: pedal.on,
              label: fxBlockName(context.l10n, pedal.fx),
              onTap: onOpen,
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (_) => onDown(),
                child: AnimatedScale(
                  scale: pressed ? 0.97 : 1,
                  duration: pressed
                      ? Duration.zero
                      : const Duration(milliseconds: 280),
                  curve: const Cubic(0.2, 0.8, 0.3, 1),
                  child: BoardDimmed(
                    off: !pedal.on,
                    close: close,
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        if (lifted)
                          Positioned(
                            left: body,
                            right: body,
                            top: 40,
                            bottom: 10,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                borderRadius: const BorderRadius.all(
                                  Radius.circular(40),
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color:
                                        context.soundBoardPalette.pedalShadow,
                                    blurRadius: 80,
                                    offset: const Offset(0, 80),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        Positioned.fill(child: BoardPedalArt(pedal: pedal)),
                        Positioned(
                          left: body - 28,
                          top: jack,
                          child: _Socket(
                            right: false,
                            shown: !folded && !onDeck,
                          ),
                        ),
                        Positioned(
                          left: size.width - body - 2,
                          top: jack,
                          child: _Socket(
                            right: true,
                            shown: !folded && !onDeck,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One of a pedal's two sockets, which only a pedal on the floor has.
class _Socket extends StatelessWidget {
  const new({required this.right, required this.shown});

  final bool right;
  final bool shown;

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
    opacity: shown ? 1 : 0,
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : boardBack,
    curve: boardEase,
    child: CustomPaint(
      size: const Size(30, 60),
      painter: BoardSocketPainter(
        right: right,
        soundBoardPalette: context.soundBoardPalette,
      ),
    ),
  );
}

/// A pedal's own picture, or a plain box with its name.
class BoardPedalArt extends StatelessWidget {
  /// Creates a [BoardPedalArt].
  const new({required this.pedal, super.key});

  /// The pedal.
  final BoardPedal pedal;

  @override
  Widget build(BuildContext context) {
    final art = pedal.art;
    final face = art == null ? null : fxStompFace(context.l10n, art);
    if (face != null) return _LitFace(face: face);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 8),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: context.soundBoardPalette.cabinet,
          borderRadius: BorderRadius.circular(34),
          border: Border.all(color: context.soundBoardPalette.dashes, width: 3),
        ),
        child: Padding(
          padding: const EdgeInsets.all(30),
          child: Center(
            child: AppText(
              fxBlockName(context.l10n, pedal.fx),
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: context.soundBoardPalette.ink,
                fontSize: 48,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A live pedal's picture. Its light fades as the pedal is switched.
class _LitFace extends StatelessWidget {
  const new({required this.face});

  final FxStompFace face;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(end: face.led == FxStompLed.on ? 1 : 0),
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180),
    curve: boardEase,
    // One picture but for the moment one fades over the other.
    builder: (context, lit, _) => lit == 0 || lit == 1
        ? FxStompPedal(face: face)
        : Stack(
            children: [
              FxStompPedal(face: face.withLed(FxStompLed.off)),
              Opacity(
                opacity: lit,
                child: FxStompPedal(face: face.withLed(FxStompLed.on)),
              ),
            ],
          ),
  );
}

/// Darkens a pedal that is off, less so when it is seen close up.
class BoardDimmed extends StatelessWidget {
  /// Creates a [BoardDimmed].
  const new({
    required this.off,
    required this.child,
    this.close = false,
    super.key,
  });

  /// Whether the pedal is off.
  final bool off;

  /// Whether it is seen close up.
  final bool close;

  /// The pedal.
  final Widget child;

  static ColorFilter _filter(double brightness, double saturation) {
    const r = 0.2126;
    const g = 0.7152;
    const b = 0.0722;
    final s = saturation;
    final k = brightness;
    return ColorFilter.matrix([
      ...[k * (r + (1 - r) * s), k * (g - g * s), k * (b - b * s), 0, 0],
      ...[k * (r - r * s), k * (g + (1 - g) * s), k * (b - b * s), 0, 0],
      ...[k * (r - r * s), k * (g - g * s), k * (b + (1 - b) * s), 0, 0],
      ...[0, 0, 0, 1, 0],
    ]);
  }

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(end: off ? (close ? 0.5 : 1) : 0),
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : boardBack,
    curve: boardEase,
    child: child,
    // A pedal that is on needs no layer of its own.
    builder: (context, t, child) => t == 0
        ? child!
        : ColorFiltered(
            colorFilter: _filter(1 - 0.58 * t, 1 - 0.45 * t),
            child: child,
          ),
  );
}

/// A small picture of [fx], [height] high.
class BoardThumb extends StatelessWidget {
  /// Creates a [BoardThumb].
  const new({
    required this.fx,
    required this.width,
    required this.height,
    this.opacity = 1,
    super.key,
  });

  /// The effect.
  final TrackEffect fx;

  /// The most room across.
  final double width;

  /// The height.
  final double height;

  /// How much of it shows.
  final double opacity;

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: opacity,
    child: FxThumb(
      art: fxEntryArt(fx, live: false),
      width: width,
      height: height,
    ),
  );
}
