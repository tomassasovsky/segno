import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/double_tap.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/looper/view/edit_panel/stage_tap.dart';
import 'package:segno/looper/view/fx/fx_chain_watch.dart';
import 'package:segno/looper/view/live_meter.dart';
import 'package:segno/looper/view/sound/board/board_ends.dart';
import 'package:segno/looper/view/sound/board/board_floor.dart';
import 'package:segno/looper/view/sound/board/board_glyphs.dart';
import 'package:segno/looper/view/sound/board/board_pedals.dart';
import 'package:segno/looper/view/sound/board/board_reads.dart';
import 'package:segno/looper/view/sound/board/board_scroll.dart';
import 'package:segno/looper/view/sound/board/board_touch.dart';
import 'package:segno/theme/sound_board_palette.dart';
import 'package:segno/theme/theme.dart';

/// The row of every board along the bottom: what comes in, the tracks, and
/// what they play through. It grows into a fader for each when [levels], and
/// for the backing and the click, which have no board.
class BoardStrip extends StatefulWidget {
  /// Creates a [BoardStrip].
  const new({
    required this.groups,
    required this.selected,
    required this.levels,
    required this.target,
    required this.got,
    required this.onTap,
    required this.onLevel,
    required this.onLevelKept,
    this.held = false,
    super.key,
  });

  /// The boards, in the row's three groups.
  final List<List<ChainSpot>> groups;

  /// The one on show.
  final ChainSpot selected;

  /// Whether the row is every level.
  final bool levels;

  /// The one a pedal is held over, or null.
  final ChainSpot? target;

  /// The one that just got a pedal, or null.
  final ChainSpot? got;

  /// Whether a pedal is in the player's hand: the tiles stand back.
  final bool held;

  /// Told which was tapped.
  final ValueChanged<ChainSpot> onTap;

  /// Told the level of one while its fader moves.
  final void Function(SoundSpot spot, double level) onLevel;

  /// Told what the level was before a fader was held, once it is let go.
  final void Function(SoundSpot spot, double before) onLevelKept;

  /// How high the row is.
  static const double height = 206;

  /// How high the faders are.
  static const double levelsHeight = 968;

  @override
  State<BoardStrip> createState() => BoardStripState();
}

/// The state of a [BoardStrip]: where its tiles are, for a pedal held over
/// them.
class BoardStripState extends State<BoardStrip> {
  final List<ScrollController> _scrolls = [
    for (var i = 0; i < 3; i++) ScrollController(),
  ];
  final Map<ChainSpot, GlobalKey> _tiles = {};

  GlobalKey _keyOf(ChainSpot spot) => _tiles.putIfAbsent(spot, GlobalKey.new);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(jump: true));
  }

  @override
  void didUpdateWidget(BoardStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
  }

  @override
  void dispose() {
    for (final scroll in _scrolls) {
      scroll.dispose();
    }
    super.dispose();
  }

  /// Brings the selected tile into view, with a part of its neighbour.
  void _reveal({bool jump = false}) {
    if (!mounted) return;
    final group = widget.groups.indexWhere((g) => g.contains(widget.selected));
    if (group < 0 || !_scrolls[group].hasClients) return;
    final position = _scrolls[group].position;
    if (!position.hasContentDimensions || position.maxScrollExtent <= 0) return;
    final at = widget.groups[group].indexOf(widget.selected) * 126.0;
    final low = at + 116 + 90 - position.viewportDimension;
    final high = at - 90;
    final to = position.pixels > high
        ? high
        : position.pixels < low
        ? low
        : null;
    if (to == null) return;
    final aim = to.clamp(0.0, position.maxScrollExtent);
    if (jump || MediaQuery.disableAnimationsOf(context)) {
      position.jumpTo(aim);
    } else {
      final glide = BoardGlide((aim - position.pixels).abs());
      position.animateTo(aim, duration: glide.duration, curve: glide);
    }
  }

  /// The board whose tile is under [global], or null.
  ChainSpot? spotAt(Offset global) {
    for (final MapEntry(key: spot, value: key) in _tiles.entries) {
      final tile = key.currentContext;
      // A tile slid out of its group is still laid out, behind the next one.
      if (tile == null ||
          !_covers(tile, global) ||
          !_covers(Scrollable.of(tile).context, global)) {
        continue;
      }
      return spot;
    }
    return null;
  }

  bool _covers(BuildContext context, Offset global) {
    final box = context.findRenderObject();
    return box is RenderBox &&
        box.attached &&
        (Offset.zero & box.size).contains(box.globalToLocal(global));
  }

  /// Slides the group under [x] on when it is near that group's edge, for
  /// [seconds], and answers whether it did.
  bool slideAt(double x, double seconds) {
    final width = context.size?.width ?? 1920;
    final last = width - 48 - _lastWidth;
    final edges = [(48.0, 496.0), (532.0, last - 36), (last, width)];
    for (final (i, (left, right)) in edges.indexed) {
      if (x < left - 30 || x > right + 30 || !_scrolls[i].hasClients) continue;
      final position = _scrolls[i].position;
      final way = x < left + 90
          ? -1
          : x > math.min(right, width - 48) - 90
          ? 1
          : 0;
      if (way == 0) continue;
      final to = (position.pixels + way * 420 * seconds).clamp(
        0.0,
        position.maxScrollExtent,
      );
      if (to == position.pixels) continue;
      position.jumpTo(to);
      return true;
    }
    return false;
  }

  /// The last group takes no more room than its tiles, and leaves the rest to
  /// the tracks.
  double get _lastWidth => math.min(
    430,
    (widget.groups.last.length +
                (widget.levels ? SoundPlayer.values.length : 0)) *
            126.0 -
        10,
  );

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    return AnimatedContainer(
      duration: _grows(still: still),
      curve: _grow,
      height: widget.levels ? BoardStrip.levelsHeight : BoardStrip.height,
      padding: const EdgeInsets.fromLTRB(48, 0, 48, 26),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 36,
        children: [
          for (final (i, group) in widget.groups.indexed)
            if (i == 1)
              Expanded(
                child: _Zone(
                  scroll: _scrolls[i],
                  group: group,
                  strip: widget,
                  keyOf: _keyOf,
                ),
              )
            else
              AnimatedContainer(
                duration: _grows(still: still),
                curve: _grow,
                width: i == 0 ? 448 : _lastWidth,
                child: _Zone(
                  scroll: _scrolls[i],
                  group: group,
                  strip: widget,
                  keyOf: _keyOf,
                  players: i == 2,
                ),
              ),
        ],
      ),
    );
  }
}

/// How the row grows into the faders and back.
const Curve _grow = Cubic(0.2, 0.85, 0.25, 1);

Duration _grows({required bool still}) =>
    still ? Duration.zero : const Duration(milliseconds: 420);

/// How long a tile's faders and pedals take to come, and to make way for each
/// other.
Duration _fades({required bool shown, required bool still}) =>
    still ? Duration.zero : Duration(milliseconds: shown ? 300 : 120);

/// One group: its tiles share the width, and slide when they do not fit.
class _Zone extends StatelessWidget {
  const new({
    required this.scroll,
    required this.group,
    required this.strip,
    required this.keyOf,
    this.players = false,
  });

  final ScrollController scroll;
  final List<ChainSpot> group;
  final BoardStrip strip;
  final GlobalKey Function(ChainSpot spot) keyOf;

  /// Whether the backing and the click are in it, after the first tile.
  final bool players;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final palette = context.soundBoardPalette;
      final page = MediaQuery.sizeOf(context);
      final count = group.length;
      if (count == 0) return const SizedBox.shrink();
      final shared = (constraints.maxWidth - 10 * (count - 1)) / count;
      // The last group is as wide as its tiles, while it grows too.
      final width = players ? 116.0 : math.max<double>(shared, 116);
      return ScrollEdgeFade(
        behind: (place) => SoundFloor.colorAt(palette, page, place),
        child: SingleChildScrollView(
          controller: scroll,
          physics: const BoardFlick(),
          scrollDirection: Axis.horizontal,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, spot) in group.indexed) ...[
                if (i > 0) const SizedBox(width: 10),
                SizedBox(
                  key: keyOf(spot),
                  width: width,
                  child: Opacity(
                    opacity: strip.held && spot != strip.target ? 0.8 : 1,
                    child: _BoardTile(spot: spot, strip: strip),
                  ),
                ),
                if (i == 0 && players)
                  for (final player in SoundPlayer.values)
                    _LevelsOnly(
                      key: ValueKey(player),
                      shown: strip.levels,
                      width: width,
                      child: _BoardTile(spot: PlayerSpot(player), strip: strip),
                    ),
              ],
            ],
          ),
        ),
      );
    },
  );
}

/// A tile only Levels has: it makes room for itself as the levels open, and
/// gives it back as they close.
class _LevelsOnly extends StatelessWidget {
  const new({
    required this.shown,
    required this.width,
    required this.child,
    super.key,
  });

  final bool shown;
  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: !shown,
    child: ExcludeSemantics(
      excluding: !shown,
      child: ExcludeFocus(
        excluding: !shown,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: shown ? 1 : 0),
          duration: _grows(still: MediaQuery.disableAnimationsOf(context)),
          curve: _grow,
          // Still there while it is out of sight: a fader held as the levels
          // close tells what it was once the finger lifts.
          builder: (context, share, child) => Offstage(
            offstage: share == 0,
            child: ClipRect(
              child: Align(
                widthFactor: share,
                child: Opacity(
                  // Seen once there is room for its words.
                  opacity: ((share - 0.6) / 0.4).clamp(0, 1),
                  child: child,
                ),
              ),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.only(left: 10),
            // As high as the row: the clip leaves the height open.
            child: SizedBox(
              width: width,
              height: double.infinity,
              child: child,
            ),
          ),
        ),
      ),
    ),
  );
}

class _BoardTile extends StatefulWidget {
  const new({required this.spot, required this.strip});

  final SoundSpot spot;
  final BoardStrip strip;

  @override
  State<_BoardTile> createState() => _BoardTileState();
}

class _BoardTileState extends State<_BoardTile> {
  double? _before;

  /// The last level written: what is on show can be a frame behind it.
  double _to = 0;
  double _from = 0;
  final DoubleTap _taps = DoubleTap();

  /// A double tap on a fader puts it back to the level it comes with.
  void _press(PointerDownEvent event) {
    if (!_taps.pressed(event) || _before != null) return;
    final spot = widget.spot;
    final before = readSpotLevel(context, spot);
    final to = spotLevelRest(context, spot);
    if (before == null) return;
    // Written even when it shows this level: the other input of a pair can be
    // at another.
    widget.strip
      ..onLevel(spot, to)
      ..onLevelKept(spot, before);
  }

  void _start(DragStartDetails details) {
    _before = readSpotLevel(context, widget.spot);
    _to = _before ?? 0;
    _from = details.localPosition.dy;
  }

  void _drag(DragUpdateDetails details) {
    final before = _before;
    if (before == null) return;
    final spot = widget.spot;
    final most = spotLevelMost(spot);
    _to = (before - (details.localPosition.dy - _from) / 560 * most).clamp(
      0.0,
      most,
    );
    widget.strip.onLevel(spot, _to);
  }

  void _end() {
    final before = _before;
    if (before == null) return;
    setState(() => _before = null);
    widget.strip.onLevelKept(widget.spot, before);
  }

  @override
  Widget build(BuildContext context) {
    final _BoardTile(:spot, :strip) = widget;
    final selected = spot == strip.selected;
    final target = spot == strip.target;
    final got = spot == strip.got;
    final levels = strip.levels;
    final still = MediaQuery.disableAnimationsOf(context);
    // A level held as the levels close is turned until the finger lifts.
    final drags = levels || _before != null;
    final track = switch (spot) {
      ChainSpot(:final destination)
          when destination.kind == FxDestinationKind.recordedTrack &&
              !destination.isAllTracks =>
        destination.index,
      _ => null,
    };
    final empty =
        track != null &&
        context.select<LooperBloc, bool>(
          (b) =>
              !(b.state.tracks
                      .where((t) => t.channel == track)
                      .firstOrNull
                      ?.hasContent ??
                  false),
        );
    // Another track plays alone.
    final silenced =
        track != null &&
        context.select<LooperBloc, bool>(
          (b) =>
              b.state.tracks.any((t) => t.solo) &&
              !b.state.tracks.any((t) => t.channel == track && t.solo),
        );
    final lit = selected && !levels;
    final ink = target
        ? context.soundBoardPalette.ink
        : got
        ? context.soundBoardPalette.onSky
        : lit
        ? context.soundBoardPalette.onInk
        : levels
        ? context.soundBoardPalette.ink
        : context.soundBoardPalette.muted;
    final name = watchSpotName(context, spot);
    final level = watchSpotLevel(context, spot);
    final channels = context.select<LooperBloc, int>(
      (b) => b.state.tracks.length,
    );
    final glyph = track == null ? watchSpotGlyph(context, spot) : null;
    final below = switch (spot) {
      PlayerSpot(player: SoundPlayer.backing) => context.l10n.boardTileBacking,
      ChainSpot(:final destination) when destination.isAllTracks =>
        context.l10n.boardTileAll,
      // The number is already on the tile.
      _
          when track != null &&
              name == context.l10n.defaultTrackName(track + 1) =>
        '',
      _ => name,
    };
    return BoardTap(
      key: ValueKey(('board_tile', spot)),
      selected: selected,
      semanticLabel: name,
      borderRadius: 20,
      shrink: 0.96,
      // A level being dragged keeps its size.
      onTap: levels || spot is! ChainSpot ? null : () => strip.onTap(spot),
      child: Listener(
        onPointerDown: levels ? _press : null,
        onPointerMove: _taps.moved,
        child: GestureDetector(
          onVerticalDragStart: drags && level != null ? _start : null,
          onVerticalDragUpdate: drags && level != null ? _drag : null,
          onVerticalDragEnd: drags && level != null ? (_) => _end() : null,
          onVerticalDragCancel: drags && level != null ? _end : null,
          child: AnimatedContainer(
            duration: boardBack,
            curve: boardEase,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: target
                  ? context.soundBoardPalette.target
                  : got
                  ? context.soundBoardPalette.sky
                  : lit
                  ? context.soundBoardPalette.ink
                  : context.soundBoardPalette.tile,
              borderRadius: BorderRadius.circular(20),
            ),
            // Over the tile, so it takes no room from it. A drop target has
            // its own edge, which this one would cover.
            foregroundDecoration: BoxDecoration(
              border: target
                  ? null
                  : Border.all(
                      color: context.soundBoardPalette.tileEdge,
                      width: 2,
                    ),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Stack(
              children: [
                Positioned.fill(
                  child: AnimatedOpacity(
                    opacity: levels && level != null ? 1 : 0,
                    duration: _fades(shown: levels, still: still),
                    curve: boardEase,
                    child: level == null
                        ? null
                        : _Fader(
                            level: level / spotLevelMost(spot),
                            text: boardLevelText(level),
                            selected: selected,
                          ),
                  ),
                ),
                Positioned(
                  left: 4,
                  right: 4,
                  bottom: 20,
                  // It stays on the tile's foot, and closes up as the fader
                  // takes the room over it.
                  child: AnimatedContainer(
                    duration: _grows(still: still),
                    curve: _grow,
                    height: levels ? 92 : 142,
                    child: Stack(
                      children: [
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 42,
                          child: AnimatedOpacity(
                            opacity: levels ? 0 : 1,
                            duration: _fades(shown: !levels, still: still),
                            curve: _grow,
                            child: _TilePedals(spot: spot, track: track),
                          ),
                        ),
                        Positioned(
                          left: 0,
                          right: 0,
                          top: 0,
                          height: 46,
                          child: Center(
                            child: BoardTint(
                              color: empty && !lit && !target
                                  ? context.soundBoardPalette.dashes
                                  : ink,
                              builder: (context, color) => glyph != null
                                  ? BoardGlyphView(
                                      glyph: glyph,
                                      color: color,
                                      size: 44,
                                    )
                                  : _TrackHead(track: track!, color: color),
                            ),
                          ),
                        ),
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: BoardTint(
                            color: ink,
                            builder: (context, color) =>
                                _TileName(name: below, color: color),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: levels ? 10 : 6,
                  child: LiveMeter<double>(
                    select: (all) => spotPeak(all, spot, channels: channels),
                    builder: (context, peak) => FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: peak.clamp(0.0, 1.0),
                      child: ColoredBox(color: context.soundBoardPalette.level),
                    ),
                  ),
                ),
                if (track != null)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: AnimatedOpacity(
                        key: ValueKey(('board_silenced', track)),
                        opacity: silenced ? 1 : 0,
                        duration: still ? Duration.zero : boardBack,
                        curve: boardEase,
                        child: ColoredBox(
                          color: context.soundBoardPalette.silenced,
                        ),
                      ),
                    ),
                  ),
                if (target)
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: context.soundBoardPalette.sky,
                          width: 3,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Fader extends StatelessWidget {
  const new({required this.level, required this.text, required this.selected});

  final double level;
  final String text;
  final bool selected;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned(
        left: 0,
        right: 0,
        top: 36,
        child: AppText(
          text,
          textAlign: TextAlign.center,
          maxLines: 1,
          style: TextStyle(
            color: context.soundBoardPalette.ink,
            fontSize: 38,
            height: 1.2,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      Positioned(
        left: 12,
        right: 12,
        top: 110,
        bottom: 140,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: context.soundBoardPalette.button,
            borderRadius: BorderRadius.circular(14),
          ),
          child: FractionallySizedBox(
            alignment: Alignment.bottomCenter,
            heightFactor: level.clamp(0.0, 1.0),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: selected
                    ? context.soundBoardPalette.sky
                    : context.soundBoardPalette.fader,
                borderRadius: BorderRadius.circular(14),
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

/// The first pedals of a board, small; faded when they are off.
class _TilePedals extends StatelessWidget {
  const new({required this.spot, required this.track});

  final SoundSpot spot;
  final int? track;

  @override
  Widget build(BuildContext context) {
    final homes = switch (spot) {
      PlayerSpot() => const <FxDestination>[],
      ChainSpot(:final destination) => [
        for (final each in boardInputs(
          track == null
              ? null
              : context.select<LooperBloc, Track?>(
                  (b) => b.state.tracks
                      .where((t) => t.channel == track)
                      .firstOrNull,
                ),
        ))
          each.destination,
        destination,
      ],
    };
    final pedals = [
      for (final home in homes)
        for (final fx in watchFxChain(context, home.address!))
          BoardPedal(
            fx: fx,
            home: home,
            chainOn: watchFxChainOn(context, home.address!),
          ),
    ].take(track == null ? 4 : 3);
    final height = track == null ? 36.0 : 32.0;
    return SizedBox(
      height: 42,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          spacing: 3,
          children: [
            for (final pedal in pedals)
              BoardThumb(
                fx: pedal.fx,
                width: height * 0.7,
                height: height,
                opacity: pedal.on ? 1 : 0.3,
              ),
          ],
        ),
      ),
    );
  }
}

class _TileName extends StatelessWidget {
  const new({required this.name, required this.color});

  final String name;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 30,
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: ConstrainedBox(
        // At its smallest the words are 0.7 of their size.
        constraints: const BoxConstraints(maxWidth: 154),
        child: AppText(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: color,
            fontSize: 24,
            letterSpacing: -0.4,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    ),
  );
}

/// A track's number, then what its recording is made of: one or two
/// pictures, or the first and how many more.
class _TrackHead extends StatelessWidget {
  const new({required this.track, required this.color});

  final int track;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final inputs = context.select<LooperBloc, List<int>>(
      (b) => {
        for (final each in boardInputs(
          b.state.tracks.where((t) => t.channel == track).firstOrNull,
        ))
          soundInputShown(b.state, each.input),
      }.toList(),
    );
    final shown = inputs.take(inputs.length > 2 ? 1 : 2);
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        spacing: 6,
        children: [
          AppText(
            '${track + 1}',
            style: TextStyle(
              color: color,
              fontSize: 42,
              height: 1,
              fontWeight: FontWeight.w700,
            ),
          ),
          for (final input in shown)
            BoardGlyphView(
              glyph: watchInputGlyph(context, input),
              color: color,
              size: 28,
            ),
          if (inputs.length > shown.length)
            AppText(
              '+${inputs.length - shown.length}',
              style: TextStyle(
                color: color,
                fontSize: 24,
                height: 1,
                fontWeight: FontWeight.w600,
              ),
            ),
        ],
      ),
    );
  }
}

/// The pedals of the board a pedal seen close up is on, to go straight to
/// another.
class BoardThumbs extends StatefulWidget {
  /// Creates [BoardThumbs].
  const new({
    required this.pedals,
    required this.selected,
    required this.onTap,
    super.key,
  });

  /// The pedals.
  final List<BoardPedal> pedals;

  /// The one that is close up.
  final String selected;

  /// Told which was tapped.
  final ValueChanged<String> onTap;

  @override
  State<BoardThumbs> createState() => _BoardThumbsState();
}

class _BoardThumbsState extends State<BoardThumbs> {
  static const double _wide = 150;
  static const double _gap = 26;

  late final _scroll = ScrollController(initialScrollOffset: _middle);

  /// How far the row is along with the pedal that is close up in its middle.
  double get _middle {
    final at = widget.pedals.indexWhere((each) => each.id == widget.selected);
    return math.max(0, at * (_wide + _gap) + _wide / 2 - _page / 2);
  }

  /// The width of the page between the row's margins.
  static const double _page = 1920 - 2 * 48;

  @override
  void didUpdateWidget(BoardThumbs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected == widget.selected) return;
    // The row can have changed with it, and has its new width once laid out.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final to = math.min(_middle, _scroll.position.maxScrollExtent);
      if (MediaQuery.disableAnimationsOf(context)) return _scroll.jumpTo(to);
      _scroll.animateTo(to, duration: boardBack, curve: boardEase);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: BoardStrip.height,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(48, 0, 48, 26),
      child: Center(
        child: ScrollEdgeFade(
          child: SingleChildScrollView(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            child: Row(
              spacing: _gap,
              children: [
                if (widget.pedals.length > 1)
                  for (final pedal in widget.pedals)
                    StageTap(
                      key: ValueKey(('board_thumb', pedal.id)),
                      selected: pedal.id == widget.selected,
                      semanticLabel: fxBlockName(context.l10n, pedal.fx),
                      borderRadius: 20,
                      onTap: () => widget.onTap(pedal.id),
                      child: AnimatedContainer(
                        duration: boardBack,
                        curve: boardEase,
                        width: _wide,
                        height: 180,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: pedal.id == widget.selected
                              ? context.soundBoardPalette.rim
                              : context.soundBoardPalette.rimClear,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: AnimatedOpacity(
                          opacity: pedal.id == widget.selected ? 1 : 0.55,
                          duration: boardBack,
                          curve: boardEase,
                          child: BoardThumb(
                            fx: pedal.fx,
                            width: 130,
                            height: 156,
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
  );
}
