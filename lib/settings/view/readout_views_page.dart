import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/focus_ring.dart';
import 'package:segno/common/knob_target.dart';
import 'package:segno/common/reorder_grip.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/readout_palette.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/visualizer/cubit/readout_views_cubit.dart';
import 'package:settings_repository/settings_repository.dart';

/// Setup › Displays › Readout views (SEG-237, `Setup: readout views`): which
/// views the 7" readout swipes through, their order, and the one it starts
/// on. Reached from today's Settings › Displays until the Setup pages are
/// rebuilt.
class ReadoutViewsPage extends StatelessWidget {
  /// Creates a [ReadoutViewsPage].
  const new({super.key});

  /// The route to this page.
  static Route<void> route() =>
      MaterialPageRoute<void>(builder: (_) => const ReadoutViewsPage());

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    void back() => Navigator.maybePop(context);
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): back},
      child: Focus(
        autofocus: true,
        skipTraversal: true,
        // A held key presses once: its repeats stop here, or the app's
        // shortcuts would send them on as presses.
        onKeyEvent: (_, event) =>
            event is KeyRepeatEvent &&
                (event.logicalKey == LogicalKeyboardKey.enter ||
                    event.logicalKey == LogicalKeyboardKey.numpadEnter ||
                    event.logicalKey == LogicalKeyboardKey.space)
            ? KeyEventResult.handled
            : KeyEventResult.ignored,
        child: Scaffold(
          backgroundColor: context.stagePalette.band,
          body: DefaultTextStyle.merge(
            style: TextStyle(
              fontFamily: SurfaceTheme.displayFont,
              color: context.stagePalette.ink,
              height: 1.2,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Header(title: l10n.readoutViewsTitle, onBack: back),
                const Expanded(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(24, 14, 24, 18),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 12,
                      children: [
                        Expanded(child: _ViewsBlock()),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            spacing: 24,
                            children: [_StartsOnBlock(), _FootModesBlock()],
                          ),
                        ),
                      ],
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

/// The page's title band: the back button and the title, over a rule.
class _Header extends StatelessWidget {
  const new({required this.title, required this.onBack});

  final String title;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Container(
    height: 112,
    padding: const EdgeInsets.symmetric(horizontal: 24),
    decoration: BoxDecoration(
      border: Border(
        bottom: BorderSide(color: context.readoutPalette.blockEdge, width: 2),
      ),
    ),
    child: Row(
      spacing: 12,
      children: [
        Transform.translate(
          offset: const Offset(-12, 0),
          child: Semantics(
            button: true,
            label: context.l10n.loopSettingsBack,
            child: _Pressable(
              key: const Key('readout_views_back'),
              radius: 32,
              ringGap: FocusRing.inside,
              onTap: onBack,
              child: SizedBox.square(
                dimension: 64,
                child: Center(
                  child: CustomPaint(
                    size: const Size.square(32),
                    painter: _GlyphPainter.back(context.stagePalette.ink),
                  ),
                ),
              ),
            ),
          ),
        ),
        Transform.translate(
          offset: const Offset(-12, 0),
          child: Semantics(
            header: true,
            child: AppText(
              title,
              style: TextStyle(
                fontFamily: SurfaceTheme.displayFont,
                fontSize: 36,
                fontWeight: FontWeight.w800,
                color: context.stagePalette.ink,
                height: 1.2,
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

/// A block on the page: its title, its help and what it holds.
class _Block extends StatelessWidget {
  const new({
    required this.title,
    required this.child,
    this.help,
    this.gap = 14,
  });

  final String title;
  final String? help;
  final double gap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final help = this.help;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
      decoration: BoxDecoration(
        color: context.readoutPalette.block,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: context.readoutPalette.blockEdge, width: 2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: gap,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: [
              Semantics(
                header: true,
                child: AppText(title, style: _text(context, 26, bold: true)),
              ),
              if (help != null)
                AppText(
                  help,
                  style: _text(
                    context,
                    19,
                    color: context.stagePalette.muted,
                    height: 1.3,
                  ),
                ),
            ],
          ),
          child,
        ],
      ),
    );
  }
}

TextStyle _text(
  BuildContext context,
  double size, {
  bool bold = false,
  Color? color,
  double height = 1.2,
}) => TextStyle(
  fontFamily: SurfaceTheme.displayFont,
  fontSize: size,
  fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
  color: color ?? context.stagePalette.ink,
  height: height,
);

/// The name and what it shows of each view, also the Displays page's
/// Readout views line.
({String name, String sub}) readoutViewWords(
  AppLocalizations l10n,
  ReadoutViewChoice view,
) => switch (view) {
  ReadoutViewChoice.selectedTrack => (
    name: l10n.readoutViewSelectedTrack,
    sub: l10n.readoutViewSelectedTrackSub,
  ),
  ReadoutViewChoice.tracks => (
    name: l10n.readoutViewTracks,
    sub: l10n.readoutViewTracksSub,
  ),
  ReadoutViewChoice.time => (
    name: l10n.readoutViewTime,
    sub: l10n.readoutViewTimeSub,
  ),
  ReadoutViewChoice.song => (
    name: l10n.readoutViewSong,
    sub: l10n.readoutViewSongSub,
  ),
  ReadoutViewChoice.pedals => (
    name: l10n.readoutViewPedals,
    sub: l10n.readoutViewPedalsSub,
  ),
  ReadoutViewChoice.levels => (
    name: l10n.readoutViewLevels,
    sub: l10n.readoutViewLevelsSub,
  ),
};

/// Views: every view in its order, each with its grip and its switch.
class _ViewsBlock extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final setup = context.watch<ReadoutViewsCubit>().state;
    final cubit = context.read<ReadoutViewsCubit>();
    return _Block(
      title: l10n.readoutViewsViews,
      help: l10n.readoutViewsViewsHelp,
      gap: 6,
      child: ReorderableListView(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        buildDefaultDragHandles: false,
        onReorderItem: (from, to) => unawaited(cubit.move(from, to)),
        proxyDecorator: (child, _, _) =>
            ColoredBox(color: context.readoutPalette.block, child: child),
        children: [
          for (final (i, view) in setup.order.indexed)
            _ViewRow(
              key: ValueKey(view),
              index: i,
              view: view,
              on: setup.enabled.contains(view),
              last: i == setup.order.length - 1,
              onChanged: (on) => unawaited(cubit.setView(view, on: on)),
            ),
        ],
      ),
    );
  }
}

class _ViewRow extends StatelessWidget {
  const new({
    required this.index,
    required this.view,
    required this.on,
    required this.last,
    required this.onChanged,
    super.key,
  });

  final int index;
  final ReadoutViewChoice view;
  final bool on;
  final bool last;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final words = readoutViewWords(l10n, view);
    final fixed = view == ReadoutViewChoice.selectedTrack;
    return Container(
      // The board's rows are 84 high over their 2-pixel rule.
      constraints: BoxConstraints(minHeight: last ? 84 : 86),
      decoration: BoxDecoration(
        border: last
            ? null
            : Border(
                bottom: BorderSide(
                  color: context.readoutPalette.blockEdge,
                  width: 2,
                ),
              ),
      ),
      child: Row(
        spacing: 18,
        children: [
          ReorderGrip(index: index, color: context.readoutPalette.faint),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 2,
              children: [
                AppText(words.name, style: _text(context, 25, bold: true)),
                AppText(
                  words.sub,
                  style: _text(context, 19, color: context.stagePalette.muted),
                ),
              ],
            ),
          ),
          if (fixed)
            AppText(
              l10n.readoutViewsAlwaysOn,
              style: _text(context, 20, color: context.readoutPalette.faint),
            )
          else
            _Switch(
              key: Key('readout_views_switch_${view.name}'),
              on: on,
              label: words.name,
              onChanged: onChanged,
            ),
        ],
      ),
    );
  }
}

/// The board's switch, 96 x 52: ink with a dark knob at the right when on,
/// dark with a grey knob at the left when off. The knob slides over 160 ms.
class _Switch extends StatelessWidget {
  const new({
    required this.on,
    required this.label,
    required this.onChanged,
    super.key,
  });

  final bool on;
  final String label;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 160);
    return Semantics(
      toggled: on,
      label: label,
      onTap: () => onChanged(!on),
      child: _Pressable(
        radius: 26,
        onTap: () => onChanged(!on),
        child: AnimatedContainer(
          duration: duration,
          curve: Curves.easeOut,
          width: 96,
          height: 52,
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: on
                ? context.stagePalette.ink
                : context.readoutPalette.switchOff,
            borderRadius: BorderRadius.circular(26),
          ),
          child: AnimatedAlign(
            duration: duration,
            curve: Curves.easeOut,
            alignment: on ? Alignment.centerRight : Alignment.centerLeft,
            child: AnimatedContainer(
              duration: duration,
              curve: Curves.easeOut,
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: on
                    ? context.stagePalette.band
                    : context.readoutPalette.faint,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Foot modes: whether the readout follows the foot mode.
class _FootModesBlock extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final follow = context.select<ReadoutViewsCubit, bool>(
      (cubit) => cubit.state.follow,
    );
    return _Block(
      title: l10n.readoutViewsFootModes,
      gap: 10,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          Row(
            spacing: 20,
            children: [
              Expanded(
                child: AppText(
                  l10n.readoutViewsFollow,
                  style: _text(context, 24),
                ),
              ),
              _Switch(
                key: const Key('readout_views_follow'),
                on: follow,
                label: l10n.readoutViewsFollow,
                onChanged: (on) =>
                    unawaited(context.read<ReadoutViewsCubit>().follow(on: on)),
              ),
            ],
          ),
          AppText(
            l10n.readoutViewsFollowHelp,
            style: _text(
              context,
              20,
              color: context.stagePalette.muted,
              height: 1.3,
            ),
          ),
        ],
      ),
    );
  }
}

/// Starts on: the views that are on, the one the readout starts on ticked.
class _StartsOnBlock extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final setup = context.watch<ReadoutViewsCubit>().state;
    final shown = setup.shown;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 160);
    return _Block(
      title: l10n.readoutViewsStartsOn,
      help: l10n.readoutViewsStartsOnHelp,
      child: Column(
        children: [
          for (final (i, view) in shown.indexed)
            Semantics(
              button: true,
              selected: view == setup.startsOn,
              child: _Pressable(
                key: Key('readout_views_start_${view.name}'),
                ringGap: const EdgeInsets.symmetric(horizontal: 9),
                onTap: () =>
                    unawaited(context.read<ReadoutViewsCubit>().startOn(view)),
                child: Container(
                  height: i == shown.length - 1 ? 64 : 66,
                  decoration: BoxDecoration(
                    border: i == shown.length - 1
                        ? null
                        : Border(
                            bottom: BorderSide(
                              color: context.readoutPalette.blockEdge,
                              width: 2,
                            ),
                          ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: AppText(
                          readoutViewWords(l10n, view).name,
                          style: _text(context, 24),
                        ),
                      ),
                      AnimatedOpacity(
                        duration: duration,
                        curve: Curves.easeOut,
                        opacity: view == setup.startsOn ? 1 : 0,
                        child: CustomPaint(
                          size: const Size.square(20),
                          painter: _GlyphPainter.tick(
                            context.readoutPalette.sky,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The page's two glyphs, from the board's 24-unit paths with round caps:
/// the back chevron `M15 5l-7 7 7 7` (stroke 2.6, ink) and the tick
/// `M5 12l5 5 9-10` (stroke 3, sky).
class _GlyphPainter extends CustomPainter {
  const new back(this._color)
    : _points = const [Offset(15, 5), Offset(8, 12), Offset(15, 19)],
      _stroke = 2.6;

  const new tick(this._color)
    : _points = const [Offset(5, 12), Offset(10, 17), Offset(19, 7)],
      _stroke = 3;

  final List<Offset> _points;
  final double _stroke;
  final Color _color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24, size.height / 24);
    final path = Path()..moveTo(_points.first.dx, _points.first.dy);
    for (final point in _points.skip(1)) {
      path.lineTo(point.dx, point.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = _color
        ..style = PaintingStyle.stroke
        ..strokeWidth = _stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_GlyphPainter oldDelegate) => oldDelegate._color != _color;
}

/// A tap target with iOS-like feedback (SEG-227): no ripple; a highlight
/// shows at once under the finger and fades over 150 ms when it lifts.
class _Pressable extends StatefulWidget {
  const new({
    required this.onTap,
    required this.child,
    this.radius = 0,
    this.ringGap = const EdgeInsets.all(4),
    super.key,
  });

  /// The space between the control and the ring that marks it.
  final EdgeInsets ringGap;

  final VoidCallback onTap;
  final Widget child;

  /// The highlight's corner radius.
  final double radius;

  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  bool _pressed = false;

  void _press(bool pressed) {
    if (pressed != _pressed) setState(() => _pressed = pressed);
  }

  @override
  Widget build(BuildContext context) => KnobTarget(
    radius: widget.radius,
    gap: widget.ringGap,
    onPress: widget.onTap,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _press(true),
      onTapUp: (_) => _press(false),
      onTapCancel: () => _press(false),
      onTap: widget.onTap,
      child: Stack(
        children: [
          widget.child,
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedOpacity(
                opacity: _pressed ? 1 : 0,
                // At once on the press; eased away on the lift.
                duration: _pressed || MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 150),
                curve: Curves.easeOut,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: context.readoutPalette.pressed,
                    borderRadius: BorderRadius.circular(widget.radius),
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
