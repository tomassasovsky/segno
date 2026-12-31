import 'dart:math' as math;
import 'dart:ui';

import 'package:equatable/equatable.dart';
import 'package:pedal_art/pedal_art.dart';

/// Where a cable leaves something, and the point it heads for.
typedef CableEnd = ({Offset at, Offset toward});

/// A cable from one thing to the next.
typedef CableRun = ({CableEnd from, CableEnd to});

/// A plug in the side of something.
typedef CablePlug = ({Offset at, bool isRight});

typedef _Wires = ({
  List<CablePlug> plugs,
  List<Rect> sockets,
  List<CableRun> cables,
});

/// Where everything on a board is: what comes in, the pedals, the button that
/// adds one, and the speaker, from left to right with cables between them.
///
/// Every number is from the drawing, which gives them for its own size and has
/// no larger ones for a larger screen: there the pedals grow.
class BoardPlan extends Equatable {
  /// Places pedals with the faces of [kinds] on a board of [size]. It keeps
  /// [under] free below them for their sliders. The speaker with what is under
  /// it is [speakerHeight] high, and its [cabinet] so wide. Without [hasAdd]
  /// one cable goes past the place of the button.
  factory of(
    Size size, {
    required List<FxStompFaceKind> kinds,
    required double speakerHeight,
    double cabinet = speakerWidth,
    double under = 86,
    bool hasAdd = true,
  }) {
    final Size(:width, :height) = size;
    final count = kinds.length;
    final isSmall = width < _smallBelow;
    final source = isSmall ? 84.0 : 96.0;
    final widths = [for (final kind in kinds) kind.size.width * _shareOf(kind)];
    final sum = widths.fold<double>(0, (sum, width) => sum + width);
    final tall = [
      FxStompFaceKind.treadle.size.height,
      for (final kind in kinds) kind.size.height * _shareOf(kind),
    ].reduce(math.max);
    final least = (isSmall ? 116 : 112) / FxStompFaceKind.treadle.size.width;

    var gap = isSmall
        ? 48.0
        : width < _wideFrom
        ? 42.0
        : 58.0;
    if (!isSmall && count > 0) {
      // Closer together before anything has to scroll.
      final fitting =
          (width - source - speakerWidth - _addSize.width - sum * least) /
          (count + 1.45);
      gap = clampDouble(fitting, _leastGap, gap);
    }

    final room = width - source - speakerWidth - gap * (count + 1.9) - 44;
    final u = [
      // Never too narrow for a finger.
      math.max(
        (height - under - 14) / tall,
        _leastPedal / FxStompFaceKind.treadle.size.width,
      ),
      .46,
      math.max(count == 0 ? 1.0 : room / sum, least),
    ].reduce(math.min);
    // A low board has narrower pedals than others, and their sliders need what
    // is between them.
    final isLow = count > 0 && u < least;
    if (isLow) {
      gap = math.max(gap, _leastSlider + 12 - widths.reduce(math.min) * u);
    }
    final middle =
        8 + tall * u / 2 + math.max(0, (height - under - 14 - tall * u) / 2);
    final plugScale = clampDouble(u * 2.1, .5, width < _wideFrom ? .66 : .82);
    final jack = middle - _jackAbove * u;

    final need = source + speakerWidth + gap * (count + 1.8) + 54 + sum * u;
    final spare = math.max(0, width - need) / (count + 2);
    var x = source + gap * .9 + spare;
    final pedals = <Rect>[];
    for (final (index, kind) in kinds.indexed) {
      final pedalHeight = kind.size.height * _shareOf(kind) * u;
      pedals.add(
        Rect.fromLTWH(
          x,
          middle - pedalHeight / 2,
          widths[index] * u,
          pedalHeight,
        ),
      );
      x += widths[index] * u + gap + spare;
    }

    final addSize = count == 0 ? _emptySize : _addSize;
    final add =
        Offset(x - (count == 0 ? 0 : gap * .25), middle - addSize.height / 2) &
        addSize;
    final speaker = Offset(
      math.max(
        // Without the button, only as far from the last thing as a pedal is.
        hasAdd ? add.right + gap * .8 : x - spare,
        width - speakerWidth,
      ),
      clampDouble(
        middle - cabinet * .42,
        0,
        math.max(0, height - speakerHeight),
      ),
    );

    final sourceAt = Offset(0, middle - source / 2) & Size.square(source);
    final wiring = _Wiring(
      kinds: kinds,
      unit: u,
      jack: jack,
      gap: gap,
      plugScale: plugScale,
      speakerJack: speaker.translate(
        (speakerWidth - cabinet) / 2 + cabinet * .07,
        cabinet * .3,
      ),
      source: sourceAt,
      add: hasAdd ? add : null,
    );
    return BoardPlan._(
      width: math.max(width, speaker.dx + speakerWidth),
      source: sourceAt,
      pedals: pedals,
      sliders: middle + tall * u / 2 + 10,
      beside: [
        for (final pedal in pedals)
          // A phone's pedals are narrow, and far enough apart for more.
          if (isLow)
            math.max((_leastSlider - pedal.width) / 2, 6)
          else if (isSmall)
            clampDouble((_leastSlider - pedal.width) / 2, 6, 18)
          else
            6,
      ],
      add: add,
      speaker: speaker,
      plugScale: plugScale,
      wires: wiring.through(pedals),
      wiring: wiring,
    );
  }

  const new _({
    required this.width,
    required this.source,
    required this.pedals,
    required this.sliders,
    required this.beside,
    required this.add,
    required this.speaker,
    required this.plugScale,
    required this._wires,
    required this._wiring,
  });

  /// How wide the speaker is. The drawing has it a little narrower on a phone,
  /// where a finger would miss the numbers under it.
  static const double speakerWidth = 180;

  static const double _smallBelow = 700;
  static const double _wideFrom = 1300;
  static const double _leastGap = 30;

  /// What the name of a knob and its value need beside each other.
  static const double _leastSlider = 132;
  static const double _leastPedal = 44;
  static const Size _addSize = Size(50, 50);
  static const Size _emptySize = Size(150, 210);

  /// How far over the middle of a pedal its sockets are, at the pedal's own
  /// size: on one line for every pedal, whatever its face.
  static const double _jackAbove = 213;

  /// A tall face is drawn smaller, so that a row of pedals looks even.
  static double _shareOf(FxStompFaceKind kind) => switch (kind) {
    FxStompFaceKind.module => .82,
    FxStompFaceKind.rocker => .92,
    FxStompFaceKind.window => .94,
    FxStompFaceKind.treadle || FxStompFaceKind.box || FxStompFaceKind.dial => 1,
  };

  /// Where the cable leaves a plug that is in the side of something at [at].
  static Offset plugEnd(
    Offset at, {
    required bool isRight,
    required double scale,
  }) => at.translate((isRight ? 16.5 : -16.5) * scale, 39 * scale);

  /// The same board while its pedals slide to their places: the left side of
  /// each is at [lefts] now, and the cables go along.
  BoardPlan sliding(List<double> lefts) {
    final now = [
      for (final (index, rect) in pedals.indexed)
        Rect.fromLTWH(lefts[index], rect.top, rect.width, rect.height),
    ];
    return BoardPlan._(
      width: width,
      source: source,
      pedals: now,
      sliders: sliders,
      beside: beside,
      add: add,
      speaker: speaker,
      plugScale: plugScale,
      wires: _wiring.through(now),
      wiring: _wiring,
    );
  }

  /// The width of it all. It scrolls when that is more than the board has.
  final double width;

  /// The disc of what comes in.
  final Rect source;

  /// The pedals, in their order.
  final List<Rect> pedals;

  /// The top of the sliders, one line for all of them.
  final double sliders;

  /// How much wider than its pedal each slider is, on both sides.
  final List<double> beside;

  /// The button that adds a pedal.
  final Rect add;

  /// The top left corner of the speaker.
  final Offset speaker;

  /// The size of the plugs against their own.
  final double plugScale;

  /// The plugs, in the order of the cables.
  List<CablePlug> get plugs => _wires.plugs;

  /// The sockets to draw over the pedals.
  List<Rect> get sockets => _wires.sockets;

  /// The cables, from the left.
  List<CableRun> get cables => _wires.cables;

  final _Wires _wires;
  final _Wiring _wiring;

  @override
  List<Object?> get props => [
    width,
    source,
    pedals,
    sliders,
    beside,
    add,
    speaker,
    plugScale,
    plugs,
    sockets,
    cables,
  ];
}

/// What a board's cables need to know beside where its pedals are.
class const _Wiring({
  required final List<FxStompFaceKind> kinds,

  /// The size of the pedals against their own.
  required final double unit,

  /// The height of the sockets.
  required final double jack,
  required final double gap,
  required final double plugScale,
  required final Offset speakerJack,
  required final Rect source,

  /// The button that adds a pedal, or null without one.
  required final Rect? add,
}) {
  /// The cables through [pedals], from left to right.
  _Wires through(List<Rect> pedals) {
    final plugs = <CablePlug>[];
    final cables = <CableRun>[];
    var from = _sideways(source.centerRight.translate(8, 0), gap * .8);
    CableEnd plugged(Offset at, {required bool isRight}) {
      plugs.add((at: at, isRight: isRight));
      final end = BoardPlan.plugEnd(at, isRight: isRight, scale: plugScale);
      return (at: end, toward: end.translate(0, 46 * plugScale + 14));
    }

    for (final pedal in pedals) {
      cables.add((
        from: from,
        to: plugged(Offset(pedal.left + 6 * unit, jack), isRight: false),
      ));
      from = plugged(Offset(pedal.right - 6 * unit, jack), isRight: true);
    }
    if (add case final add?) {
      cables.add((from: from, to: _sideways(add.centerLeft, -gap * .5)));
      from = _sideways(add.centerRight, gap * .5);
    }
    cables.add((from: from, to: plugged(speakerJack, isRight: false)));
    return (
      plugs: plugs,
      sockets: [
        for (final (index, kind) in kinds.indexed)
          // The treadles have theirs in the picture.
          if (kind != FxStompFaceKind.treadle)
            ..._socketsOf(
              pedals[index].left + 6 * unit,
              pedals[index].right - 6 * unit,
              unit * BoardPlan._shareOf(kind),
            ),
      ],
      cables: cables,
    );
  }

  static CableEnd _sideways(Offset at, double by) =>
      (at: at, toward: at.translate(by, 0));

  /// The two of a pedal whose body reaches from [left] to [right].
  List<Rect> _socketsOf(double left, double right, double scale) {
    final size = const Size(26, 56) * scale;
    final top = jack - size.height / 2;
    return [Offset(left, top) & size, Offset(right - size.width, top) & size];
  }
}
