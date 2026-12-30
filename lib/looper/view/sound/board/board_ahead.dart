import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/laid_unseen.dart';
import 'package:segno/common/still_picture.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/sound/board/board_closeup.dart';
import 'package:segno/looper/view/sound/board/board_controls.dart';
import 'package:segno/looper/view/sound/board/board_motion.dart';
import 'package:segno/looper/view/sound/board/board_pedals.dart';
import 'package:segno/looper/view/sound/board/board_strip.dart';

/// Where a pedal of [size] stands when it is seen close up.
BoardPose boardClosePose(Size size) {
  final scale = math.min(700 / size.height, 1.05);
  return (
    x: 420 - size.width * scale / 2,
    y: 488 - size.height * scale / 2,
    scale: scale,
    opacity: 1,
  );
}

/// Where the controls of the pedal seen close up are.
const Rect boardCloseUpPlace = Rect.fromLTWH(800, 112, 1080, 740);

/// Lays out what a close-up of each of [pedals] shows, unseen, while the board
/// is at rest (SEG-251): the pedal's large picture, the small ones along the
/// bottom, and the controls with their letters.
///
/// Drawn for the first time as the close-up opens, they are more than the
/// console can draw in one frame, and the pedal stops for a moment on its way.
/// One is prepared at a time, so no frame here does much either.
class BoardAhead extends StatefulWidget {
  /// Creates a [BoardAhead].
  const new({required this.pedals, required this.resting, super.key});

  /// The pedals that can be opened, those of one chain together.
  final List<List<BoardPedal>> pedals;

  /// Whether nothing is open over the board or in the player's hand.
  final bool resting;

  @override
  State<BoardAhead> createState() => _BoardAheadState();
}

/// What a close-up shows that is prepared by itself.
enum _Part { thumbs, pedal, controls }

/// One thing to prepare: a [_Part] of the close-up of each of these pedals.
/// `key` says what it looks like.
typedef _Piece = ({_Part part, List<BoardPedal> pedals, String key});

class _BoardAheadState extends State<BoardAhead> {
  /// How long the board has to be at rest first.
  static const _wait = Duration(milliseconds: 400);

  /// How many frames a piece stays besides one for each of its pictures: it is
  /// laid out, found to be at rest, and drawn once whole.
  static const _frames = 5;

  final Set<String> _done = {};
  Timer? _rests;
  int? _frame;
  int _left = 0;

  /// What is being prepared.
  _Piece? _now;

  @override
  void initState() {
    super.initState();
    if (widget.resting) _rests = Timer(_wait, _next);
  }

  @override
  void didUpdateWidget(BoardAhead oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.resting) {
      _stop();
      _now = null;
    } else if (_rests == null && _missing != null) {
      _rests = Timer(_wait, _next);
    }
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  void _stop() {
    _rests?.cancel();
    _rests = null;
    if (_frame case final frame?) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(frame);
    }
    _frame = null;
  }

  /// The first piece that is not prepared.
  _Piece? get _missing =>
      [
            for (final run in widget.pedals) ...[
              // A pedal alone has no others along the bottom.
              if (run.length > 1) (_Part.thumbs, run),
              for (final pedal in run) ...[
                (_Part.pedal, [pedal]),
                (_Part.controls, [pedal]),
              ],
            ],
          ]
          .map(
            (each) => (
              part: each.$1,
              pedals: each.$2,
              key: [
                each.$1.name,
                for (final pedal in each.$2)
                  '${pedal.id} ${pedal.fx.typeCode} ${pedal.on}',
              ].join(' '),
            ),
          )
          .where((piece) => !_done.contains(piece.key))
          .firstOrNull;

  /// Leaves the piece that is ready, and starts on the next.
  void _next() {
    if (_now case final ready?) _done.add(ready.key);
    final next = _missing;
    setState(() => _now = next);
    if (next == null) {
      _rests = null;
      return;
    }
    _left = _frames + next.pedals.length;
    _count();
  }

  void _count() =>
      _frame = SchedulerBinding.instance.scheduleFrameCallback((_) {
        _frame = null;
        if (_left-- > 0) {
          _count();
        } else {
          _next();
        }
      });

  @override
  Widget build(BuildContext context) {
    final piece = _now;
    if (piece == null) return const SizedBox.shrink();
    final (:part, :pedals, :key) = piece;
    return LaidUnseen(
      child: StillPicturesInTurn(
        key: ValueKey(key),
        child: switch (part) {
          _Part.thumbs => Align(
            alignment: Alignment.bottomCenter,
            child: BoardThumbs(
              pedals: pedals,
              selected: pedals.first.id,
              onTap: (_) {},
            ),
          ),
          _Part.pedal => _Large(pedal: pedals.single),
          _Part.controls => _Controls(pedal: pedals.single),
        },
      ),
    );
  }
}

/// [pedal]'s picture where it stands close up.
class _Large extends StatelessWidget {
  const new({required this.pedal});

  final BoardPedal pedal;

  @override
  Widget build(BuildContext context) {
    final size = pedal.kind.size;
    final at = boardClosePose(size);
    return Stack(
      children: [
        Positioned(
          left: 0,
          top: 0,
          width: size.width,
          height: size.height,
          child: Transform(
            transform: boardTransform(at.x, at.y, at.scale),
            child: BoardPedalArt(pedal: pedal),
          ),
        ),
      ],
    );
  }
}

/// [pedal]'s controls where they are once they have slid in.
class _Controls extends StatefulWidget {
  const new({required this.pedal});

  final BoardPedal pedal;

  @override
  State<_Controls> createState() => _ControlsState();
}

class _ControlsState extends State<_Controls> {
  /// A picture of them has every letter drawn, which a clip would leave out.
  final _picture = SnapshotController(allowSnapshotting: true);

  @override
  void dispose() {
    _picture.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned.fromRect(
        rect: boardCloseUpPlace,
        child: SnapshotWidget(
          controller: _picture,
          mode: SnapshotMode.permissive,
          child: BoardCloseUp(
            pedal: widget.pedal,
            controls: boardControls(context.l10n, widget.pedal.fx),
            selected: 0,
            copying: false,
            onSelect: (_) {},
            onSet: (_, _) {},
            onKept: (_) {},
            onChoose: (_) {},
            onSwap: () {},
            onCopy: () {},
            onReset: () {},
            onFootswitch: () {},
            onRemove: () {},
          ),
        ),
      ),
    ],
  );
}
