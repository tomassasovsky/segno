import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart';
import 'package:segno/common/double_tap.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:segno/looper/view/live_meter.dart';
import 'package:segno/looper/view/sound/board/board_cables.dart';
import 'package:segno/looper/view/sound/board/board_glyphs.dart';
import 'package:segno/looper/view/sound/board/board_layout.dart';
import 'package:segno/looper/view/sound/board/board_motion.dart';
import 'package:segno/looper/view/sound/board/board_reads.dart';
import 'package:segno/looper/view/sound/board/board_touch.dart';
import 'package:segno/looper/view/sound/sound_kit.dart';
import 'package:segno/theme/sound_board_palette.dart';
import 'package:segno/theme/theme.dart';

List<BoxShadow> _raised(BuildContext context) => [
  BoxShadow(
    color: context.soundBoardPalette.deepShadow,
    blurRadius: 30,
    offset: const Offset(0, 14),
  ),
];

/// What comes into a board: a disc with its picture over its name, centred
/// at 150 across.
class BoardSource extends StatelessWidget {
  /// Creates a [BoardSource].
  const new({
    required this.glyphs,
    required this.label,
    required this.top,
    this.small = false,
    this.note,
    this.onTap,
    super.key,
  });

  /// Its picture, or two of them.
  final List<BoardGlyph> glyphs;

  /// Its name.
  final String label;

  /// The top of the disc.
  final double top;

  /// Whether it is one of two.
  final bool small;

  /// Smaller words under its name, or null.
  final String? note;

  /// Opens what can be chosen about it, or null.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final side = small ? 112.0 : 150.0;
    final disc = Container(
      width: side,
      height: side,
      decoration: onTap != null
          ? null
          : BoxDecoration(
              shape: BoxShape.circle,
              color: context.soundBoardPalette.disc,
              boxShadow: _raised(context),
            ),
      foregroundDecoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: const Alignment(0, -0.94),
          colors: [
            context.soundBoardPalette.rim,
            context.soundBoardPalette.rimClear,
          ],
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 4,
        children: [
          for (final glyph in glyphs)
            BoardGlyphView(
              glyph: glyph,
              color: context.soundBoardPalette.ink,
              size: glyphs.length > 1
                  ? 52
                  : small
                  ? 56
                  : 74,
            ),
        ],
      ),
    );
    return Positioned(
      left: 20,
      top: top,
      width: 260,
      child: Column(
        children: [
          if (onTap == null)
            disc
          else
            BoardTap(
              semanticLabel: label,
              borderRadius: side / 2,
              shrink: 0.95,
              color: context.soundBoardPalette.disc,
              pressedColor: context.soundBoardPalette.shelfTab,
              shadows: _raised(context),
              into: boardBack,
              onTap: onTap,
              child: disc,
            ),
          SizedBox(height: small ? 10 : 14),
          SizedBox(
            width: 230,
            child: AppText(
              label,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: context.soundBoardPalette.ink,
                fontSize: 28,
                height: 1.2,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (note case final note?)
            SizedBox(
              width: 230,
              child: AppText(
                note,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.soundBoardPalette.muted,
                  fontSize: 24,
                  height: 1.15,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// What comes in for the pedals two inputs share, beside their row: both
/// pictures over [label].
class BoardBothSources extends StatelessWidget {
  /// Creates a [BoardBothSources].
  const new({
    required this.glyphs,
    required this.label,
    required this.centre,
    super.key,
  });

  /// The pictures of the inputs.
  final List<BoardGlyph> glyphs;

  /// What they are called together.
  final String label;

  /// The middle of the row.
  final double centre;

  @override
  Widget build(BuildContext context) => Positioned(
    left: 20,
    top: centre - 44,
    width: 260,
    child: Column(
      spacing: 8,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 10,
          children: [
            for (final glyph in glyphs)
              BoardGlyphView(
                glyph: glyph,
                size: 40,
                color: context.soundBoardPalette.caption,
              ),
          ],
        ),
        AppText(
          label,
          maxLines: 1,
          style: TextStyle(
            color: context.soundBoardPalette.ink,
            fontSize: 26,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );
}

/// The speaker at the end of a board: its ring is the level of [spot], and
/// under it are the outputs it plays through.
class BoardSpeaker extends StatefulWidget {
  /// Creates a [BoardSpeaker].
  const new({
    required this.spot,
    required this.top,
    required this.shown,
    required this.onLevel,
    required this.onLevelKept,
    required this.outputs,
    required this.onOutputs,
    this.width = 360,
    super.key,
  });

  /// Whose level it is.
  final ChainSpot spot;

  /// The top of the cabinet.
  final double top;

  /// Counts the encoder's turns, each of which shows the number for a moment.
  final ValueListenable<int> shown;

  /// Told the level while the ring is turned.
  final ValueChanged<double> onLevel;

  /// Told what the level was before the turn that ended, moved or not.
  final ValueChanged<double> onLevelKept;

  /// Where it plays, in words, a line each. Empty when that is not to be
  /// chosen.
  final List<String> outputs;

  /// Opens the outputs, or null.
  final VoidCallback? onOutputs;

  /// The most room [outputs] can take.
  final double width;

  @override
  State<BoardSpeaker> createState() => _BoardSpeakerState();
}

class _BoardSpeakerState extends State<BoardSpeaker> {
  bool _number = false;
  final DoubleTap _taps = DoubleTap();

  /// Whether the finger's press is the second of a double tap.
  bool _second = false;
  Timer? _hide;
  double? _before;

  /// The last level written: what is on show can be a frame behind it.
  double _to = 0;
  Offset _from = Offset.zero;

  @override
  void initState() {
    super.initState();
    widget.shown.addListener(_turned);
  }

  @override
  void didUpdateWidget(BoardSpeaker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.shown != widget.shown) {
      oldWidget.shown.removeListener(_turned);
      widget.shown.addListener(_turned);
    }
  }

  /// Another board opened under the finger: the turn ends here, and is kept
  /// once the page is built.
  @override
  void dispose() {
    widget.shown.removeListener(_turned);
    _hide?.cancel();
    final before = _before;
    if (before != null) {
      scheduleMicrotask(() => widget.onLevelKept(before));
    }
    super.dispose();
  }

  void _turned() {
    setState(() => _number = true);
    _hideSoon(600);
  }

  /// The number stays a little longer after the encoder than after a finger.
  void _hideSoon([int milliseconds = 500]) {
    _hide?.cancel();
    _hide = Timer(Duration(milliseconds: milliseconds), () {
      if (mounted) setState(() => _number = false);
    });
  }

  void _start(DragDownDetails details) {
    _hide?.cancel();
    _from = details.localPosition;
    _before = readSpotLevel(context, widget.spot);
    _to = _before ?? 0;
    if (_second) _reset();
    setState(() => _number = true);
  }

  /// Back to the level it comes with. The finger can go on from there.
  void _reset() {
    final before = _before;
    if (before == null) return;
    final to = spotLevelRest(context, widget.spot);
    _before = _to = to;
    // Written even when it shows this level: the other input of a pair can be
    // at another.
    widget
      ..onLevel(to)
      ..onLevelKept(before);
  }

  void _drag(DragUpdateDetails details) {
    final before = _before;
    if (before == null) return;
    final moved = details.localPosition - _from;
    final most = spotLevelMost(widget.spot);
    _to = (before + (moved.dx - moved.dy) / 420 * most).clamp(0.0, most);
    widget.onLevel(_to);
  }

  void _end() {
    final before = _before;
    _before = null;
    _hideSoon();
    if (before == null) return;
    widget.onLevelKept(before);
  }

  @override
  Widget build(BuildContext context) {
    final level = watchSpotLevel(context, widget.spot);
    final most = spotLevelMost(widget.spot);
    final spot = widget.spot;
    final channels = context.select<LooperBloc, int>(
      (b) => b.state.tracks.length,
    );
    final outputs = widget.outputs;
    return Positioned(
      left: 1722 - 180,
      top: widget.top,
      width: 360,
      child: Column(
        children: [
          Semantics(
            slider: level != null,
            label: level == null ? null : context.l10n.editPanelLevel,
            value: level == null ? null : boardLevelText(level),
            child: GestureDetector(
              key: const Key('board_speaker'),
              behavior: HitTestBehavior.opaque,
              onPanDown: level == null ? null : _start,
              onPanUpdate: level == null ? null : _drag,
              onPanEnd: level == null ? null : (_) => _end(),
              onPanCancel: level == null ? null : _end,
              // Inside, so it hears the press before the drag starts.
              child: Listener(
                onPointerDown: (event) => _second = _taps.pressed(event),
                onPointerMove: _taps.moved,
                child: SizedBox(
                  width: 280,
                  height: 262,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: RepaintBoundary(
                          child: CustomPaint(
                            painter: _CabinetPainter(
                              level == null ? null : level / most,
                              soundBoardPalette: context.soundBoardPalette,
                            ),
                          ),
                        ),
                      ),
                      Positioned.fill(
                        child: RepaintBoundary(
                          child: LiveMeter<double>(
                            key: ValueKey(spot),
                            select: (levels) =>
                                spotPeak(levels, spot, channels: channels),
                            builder: (context, peak) => CustomPaint(
                              size: const Size(280, 262),
                              painter: _ConePainter(
                                peak,
                                soundBoardPalette: context.soundBoardPalette,
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (level != null)
                        Positioned(
                          left: 0,
                          right: 0,
                          top: 100,
                          child: AnimatedOpacity(
                            opacity: _number ? 1 : 0,
                            duration: _number ? Duration.zero : boardBack,
                            curve: boardEase,
                            child: AppText(
                              boardLevelText(level),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: context.soundBoardPalette.ink,
                                fontSize: 44,
                                height: 1.25,
                                fontWeight: FontWeight.w700,
                                shadows: const [Shadow(blurRadius: 10)],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (outputs.isNotEmpty) ...[
            const SizedBox(height: 4),
            BoardTap(
              key: const Key('board_outputs'),
              semanticLabel: outputs.join(' + '),
              borderRadius: 32,
              pressedColor: context.soundBoardPalette.pressedSoft,
              back: Duration.zero,
              onTap: widget.onOutputs,
              child: Container(
                height: 64,
                constraints: BoxConstraints(maxWidth: widget.width),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                alignment: Alignment.center,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: AppText(
                    outputs.join('\n'),
                    maxLines: outputs.length,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: context.soundBoardPalette.ink,
                      fontSize: 26,
                      height: 1.15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A level as the board writes it: 100 is as loud as it was made.
String boardLevelText(double level) => '${(level * 100).round()}';

Offset _onRing(double t) {
  final angle = (-135 + 270 * t) * math.pi / 180;
  return Offset(140 + 88 * math.sin(angle), 128 - 88 * math.cos(angle));
}

class _CabinetPainter extends CustomPainter {
  const new(this.level, {required this.soundBoardPalette});

  final SoundBoardPalette soundBoardPalette;

  final double? level;

  @override
  void paint(Canvas canvas, Size size) {
    final box = RRect.fromRectAndRadius(
      const Rect.fromLTWH(20, 8, 240, 246),
      const Radius.circular(26),
    );
    canvas.drawRRect(box, Paint()..color = soundBoardPalette.cabinet);
    final line = Paint()
      ..color = soundBoardPalette.grille
      ..strokeWidth = 2;
    for (var i = 0; i < 9; i++) {
      final y = 26.0 + i * 26;
      canvas.drawLine(Offset(36, y), Offset(244, y), line);
    }
    canvas.drawRRect(
      box.deflate(0.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..color = soundBoardPalette.cabinetEdge,
    );
    const centre = Offset(140, 128);
    canvas.drawCircle(centre, 72, Paint()..color = soundBoardPalette.coneRing);
    final level = this.level;
    if (level == null) return;
    final ring = Rect.fromCircle(center: centre, radius: 88);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 10;
    const start = (-135 - 90) * math.pi / 180;
    const whole = 270 * math.pi / 180;
    final shown = math.max(0.002, level.clamp(0.0, 1.0));
    canvas
      ..drawArc(
        ring,
        start,
        whole,
        false,
        stroke..color = soundBoardPalette.track,
      )
      ..drawArc(
        ring,
        start,
        whole * shown,
        false,
        stroke..color = soundBoardPalette.ink,
      )
      ..drawCircle(_onRing(shown), 13, Paint()..color = soundBoardPalette.ink);
  }

  @override
  bool shouldRepaint(_CabinetPainter oldDelegate) =>
      oldDelegate.level != level ||
      oldDelegate.soundBoardPalette != soundBoardPalette;
}

/// The cone, which moves with the sound.
class _ConePainter extends CustomPainter {
  const new(this.peak, {required this.soundBoardPalette});

  final SoundBoardPalette soundBoardPalette;

  final double peak;

  @override
  void paint(Canvas canvas, Size size) {
    const centre = Offset(140, 128);
    final radius = 60 + 3 * peak;
    canvas
      ..drawCircle(centre, radius, Paint()..color = soundBoardPalette.cone)
      ..drawCircle(
        centre,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..color = soundBoardPalette.coneEdge,
      )
      ..drawCircle(centre, 24, Paint()..color = soundBoardPalette.coneCap);
  }

  @override
  bool shouldRepaint(_ConePainter oldDelegate) =>
      oldDelegate.peak != peak ||
      oldDelegate.soundBoardPalette != soundBoardPalette;
}

/// The numbers of the tracks an input records into.
class BoardRecordsTo extends StatelessWidget {
  /// Creates a [BoardRecordsTo] for [input].
  const new({required this.input, required this.onChanged, super.key});

  /// The input.
  final int input;

  /// Told a track was tapped, and whether it now records the input.
  final void Function(int channel, {required bool on}) onChanged;

  @override
  Widget build(BuildContext context) {
    final routes = context
        .select<LooperBloc, List<({int channel, bool on, bool can})>>(
          (b) => [
            for (final track in b.state.tracks)
              if (TrackRoute.of(b.state, track.channel) case final route)
                (
                  channel: track.channel,
                  on: route.inputs.contains(input),
                  can: route.canSwitch(input),
                ),
          ],
        );
    return Positioned(
      left: 1722 - 166,
      top: 568,
      width: 332,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
        decoration: BoxDecoration(
          color: context.soundBoardPalette.pad,
          borderRadius: BorderRadius.circular(26),
          border: Border.all(
            color: context.soundBoardPalette.outline,
            width: 2,
          ),
        ),
        child: Column(
          spacing: 12,
          children: [
            SizedBox(
              height: 30,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: AppText(
                  context.l10n.boardRecordsTo,
                  style: TextStyle(
                    color: context.soundBoardPalette.muted,
                    fontSize: 24,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
            Column(
              spacing: 8,
              children: [
                for (var row = 0; row * 4 < routes.length; row++)
                  Row(
                    spacing: 8,
                    children: [
                      for (var i = row * 4; i < row * 4 + 4; i++)
                        Expanded(
                          child: i >= routes.length
                              ? const SizedBox.shrink()
                              : _TrackKey(
                                  key: Key('board_record_${routes[i].channel}'),
                                  number: routes[i].channel + 1,
                                  on: routes[i].on,
                                  onTap: routes[i].can
                                      ? () => onChanged(
                                          routes[i].channel,
                                          on: !routes[i].on,
                                        )
                                      : null,
                                ),
                        ),
                    ],
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _TrackKey extends StatelessWidget {
  const new({
    required this.number,
    required this.on,
    required this.onTap,
    super.key,
  });

  final int number;
  final bool on;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => BoardTap(
    selected: on,
    semanticLabel: context.l10n.defaultTrackName(number),
    borderRadius: 14,
    shrink: 0.95,
    back: Duration.zero,
    onTap: onTap,
    child: AnimatedContainer(
      duration: boardBack,
      curve: boardEase,
      height: 68,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: on
            ? context.soundBoardPalette.ink
            : context.soundBoardPalette.padKey,
        borderRadius: BorderRadius.circular(14),
      ),
      child: BoardTint(
        color: on
            ? context.soundBoardPalette.onInk
            : context.soundBoardPalette.faint,
        builder: (context, color) => AppText(
          '$number',
          style: TextStyle(
            color: color,
            fontSize: 30,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    ),
  );
}

/// The round button that adds a pedal, or the empty spot of an empty board.
class BoardAddButton extends StatelessWidget {
  /// Creates a [BoardAddButton] at the end of [section].
  const new({
    required this.index,
    required this.section,
    required this.motion,
    required this.alone,
    required this.onTap,
    super.key,
  });

  /// Which section of the board it ends.
  final int index;

  /// That section.
  final BoardSection section;

  /// What moves it.
  final BoardMotion motion;

  /// Whether it is all there is on the board.
  final bool alone;

  /// Whether its section is folded into a case, which it is under.
  bool get _folded => section.fold != null;

  /// Opens the shelf.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final label = context.l10n.boardAddPedal;
    return AnimatedBuilder(
      animation: motion,
      builder: (context, child) {
        final at = motion.addAt(index, section);
        final left = alone ? (section.left + section.right) / 2 - 150 : at.dx;
        final size = motion.addSizeAt(index, section);
        return Positioned(
          left: left,
          top: at.dy - (alone ? 220 : size / 2),
          child: IgnorePointer(
            ignoring: _folded,
            child: Transform.scale(
              scale: alone ? 1 : size / section.addSize,
              alignment: Alignment.topLeft,
              child: child,
            ),
          ),
        );
      },
      child: _Faded(
        out: _folded,
        child: BoardTap(
          semanticLabel: label,
          borderRadius: alone ? 26 : section.addSize / 2,
          color: alone
              ? context.soundBoardPalette.pad
              : context.soundBoardPalette.button,
          pressedColor: context.soundBoardPalette.buttonPressed,
          shadows: alone
              ? const []
              : [
                  BoxShadow(
                    color: context.soundBoardPalette.shadow,
                    blurRadius: 24,
                    offset: const Offset(0, 10),
                  ),
                ],
          back: Duration.zero,
          onTap: onTap,
          pressedChild: alone
              ? null
              : SizedBox.square(
                  dimension: section.addSize,
                  child: Center(
                    child: BoardGlyphView(
                      glyph: BoardGlyph.plus,
                      color: context.soundBoardPalette.ink,
                      size: section.addSize * 0.42,
                    ),
                  ),
                ),
          child: alone
              ? SizedBox(
                  width: 300,
                  height: 440,
                  child: DashedOutline(
                    color: context.soundBoardPalette.dashes,
                    radius: 26,
                    width: 3,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      spacing: 18,
                      children: [
                        BoardGlyphView(
                          glyph: BoardGlyph.plus,
                          color: context.soundBoardPalette.label,
                          size: 64,
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: AppText(
                            label,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: context.soundBoardPalette.ink,
                              fontSize: 30,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : SizedBox.square(
                  dimension: section.addSize,
                  child: Center(
                    child: BoardGlyphView(
                      glyph: BoardGlyph.plus,
                      color: context.soundBoardPalette.label,
                      size: section.addSize * 0.42,
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

/// [child], fading [out] and in again. Nothing of it can be reached while out.
class _Faded extends StatelessWidget {
  const new({required this.out, required this.child});

  final bool out;
  final Widget child;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    excluding: out,
    child: ExcludeFocus(
      excluding: out,
      child: AnimatedOpacity(
        opacity: out ? 0 : 1,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : boardBack,
        curve: boardEase,
        child: child,
      ),
    ),
  );
}

/// The case one group of pedals waits in while the other stands on the board:
/// small pictures of them over how many there are. The pictures are the pedals
/// themselves, drawn over it. A tap opens it.
class BoardCase extends StatelessWidget {
  /// Creates a [BoardCase] at [place].
  const new({
    required this.place,
    required this.count,
    required this.whose,
    required this.folded,
    required this.target,
    required this.onTap,
    super.key,
  });

  /// Where it stands.
  final Rect place;

  /// How many pedals are in it.
  final int count;

  /// Whose they are, for a screen reader.
  final String whose;

  /// Whether it is on the board.
  final bool folded;

  /// Whether a pedal is held over it.
  final bool target;

  /// Opens it.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final duration = still ? Duration.zero : boardBack;
    final words = context.l10n.fxModuleCount(count);
    return Positioned.fromRect(
      rect: place,
      child: IgnorePointer(
        ignoring: !folded,
        child: _Faded(
          out: !folded,
          child: BoardTap(
            semanticLabel: '$whose, $words',
            borderRadius: 24,
            shrink: 0.97,
            onTap: onTap,
            child: AnimatedContainer(
              duration: duration,
              curve: boardEase,
              alignment: Alignment.bottomCenter,
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(24),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: target
                      ? [
                          context.soundBoardPalette.target,
                          context.soundBoardPalette.target,
                        ]
                      : [
                          context.soundBoardPalette.button,
                          context.soundBoardPalette.cabinet,
                        ],
                ),
                border: Border.all(
                  color: target
                      ? context.soundBoardPalette.sky
                      : context.soundBoardPalette.outline,
                  width: 2,
                ),
                boxShadow: [
                  BoxShadow(
                    color: context.soundBoardPalette.shadow,
                    blurRadius: 24,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: AppText(
                  words,
                  maxLines: 1,
                  style: TextStyle(
                    color: context.soundBoardPalette.label,
                    fontSize: 24,
                    fontWeight: FontWeight.w500,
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

/// The stretches of cable between two pedals, each a place to add one.
class BoardGaps extends StatelessWidget {
  /// Creates [BoardGaps] over [cables].
  const new({
    required this.cables,
    required this.motion,
    required this.onTap,
    super.key,
  });

  /// The cables.
  final BoardCables cables;

  /// What moves them.
  final BoardMotion motion;

  /// Told which stretch was tapped.
  final ValueChanged<CableGap> onTap;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: motion,
    builder: (context, _) => Stack(
      children: [
        for (final gap in cables.gaps)
          Positioned.fromRect(
            key: ValueKey((gap.section, gap.at)),
            rect: gap.area,
            child: _GapButton(onTap: () => onTap(gap)),
          ),
      ],
    ),
  );
}

class _GapButton extends StatefulWidget {
  const new({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_GapButton> createState() => _GapButtonState();
}

class _GapButtonState extends State<_GapButton> {
  static const Duration _back = Duration(milliseconds: 200);

  bool _down = false;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: context.l10n.boardAddPedal,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _down = true),
      onTapCancel: () => setState(() => _down = false),
      onTap: () {
        setState(() => _down = false);
        widget.onTap();
      },
      child: Center(
        child: AnimatedOpacity(
          opacity: _down ? 1 : 0,
          duration: _down ? Duration.zero : _back,
          curve: boardEase,
          child: AnimatedScale(
            scale: _down ? 1 : 0.6,
            duration: _down ? Duration.zero : _back,
            curve: boardEase,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: context.soundBoardPalette.knobCap,
                shape: BoxShape.circle,
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: BoardGlyphView(
                  glyph: BoardGlyph.plus,
                  color: context.soundBoardPalette.ink,
                  size: 38,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// How the box of inputs is laid out: how far apart they stand, how high the
/// first is, and how far they scroll.
class InputsBoxPlan {
  /// Lays out [count] inputs.
  new(this.count) : over = count > 5 ? (count - 1) * spacing - 552 : 0;

  /// How many there are.
  final int count;

  /// From one to the next.
  static const double spacing = 122;

  /// How far they scroll.
  final double over;

  /// The middle of the first one's disc.
  static const double top = 190;

  /// The bottom of the box, which is no higher than its inputs need.
  double get bottom => 122 + math.min(712, 44 + spacing * count);

  /// The line the cable of the inputs that are not open leaves on.
  double get others => bottom - 44;

  /// The middle of each disc when scrolled by [scroll].
  List<double> middles(double scroll) => [
    for (var i = 0; i < count; i++) top + i * spacing - scroll,
  ];

  /// [scroll] moved so that input [open] is in view, with a part of the next.
  double keeping(int open, double scroll) {
    if (over == 0) return 0;
    final low = open * spacing - (open < count - 1 ? 480 : 552);
    final high = open > 0 ? open * spacing - 70 : 0.0;
    return math.max(low, math.min(high, scroll)).clamp(0.0, over);
  }
}

/// The box of inputs down the left: the one whose pedals show is lit, and a
/// tap opens another.
class BoardInputsBox extends StatelessWidget {
  /// Creates a [BoardInputsBox].
  const new({
    required this.inputs,
    required this.counts,
    required this.plan,
    required this.open,
    required this.target,
    required this.motion,
    required this.onOpen,
    required this.onScroll,
    super.key,
  });

  /// The inputs.
  final List<BoardInput> inputs;

  /// How many pedals each has.
  final List<int> counts;

  /// Where they stand.
  final InputsBoxPlan plan;

  /// The one that is open.
  final int open;

  /// The one a pedal is held over, or null.
  final int? target;

  /// What scrolls them.
  final BoardMotion motion;

  /// Told which was tapped.
  final ValueChanged<int> onOpen;

  /// Told how far a drag moved them.
  final ValueChanged<double> onScroll;

  @override
  Widget build(BuildContext context) {
    final rows = Stack(
      children: [
        for (final (i, each) in inputs.indexed)
          AnimatedBuilder(
            animation: motion,
            builder: (context, child) => Positioned(
              left: 0,
              right: 0,
              top:
                  InputsBoxPlan.top +
                  i * InputsBoxPlan.spacing -
                  motion.value('inputs') -
                  122 -
                  42,
              child: child!,
            ),
            child: _BoxedInput(
              key: Key('board_input_$i'),
              glyph: watchInputGlyph(context, each.input),
              name: watchInputName(context, each.input),
              count: i == open ? 0 : counts[i],
              on: i == open,
              target: i == target,
              onTap: () => onOpen(i),
            ),
          ),
      ],
    );
    return Positioned(
      left: 18,
      top: 122,
      width: 186,
      height: plan.bottom - 122,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragUpdate: plan.over == 0
            ? null
            : (details) => onScroll(-details.delta.dy),
        child: Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(30),
            gradient: LinearGradient(
              colors: [
                context.soundBoardPalette.raised,
                context.soundBoardPalette.pad,
              ],
            ),
            boxShadow: [
              BoxShadow(
                color: context.soundBoardPalette.shadow,
                blurRadius: 34,
                offset: const Offset(0, 16),
              ),
            ],
          ),
          foregroundDecoration: BoxDecoration(
            borderRadius: BorderRadius.circular(30),
            border: Border.all(
              color: context.soundBoardPalette.outline,
              width: 2,
            ),
          ),
          child: plan.over == 0
              ? rows
              : ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (rect) => LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      context.soundBoardPalette.maskOut,
                      context.soundBoardPalette.maskIn,
                      context.soundBoardPalette.maskIn,
                      context.soundBoardPalette.maskOut,
                    ],
                    stops: const [0, 0.065, 0.935, 1],
                  ).createShader(rect),
                  child: rows,
                ),
        ),
      ),
    );
  }
}

class _BoxedInput extends StatefulWidget {
  const new({
    required this.glyph,
    required this.name,
    required this.count,
    required this.on,
    required this.target,
    required this.onTap,
    super.key,
  });

  final BoardGlyph glyph;
  final String name;

  /// How many pedals it has that are not on show.
  final int count;
  final bool on;
  final bool target;
  final VoidCallback onTap;

  @override
  State<_BoxedInput> createState() => _BoxedInputState();
}

class _BoxedInputState extends State<_BoxedInput> {
  bool _down = false;

  void _press({required bool down}) {
    if (mounted && down != _down) setState(() => _down = down);
  }

  @override
  Widget build(BuildContext context) {
    final _BoxedInput(:glyph, :name, :count, :on, :target, :onTap) = widget;
    return Listener(
      onPointerDown: (_) => _press(down: true),
      onPointerUp: (_) => _press(down: false),
      onPointerCancel: (_) => _press(down: false),
      child: FocusableTapTarget(
        selected: on,
        semanticLabel: count == 0
            ? name
            : '$name, ${context.l10n.fxModuleCount(count)}',
        borderRadius: 24,
        onTap: onTap,
        child: Column(
          children: [
            AnimatedScale(
              // Only its disc shrinks under a finger, not its name.
              scale: _down
                  ? 0.94
                  : target
                  ? 1.15
                  : 1,
              duration: _down ? Duration.zero : boardBack,
              curve: boardEase,
              child: AnimatedContainer(
                duration: boardBack,
                curve: boardEase,
                width: 84,
                height: 84,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: target
                      ? context.soundBoardPalette.sky
                      : on
                      ? context.soundBoardPalette.ink
                      : context.soundBoardPalette.disc,
                  boxShadow: [
                    BoxShadow(
                      color: context.soundBoardPalette.deepShadow,
                      blurRadius: 22,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                child: BoardTint(
                  color: target
                      ? context.soundBoardPalette.onSky
                      : on
                      ? context.soundBoardPalette.onInk
                      : context.soundBoardPalette.muted,
                  builder: (context, color) =>
                      BoardGlyphView(glyph: glyph, size: 50, color: color),
                ),
              ),
            ),
            const SizedBox(height: 4),
            SizedBox(
              width: 170,
              height: 30,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 230),
                  child: BoardTint(
                    color: on
                        ? context.soundBoardPalette.ink
                        : context.soundBoardPalette.muted,
                    builder: (context, color) => DefaultTextStyle.merge(
                      style: TextStyle(
                        color: color,
                        fontSize: 24,
                        fontWeight: FontWeight.w600,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: AppText(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          // It is never what a long name cuts off.
                          if (count > 0) AppText(' · $count', maxLines: 1),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The words over a section that say whose its pedals are. They fade in when
/// they change.
class BoardOwnLabel extends StatelessWidget {
  /// Creates a [BoardOwnLabel] round [centre], [width] wide.
  const new({
    required this.text,
    required this.centre,
    required this.top,
    required this.width,
    super.key,
  });

  /// The words.
  final String text;

  /// Its middle.
  final double centre;

  /// Its top.
  final double top;

  /// The most room it has.
  final double width;

  @override
  Widget build(BuildContext context) => Positioned(
    left: centre - width / 2,
    top: top,
    width: width,
    height: 34,
    child: IgnorePointer(
      child: AnimatedSwitcher(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 300),
        reverseDuration: Duration.zero,
        switchInCurve: boardEase,
        child: FittedBox(
          key: ValueKey(text),
          fit: BoxFit.scaleDown,
          child: AppText(
            text,
            maxLines: 1,
            style: TextStyle(
              color: context.soundBoardPalette.ink,
              fontSize: 26,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    ),
  );
}

/// What the thick cable carries, on the cable.
class BoardLoomLabel extends StatelessWidget {
  /// Creates a [BoardLoomLabel].
  const new({
    required this.text,
    required this.motion,
    required this.cables,
    super.key,
  });

  /// The words.
  final String text;

  /// What moves the cable.
  final BoardMotion motion;

  /// Where the cable is.
  final BoardCables cables;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: motion,
    builder: (context, child) {
      final at = cables.loomLabel;
      return Positioned(
        left: at.dx,
        top: at.dy,
        // Its cable is under the deck.
        child: Opacity(
          opacity: 1 - motion.deckShown(BoardDeck.own),
          child: child,
        ),
      );
    },
    child: IgnorePointer(
      child: FractionalTranslation(
        translation: const Offset(-0.5, -0.5),
        child: Container(
          height: 42,
          constraints: const BoxConstraints(maxWidth: 270),
          padding: const EdgeInsets.symmetric(horizontal: 22),
          decoration: BoxDecoration(
            color: context.soundBoardPalette.loom,
            borderRadius: BorderRadius.circular(21),
            border: Border.all(color: context.soundBoardPalette.shadow),
          ),
          child: Center(
            widthFactor: 1,
            child: AppText(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: context.soundBoardPalette.caption,
                fontSize: 24,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
