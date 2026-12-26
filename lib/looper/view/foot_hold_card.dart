import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// The sizes of a hold card: under a track pedal's card in a column, or
/// under a pedal of the row beneath the columns.
enum FootHoldSize {
  /// Under a track pedal: 52 high, radius 12, a 12 px tag 12 from the left.
  track(
    height: 52,
    radius: 12,
    tagLeft: 12,
    tagSize: 12,
    tagPadding: EdgeInsets.symmetric(horizontal: 5, vertical: 2),
    padding: 14,
  ),

  /// Under a pedal of the row: 46 high, radius 10, a 13 px tag 10 from the
  /// left.
  row(
    height: 46,
    radius: 10,
    tagLeft: 10,
    tagSize: 13,
    tagPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    padding: 12,
  );

  new({
    required this.height,
    required this.radius,
    required this.tagLeft,
    required this.tagSize,
    required this.tagPadding,
    required this.padding,
  });

  /// The card's height.
  final double height;

  /// Its corner radius.
  final double radius;

  /// The HOLD tag's distance from the card's left edge.
  final double tagLeft;

  /// The tag's text size.
  final double tagSize;

  /// The tag's padding.
  final EdgeInsets tagPadding;

  /// The space the action keeps from the card's right edge.
  final double padding;
}

/// One frame of a hold card's fill (`animations/src/hold-fill.html`).
@immutable
class FootHoldFrame {
  /// Creates a frame.
  const new({
    this.progress = 0,
    this.opacity = 1,
    this.scale = 1,
    this.flash = 0,
    this.edge = 0,
  });

  /// How far the fill has come, 0 to 1, from the left.
  final double progress;

  /// The fill's opacity: it fades out after a fired hold.
  final double opacity;

  /// The card's scale.
  final double scale;

  /// The white flash over the card as the hold fires.
  final double flash;

  /// The white leading edge's strength, 0 to 1.
  final double edge;

  /// No fill.
  static const FootHoldFrame idle = FootHoldFrame();
}

/// How a hold card's fill is moving.
enum FootHoldPhase {
  /// Nothing is held.
  idle,

  /// The pedal is held: the fill runs over the hold time.
  holding,

  /// The hold fired: the card pops, flashes and the fill fades.
  fired,

  /// The pedal was let go first: the fill drains back.
  released,
}

/// The fill's timings, from the owner's study.
abstract final class FootHoldTiming {
  /// The drain after an early release, and the fade after a fired hold.
  static const Duration back = Duration(milliseconds: 150);

  /// The pop up to its peak after the hold fires.
  static const Duration popUp = Duration(milliseconds: 70);

  /// The pop's settle back to rest, with a small overshoot.
  static const Duration popDown = Duration(milliseconds: 190);

  /// The white flash's fade.
  static const Duration flash = Duration(milliseconds: 220);

  /// How long a fired card stays full before its fill fades.
  static const Duration full = Duration(milliseconds: 400);

  /// How long a fired card moves in all.
  static Duration get fired => full + back;
}

double _easeOut(double x) => 1 - math.pow(1 - x, 3).toDouble();

double _easeOutBack(double x) {
  const c = 1.7;
  return 1 + (c + 1) * math.pow(x - 1, 3) + c * math.pow(x - 1, 2);
}

double _ms(Duration duration) => duration.inMicroseconds / 1000;

/// The frame [elapsed] into [phase]. [threshold] is the hold time, after
/// a [pause] in which the fill has not started; [from] is the progress an
/// early release drains from. With [reduced] motion the card neither scales
/// nor flashes; the fill still shows the hold's progress.
FootHoldFrame footHoldFrame({
  required FootHoldPhase phase,
  required Duration elapsed,
  required Duration threshold,
  Duration pause = Duration.zero,
  double from = 0,
  bool reduced = false,
}) {
  final t = _ms(elapsed);
  final FootHoldFrame frame;
  switch (phase) {
    case FootHoldPhase.idle:
      return FootHoldFrame.idle;
    case FootHoldPhase.holding:
      final p = ((t - _ms(pause)) / math.max(1, _ms(threshold))).clamp(
        0.0,
        1.0,
      );
      frame = FootHoldFrame(progress: p, scale: 1 + 0.03 * p, edge: 1);
    case FootHoldPhase.fired:
      final up = _ms(FootHoldTiming.popUp);
      final pop = up + _ms(FootHoldTiming.popDown);
      final full = _ms(FootHoldTiming.full);
      final back = _ms(FootHoldTiming.back);
      if (t < pop) {
        frame = FootHoldFrame(
          progress: 1,
          scale: t < up
              ? 1.03 + 0.05 * _easeOut(t / up)
              : 1.08 - 0.08 * _easeOutBack((t - up) / (pop - up)),
          flash:
              0.55 * (1 - _easeOut(math.min(1, t / _ms(FootHoldTiming.flash)))),
        );
      } else if (t < full) {
        frame = const FootHoldFrame(progress: 1);
      } else if (t < full + back) {
        frame = FootHoldFrame(
          progress: 1,
          opacity: 1 - _easeOut((t - full) / back),
        );
      } else {
        return FootHoldFrame.idle;
      }
    case FootHoldPhase.released:
      final back = _ms(FootHoldTiming.back);
      if (t >= back) return FootHoldFrame.idle;
      final q = _easeOut(t / back);
      frame = FootHoldFrame(
        progress: from * (1 - q),
        scale: 1 + 0.03 * from * (1 - q),
        edge: 1 - q,
      );
  }
  if (!reduced) return frame;
  return FootHoldFrame(
    progress: frame.progress,
    opacity: frame.opacity,
    edge: frame.edge,
  );
}

/// A pedal's Hold: a dark card edged in [colour], the HOLD tag pinned at
/// its left, and the action centred in the whole card (moved right only
/// where it would meet the tag). While the pedal is held the card fills
/// from the left in [colour] over the hold time, pops when the hold fires,
/// and drains back when the pedal is let go first.
class FootHoldCard extends StatefulWidget {
  /// Creates a [FootHoldCard].
  const new({
    required this.button,
    required this.text,
    required this.colour,
    required this.size,
    this.textColour,
    this.pause = Duration.zero,
    super.key,
  });

  /// The pedal whose Hold this is.
  final PedalButton button;

  /// What the Hold does.
  final String text;

  /// The edge, the tag and the fill.
  final Color colour;

  /// The card's sizes.
  final FootHoldSize size;

  /// The action's colour before the fill reaches it, or null for the usual one.
  final Color? textColour;

  /// How long a held pedal waits before the fill starts, so the fill ends
  /// when the hold fires.
  final Duration pause;

  @override
  State<FootHoldCard> createState() => _FootHoldCardState();
}

class _FootHoldCardState extends State<FootHoldCard>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker((elapsed) {
    setState(() {
      _elapsed = elapsed;
      if (_done) {
        _ticker.stop();
        _phase = FootHoldPhase.idle;
        _elapsed = Duration.zero;
      }
    });
  });
  FootHoldPhase _phase = FootHoldPhase.idle;
  Duration _elapsed = Duration.zero;
  double _from = 0;

  Duration get _threshold => context.read<ControlCubit>().state.holdThreshold;

  bool get _done => switch (_phase) {
    FootHoldPhase.idle => true,
    FootHoldPhase.holding => false,
    FootHoldPhase.fired => _elapsed >= FootHoldTiming.fired,
    FootHoldPhase.released => _elapsed >= FootHoldTiming.back,
  };

  void _start(FootHoldPhase phase) {
    _ticker.stop();
    setState(() {
      _phase = phase;
      _elapsed = Duration.zero;
    });
    _ticker.start();
  }

  /// The hold settled, or the engine answered the edit it ran.
  void _onSettled() {
    if (_phase != FootHoldPhase.holding) return;
    _from = footHoldFrame(
      phase: _phase,
      elapsed: _elapsed,
      threshold: _threshold,
      pause: widget.pause,
    ).progress;
    // A hold that fires is settled just before it says so: wait for that
    // word before draining. One whose edit still runs stays full.
    scheduleMicrotask(() {
      if (!mounted) return;
      final state = context.read<ControlCubit>().state;
      if (_phase == FootHoldPhase.holding &&
          !state.pendingHolds.contains(widget.button) &&
          !state.runningHolds.contains(widget.button)) {
        _start(FootHoldPhase.released);
      }
    });
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final frame = footHoldFrame(
      phase: _phase,
      elapsed: _elapsed,
      threshold: context.select<ControlCubit, Duration>(
        (cubit) => cubit.state.holdThreshold,
      ),
      pause: widget.pause,
      from: _from,
      reduced: reduced,
    );
    final size = widget.size;
    final colour = widget.colour;
    final tag = context.l10n.footHoldTag;
    return MultiBlocListener(
      listeners: [
        BlocListener<ControlCubit, ControlState>(
          listenWhen: (before, after) =>
              before.pendingHolds.contains(widget.button) !=
              after.pendingHolds.contains(widget.button),
          listener: (_, state) => state.pendingHolds.contains(widget.button)
              ? _start(FootHoldPhase.holding)
              : _onSettled(),
        ),
        BlocListener<ControlCubit, ControlState>(
          listenWhen: (before, after) =>
              before.runningHolds.contains(widget.button) &&
              !after.runningHolds.contains(widget.button),
          listener: (_, _) => _onSettled(),
        ),
        BlocListener<ControlCubit, ControlState>(
          listenWhen: (before, after) =>
              before.holdFirings != after.holdFirings &&
              after.firedHold == widget.button,
          listener: (_, _) => _start(FootHoldPhase.fired),
        ),
      ],
      child: Transform.scale(
        scale: frame.scale,
        child: SizedBox(
          key: Key('foot_hold_${widget.button.name}'),
          height: size.height,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: context.stagePalette.holdRow,
              borderRadius: BorderRadius.circular(size.radius),
              border: Border.all(width: 2, color: colour),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(size.radius - 2),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _HoldLine(
                    size: size,
                    tag: tag,
                    text: widget.text,
                    tagColour: colour,
                    tagText: context.stagePalette.onCard,
                    textColour: widget.textColour ?? context.stagePalette.ink,
                  ),
                  if (frame.progress > 0)
                    Opacity(
                      key: const Key('foot_hold_fill'),
                      opacity: frame.opacity,
                      child: ClipRect(
                        clipper: _FillClip(frame.progress),
                        child: ColoredBox(
                          color: colour,
                          child: _HoldLine(
                            size: size,
                            tag: tag,
                            text: widget.text,
                            tagColour: context.stagePalette.onCard,
                            tagText: colour,
                            textColour: context.stagePalette.onCard,
                          ),
                        ),
                      ),
                    ),
                  if (frame.progress > 0 &&
                      frame.progress < 1 &&
                      frame.edge > 0)
                    _LeadingEdge(
                      progress: frame.progress,
                      strength: frame.edge,
                      colour: colour,
                    ),
                  if (frame.flash > 0)
                    IgnorePointer(
                      child: ColoredBox(
                        color: context.stagePalette.ink.withValues(
                          alpha: frame.flash,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shows the left [progress] of the card.
class _FillClip extends CustomClipper<Rect> {
  new(this.progress);

  final double progress;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * progress, size.height);

  @override
  bool shouldReclip(_FillClip oldClipper) => oldClipper.progress != progress;
}

/// The fill's 4 px white leading edge, glowing in the pedal's colour.
class _LeadingEdge extends StatelessWidget {
  const new({
    required this.progress,
    required this.strength,
    required this.colour,
  });

  final double progress;
  final double strength;
  final Color colour;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => Stack(
      children: [
        Positioned(
          left: constraints.maxWidth * progress - 2,
          top: 0,
          bottom: 0,
          width: 4,
          child: Opacity(
            opacity: 0.85 * strength,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: context.stagePalette.ink,
                boxShadow: [
                  BoxShadow(color: colour, blurRadius: 14, spreadRadius: 4),
                ],
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

/// The tag pinned at the left and the action centred in the card.
class _HoldLine extends StatelessWidget {
  const new({
    required this.size,
    required this.tag,
    required this.text,
    required this.tagColour,
    required this.tagText,
    required this.textColour,
  });

  final FootHoldSize size;
  final String tag;
  final String text;
  final Color tagColour;
  final Color tagText;
  final Color textColour;

  @override
  Widget build(BuildContext context) => CustomMultiChildLayout(
    delegate: _HoldLayout(size),
    children: [
      LayoutId(
        id: _HoldSlot.tag,
        child: Container(
          padding: size.tagPadding,
          decoration: BoxDecoration(
            color: tagColour,
            borderRadius: BorderRadius.circular(5),
          ),
          child: AppText(
            tag,
            maxLines: 1,
            style: TextStyle(
              fontSize: size.tagSize,
              height: 1.2,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.2,
              color: tagText,
            ),
          ),
        ),
      ),
      LayoutId(
        id: _HoldSlot.text,
        child: FootSwap(
          child: FittedBox(
            key: ValueKey(text),
            fit: BoxFit.scaleDown,
            child: AppText(
              text,
              maxLines: 1,
              style: TextStyle(
                fontSize: 24,
                height: 1.2,
                fontWeight: FontWeight.w700,
                color: textColour,
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

enum _HoldSlot { tag, text }

/// The tag at [FootHoldSize.tagLeft]; the action centred in the whole card,
/// or just right of the tag when centring would meet it.
class _HoldLayout extends MultiChildLayoutDelegate {
  new(this.size);

  /// The gap kept between the tag and the action.
  static const double gap = 12;

  final FootHoldSize size;

  @override
  void performLayout(Size area) {
    final tag = layoutChild(_HoldSlot.tag, BoxConstraints.loose(area));
    positionChild(
      _HoldSlot.tag,
      Offset(size.tagLeft, (area.height - tag.height) / 2),
    );
    final start = size.tagLeft + tag.width + gap;
    final room = math.max(0, area.width - start - size.padding).toDouble();
    final text = layoutChild(
      _HoldSlot.text,
      BoxConstraints(maxWidth: room, maxHeight: area.height),
    );
    positionChild(
      _HoldSlot.text,
      Offset(
        math.max((area.width - text.width) / 2, start),
        (area.height - text.height) / 2,
      ),
    );
  }

  @override
  bool shouldRelayout(_HoldLayout oldDelegate) => oldDelegate.size != size;
}

/// A label that changes on the same button (brief rule 7): the old words
/// fade out over the first half of 160 ms and the new ones fade in over the
/// second, never both at once. Each child carries a key of its words.
class FootSwap extends StatelessWidget {
  /// Creates a [FootSwap].
  const new({required this.child, super.key});

  /// The words.
  final Widget child;

  /// The incoming child runs 0 to 1 and the outgoing one 1 to 0, so the
  /// same interval shows each only in its own half.
  static const Curve _half = Interval(0.5, 1, curve: Curves.easeOut);

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: const Duration(milliseconds: 160),
    transitionBuilder: (child, animation) => FadeTransition(
      opacity: CurvedAnimation(parent: animation, curve: _half),
      child: child,
    ),
    layoutBuilder: (current, previous) =>
        Stack(alignment: Alignment.center, children: [...previous, ?current]),
    child: child,
  );
}
