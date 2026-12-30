import 'dart:math' as math;

import 'package:companion/sounds/board/board_cables.dart';
import 'package:companion/sounds/board/board_plan.dart';
import 'package:companion/sounds/board/board_source.dart';
import 'package:companion/sounds/board/board_speaker.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_art/pedal_art.dart';

/// A pedal of a [MovingBoard]: an id that it keeps wherever it goes, and the
/// enclosure it has.
typedef MovingPedal = ({String id, FxStompFaceKind kind});

/// Pedals on the cable from where it comes from to the speaker, for a finger to
/// put in another order: one that is held lifts, the others make room, and it
/// stays where the finger lets go. It scrolls sideways when the pedals need
/// more room, also by itself while a held one is at its edge.
///
/// It only says where a pedal went ([onMove]). Its owner gives it the [pedals]
/// in the new order, or the old one again when that cannot be, and they slide
/// there.
class const MovingBoard({
  required final Size size,

  /// The pedals, from left to right.
  required final List<MovingPedal> pedals,
  required final CompanionIcons sourceIcon,
  required final String sourceName,
  required final Widget speaker,
  required final SpeakerSizes speakerSizes,

  /// The height of what [knobBuilder] makes.
  required final double under,
  required final Color color,
  required final bool isRunning,

  /// The pedal at an index of [pedals].
  required final Widget Function(
    BuildContext context,
    int index, {
    required bool isLifted,
  })
  pedalBuilder,

  /// What is under the pedal at an index of [pedals]. It is not there while the
  /// pedal is held.
  required final IndexedWidgetBuilder knobBuilder,

  /// The pedal at `from` was put where `to` of the others stand before it.
  required final void Function(int from, int to) onMove,

  /// The button at the end of the pedals, or null for none.
  final Widget? add,
  super.key,
}) extends StatefulWidget {
  @override
  State<MovingBoard> createState() => _MovingBoardState();
}

class _MovingBoardState extends State<MovingBoard>
    with SingleTickerProviderStateMixin {
  /// How long a finger rests on a pedal before it lifts.
  static const Duration _hold = Duration(milliseconds: 320);

  /// How fast a held pedal at the edge scrolls the board: pixels a second, for
  /// each that it is past the edge.
  static const double _scrollSpeed = 25;

  /// The slide of the pedals to their places.
  late final AnimationController _slide = AnimationController(
    vsync: this,
    duration: Durations.short4,
    value: 1,
  )..addStatusListener(_slid);

  /// The left side of the held pedal.
  final ValueNotifier<double> _heldLeft = ValueNotifier(0);
  late final Listenable _motion = Listenable.merge([_slide, _heldLeft]);
  final GlobalKey _content = GlobalKey();

  /// The ids of the pedals in the order that shows, and where that puts them.
  late List<String> _order = [for (final pedal in widget.pedals) pedal.id];
  late BoardPlan _plan = _planned();

  /// Where each pedal began to slide.
  Map<String, double> _from = const {};

  /// The held pedal, and how many of the others stand before it now.
  String? _held;
  int _to = 0;

  /// The pedal that lies over everything: the held one, and one that was let
  /// go until it is in its place.
  String? _top;

  /// How far from its place [_top] was let go.
  double _landing = 0;

  /// Where the finger is, and how far from the left side of the pedal it took
  /// it.
  Offset _finger = Offset.zero;
  double _grab = 0;

  ScrollPosition? _scrolled;
  EdgeDraggingAutoScroller? _scroller;
  bool _isStill = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isStill = context.isStill;
  }

  @override
  void didUpdateWidget(MovingBoard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final ids = {for (final pedal in widget.pedals) pedal.id};
    _rename();
    // Somebody else took it off.
    if (_held case final held? when !ids.contains(held)) _forgetHeld();
    _arrange(
      slides: widget.size == oldWidget.size && setEquals(ids, _order.toSet()),
    );
  }

  @override
  void dispose() {
    _stopScrolling();
    _slide.dispose();
    _heldLeft.dispose();
    super.dispose();
  }

  /// Takes a pedal that has another id than before, but is where it was, for
  /// the same one. The console gives a pedal another when it goes from what an
  /// input recorded to what the track adds, and it may slide there still.
  void _rename() {
    if (_order.length != widget.pedals.length) return;
    final now = {
      for (final (index, id) in _order.indexed)
        if (widget.pedals[index].id != id) id: widget.pedals[index].id,
    };
    if (now.length != 1) return;
    final MapEntry(key: old, value: id) = now.entries.single;
    if (old == _held) return;
    _order[_order.indexOf(old)] = id;
    if (_from[old] case final place?) _from = {..._from, id: place};
    if (_top == old) _top = id;
  }

  BoardPlan _planned() {
    final kinds = {for (final (:id, :kind) in widget.pedals) id: kind};
    return BoardPlan.of(
      widget.size,
      kinds: [for (final id in _order) kinds[id]!],
      speakerHeight: widget.speakerSizes.height,
      cabinet: widget.speakerSizes.cabinet,
      under: widget.under,
      hasAdd: widget.add != null,
    );
  }

  /// Puts the pedals in the order of the owner, with the held one where the
  /// finger has it. They slide there when [slides], and are there at once
  /// otherwise.
  void _arrange({required bool slides}) {
    final before = {
      for (final id in _order)
        // The place of the held one goes ahead of the others.
        if (id != _held) id: _leftOf(id),
    };
    final order = [for (final pedal in widget.pedals) pedal.id];
    if (_held case final held?) {
      order.remove(held);
      _to = math.min(_to, order.length);
      order.insert(_to, held);
    }
    final hasMoved = !listEquals(order, _order);
    _order = order;
    _plan = _planned();
    if (!slides) {
      _from = const {};
      _slide.value = 1;
    } else if (hasMoved) {
      _slideFrom(before);
    }
  }

  /// Slides every pedal from where [places] has it.
  void _slideFrom(Map<String, double> places, {double landing = 0}) {
    _from = places;
    _landing = landing;
    if (_isStill) {
      _slide.value = 1;
      _top = _held;
    } else {
      _slide.forward(from: 0).ignore();
    }
  }

  void _slid(AnimationStatus status) {
    if (status.isCompleted && _top != _held) setState(() => _top = _held);
  }

  double get _slidePart => Easing.standard.transform(_slide.value);

  Rect _rectOf(String id) => _plan.pedals[_order.indexOf(id)];

  double _besideOf(String id) => _plan.beside[_order.indexOf(id)];

  /// The left side of the place of the pedal [id] as it is drawn now.
  double _placeOf(String id) {
    final place = _rectOf(id).left;
    final from = _from[id] ?? place;
    return from + (place - from) * _slidePart;
  }

  /// The left side of the pedal [id] as it is drawn now.
  double _leftOf(String id) => id == _held
      ? _heldLeft.value
      : _placeOf(id) + (id == _top ? _landing * (1 - _slidePart) : 0);

  // The finger.

  RenderBox get _board =>
      _content.currentContext!.findRenderObject()! as RenderBox;

  Drag? _lift(String id, Offset at) {
    // One at a time.
    if (_held != null) return null;
    _finger = at;
    _heldLeft.value = _leftOf(id);
    _grab = _board.globalToLocal(at).dx - _heldLeft.value;
    final scrollable = Scrollable.of(_content.currentContext!);
    _scroller = EdgeDraggingAutoScroller(
      scrollable,
      velocityScalar: _scrollSpeed,
    );
    _scrolled = scrollable.position..addListener(_follow);
    setState(() {
      _held = _top = id;
      _to = _order.indexOf(id);
    });
    return _Carry(this, id);
  }

  void _carry(Offset by) {
    _finger += by;
    _follow();
  }

  /// Puts the held pedal under the finger, and the others around it.
  void _follow() {
    final board = _board;
    final left = _heldLeft.value = board.globalToLocal(_finger).dx - _grab;
    final at = _order.indexOf(_held!);
    final place = _plan.pedals[at];
    final right = left + place.width;
    // Past the middle of another one it changes places with it.
    final first = _plan.pedals.indexWhere((other) => left < other.center.dx);
    final last = _plan.pedals.lastIndexWhere(
      (other) => right > other.center.dx,
    );
    final to = first >= 0 && first < at ? first : math.max(last, at);
    if (to != at) {
      setState(() {
        _to = to;
        _arrange(slides: true);
      });
    }
    _scroller?.startAutoScrollIfNecessary(
      // Only its sides count, and a low board is no higher than a pedal.
      board.localToGlobal(Offset(left, place.center.dy)) & Size(place.width, 1),
    );
  }

  /// The finger lets go. The pedal stays there when [moves], and goes back
  /// otherwise.
  void _drop({required bool moves}) {
    final held = _held!;
    final from = widget.pedals.indexWhere((pedal) => pedal.id == held);
    final to = _order.indexOf(held);
    final left = _heldLeft.value;
    setState(() {
      _forgetHeld();
      if (!moves) _arrange(slides: true);
      _slideFrom({
        for (final id in _order)
          if (id != held) id: _placeOf(id),
      }, landing: left - _rectOf(held).left);
    });
    if (moves && to != from) widget.onMove(from, to);
  }

  void _forgetHeld() {
    _held = null;
    _stopScrolling();
  }

  void _stopScrolling() {
    _scroller?.stopAutoScroll();
    _scroller = null;
    _scrolled?.removeListener(_follow);
    _scrolled = null;
  }

  // A screen reader.

  /// The same moves that the framework's own reorderable lists offer, in its
  /// words.
  Map<CustomSemanticsAction, VoidCallback> _movesOf(int index) {
    final words = WidgetsLocalizations.of(context);
    final last = widget.pedals.length - 1;
    return {
      if (index > 0) ...{
        CustomSemanticsAction(label: words.reorderItemToStart): () =>
            widget.onMove(index, 0),
        CustomSemanticsAction(label: words.reorderItemLeft): () =>
            widget.onMove(index, index - 1),
      },
      if (index < last) ...{
        CustomSemanticsAction(label: words.reorderItemRight): () =>
            widget.onMove(index, index + 1),
        CustomSemanticsAction(label: words.reorderItemToEnd): () =>
            widget.onMove(index, last),
      },
    };
  }

  @override
  Widget build(BuildContext context) {
    final plan = _plan;
    final pedals = [
      for (final (index, (:id, kind: _)) in widget.pedals.indexed)
        Positioned.fromRect(
          key: ValueKey(('pedal', id)),
          rect: _rectOf(id),
          child: ListenableBuilder(
            listenable: _motion,
            builder: (context, child) => Transform.translate(
              offset: Offset(_leftOf(id) - _rectOf(id).left, 0),
              child: child,
            ),
            child: RawGestureDetector(
              gestures: {
                DelayedMultiDragGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<
                      DelayedMultiDragGestureRecognizer
                    >(
                      () => DelayedMultiDragGestureRecognizer(delay: _hold),
                      (recognizer) =>
                          recognizer.onStart = (at) => _lift(id, at),
                    ),
              },
              child: MergeSemantics(
                child: Semantics(
                  customSemanticsActions: _movesOf(index),
                  child: _Lifted(
                    isLifted: id == _held,
                    child: widget.pedalBuilder(
                      context,
                      index,
                      isLifted: id == _held,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
    ];
    final top = widget.pedals.indexWhere((pedal) => pedal.id == _top);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SizedBox(
        key: _content,
        width: plan.width,
        height: widget.size.height,
        // Everything has a key: what lies on top changes.
        child: Stack(
          children: [
            Positioned(
              key: const ValueKey('source'),
              left: plan.source.left,
              top: plan.source.top,
              width: plan.source.width,
              child: BoardSource(
                icon: widget.sourceIcon,
                name: widget.sourceName,
                color: widget.color,
                size: plan.source.width,
              ),
            ),
            for (final (index, pedal) in pedals.indexed)
              if (index != top) pedal,
            Positioned.fill(
              key: const ValueKey('cables'),
              child: ListenableBuilder(
                listenable: _slide,
                builder: (context, _) => BoardCables(
                  plan: _slide.isCompleted
                      ? _plan
                      : _plan.sliding([for (final id in _order) _placeOf(id)]),
                  color: widget.color,
                  isRunning: widget.isRunning,
                ),
              ),
            ),
            for (final (index, (:id, kind: _)) in widget.pedals.indexed)
              Positioned(
                key: ValueKey(('knob', id)),
                left: _rectOf(id).left - _besideOf(id),
                top: plan.sliders,
                width: _rectOf(id).width + _besideOf(id) * 2,
                child: ListenableBuilder(
                  listenable: _slide,
                  builder: (context, child) => Transform.translate(
                    offset: Offset(_placeOf(id) - _rectOf(id).left, 0),
                    child: child,
                  ),
                  child: IgnorePointer(
                    ignoring: id == _held,
                    child: AnimatedOpacity(
                      opacity: id == _held ? 0 : 1,
                      duration: _isStill ? Duration.zero : Durations.short3,
                      child: widget.knobBuilder(context, index),
                    ),
                  ),
                ),
              ),
            if (widget.add case final add?)
              Positioned.fromRect(
                key: const ValueKey('add'),
                rect: plan.add,
                child: add,
              ),
            Positioned(
              key: const ValueKey('speaker'),
              left: plan.speaker.dx,
              top: plan.speaker.dy,
              width: BoardPlan.speakerWidth,
              child: widget.speaker,
            ),
            if (top >= 0) pedals[top],
          ],
        ),
      ),
    );
  }
}

/// A finger that carries the pedal [_id]. It carries nothing any more once the
/// board let the pedal go by itself.
class _Carry extends Drag {
  new(this._board, this._id);

  final _MovingBoardState _board;
  final String _id;

  bool get _isHeld => _board.mounted && _board._held == _id;

  @override
  void update(DragUpdateDetails details) {
    if (_isHeld) _board._carry(details.delta);
  }

  @override
  void end(DragEndDetails details) {
    if (_isHeld) _board._drop(moves: true);
  }

  @override
  void cancel() {
    if (_isHeld) _board._drop(moves: false);
  }
}

/// A pedal that comes off the board while [isLifted]: a little larger, with its
/// shadow far under it.
class const _Lifted({required final bool isLifted, required final Widget child})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final isStill = context.isStill;
    final duration = isStill ? Duration.zero : Durations.short3;
    return AnimatedScale(
      scale: isLifted && !isStill ? 1.06 : 1,
      duration: duration,
      curve: Easing.standard,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            // The body of a pedal is a little narrower than its picture.
            padding: const EdgeInsets.symmetric(horizontal: 9),
            child: AnimatedOpacity(
              opacity: isLifted ? 1 : 0,
              duration: duration,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(
                    context.spacing.tileCorner,
                  ),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x99000000),
                      offset: Offset(0, 18),
                      blurRadius: 22,
                    ),
                  ],
                ),
              ),
            ),
          ),
          child,
        ],
      ),
    );
  }
}
