import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/notices/model/notice.dart';
import 'package:segno/notices/notice_types.dart';
import 'package:segno/notices/view/notice_body.dart';
import 'package:segno/notices/view/notice_countdown.dart';
import 'package:segno/notices/view/notice_glyph.dart';
import 'package:segno/notices/view/notice_sentence.dart';
import 'package:segno/notices/view/select_notices.dart';
import 'package:segno/theme/theme.dart';

/// How long a band message, the critical tint or a track's message takes to
/// come up, eased out (the redesign's open time).
const Duration stageNoticeIn = Duration(milliseconds: 160);

/// How long one takes to go (the redesign's close time).
const Duration stageNoticeOut = Duration(milliseconds: 120);

/// The band's own inset and the narrowest row it lays out, which
/// `StageTopBar` uses: the message is centred on the band, so it needs the
/// row's width to find the band's centre.
const double _bandInset = 24;
const double _narrowestRow = 1200;

/// The gap the boards keep between a message's mark, words and button.
const double _gap = 18;

/// The least room between the session name and a message.
const double _clear = 24;

/// The least room a message's words keep before its buttons give way.
const double _leastWords = 120;

/// The top band's surface while a message stands (SEG-230, `Stage notices
/// / Must act`): a critical message tints the whole band red, with a red
/// rule along its bottom edge, until it is fixed. Every other tone leaves
/// the band as it is.
///
/// It sizes nothing: the band's buttons never move. It also tells
/// [StageNoticeSlot] how wide the band is, so a message centres on it.
class StageNoticeBand extends StatelessWidget {
  /// Creates a [StageNoticeBand] around the band's [child].
  const new({required this.child, super.key});

  /// The band's content.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final critical = context.selectNotices<bool>(
      (state) => state.banner?.notice.tone == NoticeTone.critical,
    );
    return LayoutBuilder(
      builder: (context, constraints) => _BandWidth(
        width: constraints.maxWidth,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedOpacity(
                  key: const Key('notice_bar_tint'),
                  opacity: critical ? 1 : 0,
                  duration: critical ? stageNoticeIn : stageNoticeOut,
                  curve: Curves.easeOut,
                  child: const DecoratedBox(
                    decoration: BoxDecoration(
                      color: StagePalette.criticalTint,
                      border: Border(
                        bottom: BorderSide(
                          color: StagePalette.record,
                          width: 3,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            child,
          ],
        ),
      ),
    );
  }
}

class _BandWidth extends InheritedWidget {
  const new({required this.width, required super.child});

  final double width;

  static double? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_BandWidth>()?.width;

  @override
  bool updateShouldNotify(_BandWidth oldWidget) => oldWidget.width != width;
}

/// The band's leading area (SEG-230, `Stage notices`): the session name
/// ([leading]) at its edge, and a message centred on the band while one is
/// up, the session name's size and line, kept clear of the name and of the
/// readouts after it. The message, its mark, words and button and its
/// line, is centred on the band exactly; one too long for the room on both
/// sides of the centre is cut short (an ellipsis on its words), never moved.
///
/// - A passing message: its mark, the sentence, its one action, and a line
///   on the band's bottom edge, as wide as the message, that shrinks to its
///   centre as the time runs out.
/// - A brief confirmation: the pedal, what it moved, and a short fixed
///   line. Each track it moved shows its value on its own column
///   (`TrackNotice`); the band says only the values no column shows, in a
///   fixed slot so the words do not move while a value changes.
/// - A must-act message: the red dot (critical) or the tone's mark, the
///   sentence and the fix. No line: it stays until fixed. A passing message
///   takes the centre for its time, then it comes back.
/// - A message a track caused shows on its column where that column is on
///   screen and free, and here, after the track's name, where it is not:
///   the other bank, a column showing a queued action's cue, the Mixer.
///
/// A message comes up in 160 ms and goes in 120 ms, eased out; with reduced
/// motion it only fades.
class StageNoticeSlot extends StatelessWidget {
  /// Creates a [StageNoticeSlot] with the band's [leading] content.
  const new({required this.leading, super.key});

  /// The session name and what sits under it.
  final Widget leading;

  @override
  Widget build(BuildContext context) {
    final cards = stageTrackCards(context);
    final passing = context.selectNotices<({int? channel, ShownNotice shown})?>(
      (state) => state.passing(onCard: cards),
    );
    final banner = context.selectNotices<ShownNotice?>((state) => state.banner);
    // A column that says its track's own message shows no value under it,
    // so the band says that track's value instead. One bit per channel.
    final speaking = context.selectNotices<int>(
      (state) => state.held
          ? 0
          : state.tracks.keys.fold(0, (mask, channel) => mask | 1 << channel),
    );
    bool valuesOn(int channel) =>
        cards(channel) && speaking & (1 << channel) == 0;
    final Widget message;
    if (passing case (:final channel, :final shown)) {
      message = _BandMessage(
        key: ValueKey('message_${channel}_${shown.notice.id}'),
        shown: shown,
        channel: channel,
        onCard: valuesOn,
      );
    } else if (banner != null) {
      message = _BandMessage(
        key: ValueKey('banner_${banner.notice.id}'),
        shown: banner,
        mustAct: true,
        onCard: valuesOn,
      );
    } else {
      message = const SizedBox.shrink(key: ValueKey('notice_none'));
    }
    final band = _BandWidth.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final slot = constraints.maxWidth;
        // The row the slot starts is the band less its insets, laid out at
        // no less than the narrowest row; its centre is the band's.
        final centre = band == null
            ? slot / 2
            : math.max(band - 2 * _bandInset, _narrowestRow) / 2;
        return CustomMultiChildLayout(
          delegate: _SlotLayout(centre),
          children: [
            LayoutId(id: _Slot.leading, child: leading),
            LayoutId(
              id: _Slot.message,
              child: LayoutBuilder(
                builder: (context, box) => _MessageMotion(
                  child: KeyedSubtree(
                    key: message.key,
                    child: CustomSingleChildLayout(
                      // The message box ends where the slot ends.
                      delegate: _CentreOn(centre - (slot - box.maxWidth)),
                      child: message,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Which of [_SlotLayout]'s children.
enum _Slot { leading, message }

/// The session name at the leading edge, centred on the line, and the
/// message's box over the rest of the slot.
class _SlotLayout extends MultiChildLayoutDelegate {
  new(this.centre);

  /// The band's centre, in the slot.
  final double centre;

  @override
  void performLayout(Size size) {
    // The name ends where a message as wide as the room right of the
    // centre would start, so a long name is cut short rather than leave a
    // centred message no room.
    final nameRoom = (centre - (size.width - centre) - _clear)
        .clamp(0, size.width)
        .toDouble();
    final leading = layoutChild(
      _Slot.leading,
      BoxConstraints(maxWidth: nameRoom, maxHeight: size.height),
    );
    positionChild(_Slot.leading, Offset(0, (size.height - leading.height) / 2));
    final left = leading.width + _clear;
    final width = math.max(0, size.width - left).toDouble();
    layoutChild(
      _Slot.message,
      BoxConstraints.tightFor(width: width, height: size.height),
    );
    positionChild(_Slot.message, Offset(left, 0));
  }

  @override
  bool shouldRelayout(_SlotLayout oldDelegate) => oldDelegate.centre != centre;
}

/// Centres its child on [centre], kept inside the box.
class _CentreOn extends SingleChildLayoutDelegate {
  const new(this.centre);

  final double centre;

  /// As wide as fits on both sides of [centre] in a box [width] wide: a
  /// message too long for it is cut short, never moved off the centre.
  double _room(double width) =>
      math.max(0, 2 * math.min(centre, width - centre)).toDouble();

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        maxWidth: _room(constraints.maxWidth),
        minHeight: constraints.maxHeight,
        maxHeight: constraints.maxHeight,
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) =>
      Offset(centre - childSize.width / 2, 0);

  @override
  bool shouldRelayout(_CentreOn oldDelegate) => oldDelegate.centre != centre;
}

/// A message coming up rises 8 px as it fades in over 160 ms; one going
/// fades out over 120 ms. One message giving way to another is one change
/// of 160 ms: the old one fades out over the first half and the new one
/// fades in over the second, never both at once (brief rule 7), so a
/// button whose label changes ("Undo", then "Redo") never shows two
/// labels. With reduced motion they only fade.
class _MessageMotion extends StatefulWidget {
  const new({required this.child});

  /// The message, keyed by what it says; `notice_none` is no message.
  final Widget child;

  @override
  State<_MessageMotion> createState() => _MessageMotionState();
}

class _MessageMotionState extends State<_MessageMotion>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fade = AnimationController(
    vsync: this,
    value: _isNone(widget.child) ? 0 : 1,
  );

  /// What is drawn: the message going while it fades, then the new one.
  late Widget _shown = widget.child;

  /// Whether the message drawn is rising in, so it moves as it fades.
  bool _rising = false;

  static bool _isNone(Widget child) =>
      child.key == const ValueKey('notice_none');

  @override
  void didUpdateWidget(_MessageMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.child;
    if (next.key == _shown.key) {
      // The same message, said again or with new values: in place. One
      // that comes back while it fades out fades back in from where it is.
      _shown = next;
      if (!_isNone(next) &&
          (_fade.status == AnimationStatus.reverse || _fade.value < 1)) {
        _rising = false;
        unawaited(
          _fade
              .animateTo(1, duration: stageNoticeIn, curve: Curves.easeOut)
              .orCancel
              .catchError((Object _) {}),
        );
      }
      return;
    }
    unawaited(_change(next));
  }

  Future<void> _change(Widget next) async {
    final goes = !_isNone(_shown) && _fade.value > 0;
    final comes = !_isNone(next);
    final half = Duration(microseconds: stageNoticeIn.inMicroseconds ~/ 2);
    if (goes) {
      _rising = false;
      await _fade
          .animateBack(
            0,
            duration: comes ? half : stageNoticeOut,
            curve: Curves.easeOut,
          )
          .orCancel
          .catchError((Object _) {});
      // A newer message took over while this one faded.
      if (!mounted || widget.child.key != next.key) return;
    }
    setState(() {
      _shown = widget.child;
      _rising = comes;
    });
    if (!comes) return;
    await _fade
        .animateTo(
          1,
          duration: goes ? half : stageNoticeIn,
          curve: Curves.easeOut,
        )
        .orCancel
        .catchError((Object _) {});
  }

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final faded = FadeTransition(opacity: _fade, child: _shown);
    if (still) return faded;
    return AnimatedBuilder(
      animation: _fade,
      builder: (context, child) => Transform.translate(
        // Only the incoming one rises; the outgoing one fades in place.
        offset: Offset(0, _rising ? 8 * (1 - _fade.value) : 0),
        child: child,
      ),
      child: faded,
    );
  }
}

/// Which tracks say their own messages on a column on screen: the active
/// bank's in the Track and Wave views, less a column the Track view gives
/// to a queued action's cue. None on the Mixer, whose strips are all
/// controls. Shared by the band and the columns, so each message is said in
/// one place.
bool Function(int channel) stageTrackCards(BuildContext context) {
  final view = context.select<TracksCubit, StageView>(
    (cubit) => cubit.state.stageView,
  );
  final bank = context.select<ControlCubit, int>(
    (cubit) => cubit.state.activeBank,
  );
  // One bit per channel: an int, so a meter tick that changes none of them
  // rebuilds nothing.
  final mask = context.select<LooperBloc, int>((bloc) {
    if (view == StageView.mixer) return 0;
    final looper = bloc.state;
    var mask = 0;
    for (final track in looper.tracks) {
      final channel = track.channel;
      if (channel ~/ ControlState.tracksPerBank != bank) continue;
      final cue = track.pending || looper.songWaitingSection == channel;
      if (view == StageView.track && cue) continue;
      mask |= 1 << channel;
    }
    return mask;
  });
  return (channel) => mask & (1 << channel) != 0;
}

/// One message in the band.
class _BandMessage extends StatelessWidget {
  const new({
    required this.shown,
    required this.onCard,
    this.channel,
    this.mustAct = false,
    super.key,
  });

  final ShownNotice shown;

  /// The track that caused it, when the band says a track's message.
  final int? channel;

  /// Whether it stands until fixed: no time line.
  final bool mustAct;

  /// Whether a track's column on screen says its own values.
  final bool Function(int channel) onCard;

  /// The brief line's width (`Stage notices / Brief`).
  static const double briefLine = 160;

  @override
  Widget build(BuildContext context) {
    final notice = shown.notice;
    final row = _MessageRow(
      notice: notice,
      channel: channel,
      body: (l10n) => noticeBodyText(notice, l10n, onCard: onCard),
    );
    final progress = notice.progress;
    if (mustAct && progress == null) {
      return Center(widthFactor: 1, child: row);
    }
    if (progress != null) {
      // The 620 line is centred on the message, past its ends if need be.
      return Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          row,
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 3,
            child: OverflowBox(
              minWidth: 0,
              maxWidth: _Progress._full,
              child: _Progress(progress: progress),
            ),
          ),
        ],
      );
    }
    final line = _TimeLeft(key: ValueKey(shown.serial), shown: shown);
    if (notice.brief) {
      return Stack(
        alignment: Alignment.center,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: briefLine),
            child: Center(widthFactor: 1, child: row),
          ),
          Positioned(bottom: 0, width: briefLine, height: 3, child: line),
        ],
      );
    }
    return Stack(
      alignment: Alignment.center,
      children: [
        row,
        Positioned(left: 0, right: 0, bottom: 0, height: 3, child: line),
      ],
    );
  }
}

/// The mark, the sentence and the buttons, 18 apart, on the band's line.
///
/// The buttons take at most half the room: in a band too narrow for that
/// (a small window) the message keeps its words and drops the buttons, the
/// put-off one first. A button is never the only way.
class _MessageRow extends StatelessWidget {
  const new({required this.notice, required this.body, this.channel});

  final Notice notice;
  final int? channel;
  final String? Function(AppLocalizations l10n) body;

  static const TextStyle _title = TextStyle(
    color: StagePalette.ink,
    fontSize: 30,
    fontWeight: FontWeight.w600,
  );

  static const TextStyle _rest = TextStyle(
    color: StagePalette.muted,
    fontSize: 30,
    fontWeight: FontWeight.w400,
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final channel = this.channel;
    final trackName = channel == null
        ? null
        : l10n.trackName(
            context.select<TracksCubit, List<String>>(
              (cubit) => cubit.state.names,
            ),
            channel,
          );
    final critical = notice.tone == NoticeTone.critical;
    final lead = critical && notice.icon == null
        ? const NoticeDot()
        : NoticeGlyph.shows(notice)
        ? NoticeGlyph(notice: notice, size: 30)
        : null;
    final body = this.body(l10n);
    return LayoutBuilder(
      builder: (context, constraints) {
        double buttons(Iterable<NoticeAction?> actions) {
          var width = 0.0;
          for (final action in actions.nonNulls) {
            width += _gap + _ActionButton.widthOf(context, action);
          }
          return width;
        }

        final leadWidth = lead == null ? 0.0 : _gap + 30;
        // The buttons stay while the words keep a little room; the words
        // are cut short first, a button only after them.
        final room = constraints.maxWidth - _leastWords;
        var action = notice.action;
        var secondary = notice.secondary;
        if (leadWidth + buttons([action, secondary]) > room) secondary = null;
        if (leadWidth + buttons([action]) > room) action = null;
        return Semantics(
          liveRegion: true,
          container: true,
          child: Row(
            key: Key('notice_bar_${notice.id}'),
            mainAxisSize: MainAxisSize.min,
            spacing: _gap,
            children: [
              ?lead,
              Flexible(
                child: NoticeSentence(
                  key: const Key('notice_bar_text'),
                  title: notice.title(l10n),
                  titleStyle: _title,
                  body: body,
                  bodyStyle: _rest,
                  bodyMinWidth: notice.brief && body != null
                      ? noticeValueSlotWidth(context, _rest)
                      : null,
                  source: trackName,
                  sourceStyle: _rest.copyWith(fontWeight: FontWeight.w600),
                  // One line when it fits; otherwise two at 24, which the
                  // band's 112 holds, cut short only past them (owner,
                  // SEG-230).
                  wraps: true,
                  maxLines: 2,
                  wrappedFontSize: 24,
                ),
              ),
              if (secondary != null)
                _ActionButton(
                  action: secondary,
                  tone: notice.tone,
                  quiet: true,
                ),
              if (action != null)
                _ActionButton(action: action, tone: notice.tone),
            ],
          ),
        );
      },
    );
  }
}

/// A message's one action: 56 high, a 2 px edge, red-edged on a critical
/// message. A way to put the message off is its word alone, in grey.
class _ActionButton extends StatefulWidget {
  const new({required this.action, required this.tone, this.quiet = false});

  final NoticeAction action;
  final NoticeTone tone;
  final bool quiet;

  static const TextStyle _label = TextStyle(
    color: StagePalette.ink,
    fontSize: 22,
    fontWeight: FontWeight.w600,
  );

  /// The board's 22 each side of the word, inside the 2 px edge.
  static const double _padding = 22;

  /// How long a press takes to ease back (brief rule 10).
  static const Duration _release = Duration(milliseconds: 150);

  /// How wide [action]'s button is drawn.
  static double widthOf(BuildContext context, NoticeAction action) =>
      2 * _padding +
      noticeTextWidth(context, action.label(context.l10n), _label);

  @override
  State<_ActionButton> createState() => _ActionButtonState();
}

/// Touch feedback as on iOS, not a ripple (brief rule 10): the pressed fill
/// and edge at once on touch-down, easing back over 150 ms.
class _ActionButtonState extends State<_ActionButton> {
  bool _pressed = false;

  void _press(bool pressed) {
    if (mounted && pressed != _pressed) setState(() => _pressed = pressed);
  }

  @override
  Widget build(BuildContext context) {
    final action = widget.action;
    final label = action.label(context.l10n);
    final edge = widget.quiet
        ? null
        : _pressed
        ? StagePalette.edgePressed
        : widget.tone == NoticeTone.critical
        ? StagePalette.criticalEdge
        : StagePalette.noticeEdge;
    return Listener(
      onPointerDown: (_) => _press(true),
      onPointerUp: (_) => _press(false),
      onPointerCancel: (_) => _press(false),
      child: FocusableTapTarget(
        key: switch (action.id) {
          final id? => Key(id),
          null => null,
        },
        semanticLabel: label,
        borderRadius: 12,
        onTap: action.onPressed,
        child: AnimatedContainer(
          duration: _pressed ? Duration.zero : _ActionButton._release,
          curve: Curves.easeOut,
          height: 56,
          padding: const EdgeInsets.symmetric(
            horizontal: _ActionButton._padding - 2,
          ),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _pressed
                ? StagePalette.buttonPressed
                : StagePalette.buttonPressed.withValues(alpha: 0),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: edge ?? StagePalette.noticeEdge.withValues(alpha: 0),
              width: 2,
            ),
          ),
          child: AppText(
            label,
            maxLines: 1,
            style: _ActionButton._label.copyWith(
              color: widget.quiet ? StagePalette.muted : StagePalette.ink,
            ),
          ),
        ),
      ),
    );
  }
}

/// How far the work has gone (`System / Backing up`, owner change): the
/// whole 620 line drawn dim, so its end shows, and [progress] of it filled
/// bright from the left, easing to each new share over 160 ms.
class _Progress extends StatelessWidget {
  const new({required this.progress});

  final double progress;

  /// The board's full line.
  static const double _full = 620;

  static const _round = BorderRadius.all(Radius.circular(2));

  @override
  Widget build(BuildContext context) => Container(
    key: const Key('notice_bar_progress'),
    width: _full,
    decoration: const BoxDecoration(
      color: StagePalette.noticeEdge,
      borderRadius: _round,
    ),
    alignment: Alignment.centerLeft,
    child: AnimatedContainer(
      key: const Key('notice_bar_progress_done'),
      duration: stageNoticeIn,
      curve: Curves.easeOut,
      width: _full * progress.clamp(0, 1),
      decoration: const BoxDecoration(
        color: StagePalette.ink,
        borderRadius: _round,
      ),
    ),
  );
}

/// The time-left line: 3 high, rounded, grey, shrinking to its centre at a
/// steady rate until the message goes.
class _TimeLeft extends StatelessWidget {
  const new({required this.shown, super.key});

  final ShownNotice shown;

  @override
  Widget build(BuildContext context) => NoticeCountdown(
    shown: shown,
    builder: (context, left) => Center(
      child: FractionallySizedBox(
        key: const Key('notice_bar_time_left'),
        widthFactor: left,
        heightFactor: 1,
        child: const DecoratedBox(
          decoration: BoxDecoration(
            color: StagePalette.muted,
            borderRadius: BorderRadius.all(Radius.circular(2)),
          ),
        ),
      ),
    ),
  );
}
