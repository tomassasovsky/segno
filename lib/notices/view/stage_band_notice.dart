import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/app/app_notices.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/looper/view/stage_top_bar.dart' show StageTopBar;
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

/// The gap the boards keep between a message's mark, words and button.
const double _gap = 18;

/// The least room a message's words keep before its buttons give way.
const double _leastWords = 120;

/// The top band's surface while a message stands (SEG-230, `Stage notices
/// / Must act`): a critical message tints the whole band red, with a red
/// rule along its bottom edge, until it is fixed. Every other tone leaves
/// the band as it is.
///
/// It sizes nothing: the band's buttons never move.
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
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedOpacity(
              key: const Key('notice_bar_tint'),
              opacity: critical ? 1 : 0,
              duration: critical ? stageNoticeIn : stageNoticeOut,
              curve: Curves.easeOut,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: context.stagePalette.criticalTint,
                  border: Border(
                    bottom: BorderSide(
                      color: context.stagePalette.record,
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
    );
  }
}

/// The must-act messages the edit panel over the stage says itself: that
/// effects are off, while it is open on the one chain that is.
///
/// For the bars the panel opens under: the stage's band and Speed's top bar.
Set<String> saidByEditPanel(BuildContext context) {
  final edits = context.select<StageEditCubit, StageEditState>(
    (cubit) => cubit.state,
  );
  final said = context.select<LooperBloc, bool>((bloc) {
    final held = bloc.state.fxHoldNotice;
    return held.isNotEmpty && held.every(edits.showsEffects);
  });
  return said ? const {AppNoticeId.fxHeld} : const {};
}

/// The band's message (SEG-230, `Stage notices`), the session name's size
/// and line. The band's row gives it a box centred on the band, kept clear
/// of the name and of the readouts beside it, and it centres in that box:
/// one too long for the room is cut short (an ellipsis on its words), never
/// moved.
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
class StageNoticeMessage extends StatelessWidget {
  /// Creates a [StageNoticeMessage].
  const new({this.namesInstrument, this.standing, super.key});

  /// Whether the band names the instrument the keyboard plays while its
  /// centre says nothing; null for a band that never does.
  final bool Function()? namesInstrument;

  /// What the band's centre says while no message shows, with a key of its
  /// own; null for nothing.
  final Widget? standing;

  /// The newest passing message, or null when that is a change of instrument
  /// and the band names the new one in its place (SEG-346): when [named] says
  /// it can, and no must-act message holds the centre.
  static ({int? channel, ShownNotice shown})? _passing(
    NoticesState state, {
    required bool Function(int channel) cards,
    required Set<String> said,
    required bool Function() named,
  }) {
    final newest = state.passing(onCard: cards);
    final saidByBand =
        newest?.shown.notice.id == AppNoticeId.externalInstrument &&
        state.bannerExcept(said) == null &&
        named();
    return saidByBand ? null : newest;
  }

  /// Whether the band has a message to show; for a band with nothing
  /// [standing] on its centre.
  static bool shows(
    BuildContext context, {
    required bool Function() namesInstrument,
  }) {
    final cards = stageTrackCards(context);
    final said = saidByEditPanel(context);
    return context.selectNotices<bool>(
      (state) =>
          state.bannerExcept(said) != null ||
          _passing(state, cards: cards, said: said, named: namesInstrument) !=
              null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final cards = stageTrackCards(context);
    final said = saidByEditPanel(context);
    final passing = context.selectNotices<({int? channel, ShownNotice shown})?>(
      (state) => _passing(
        state,
        cards: cards,
        said: said,
        named: () => standing == null && (namesInstrument?.call() ?? false),
      ),
    );
    final banner = context.selectNotices<ShownNotice?>(
      (state) => state.bannerExcept(said),
    );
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
      message = standing ?? const SizedBox.shrink(key: ValueKey('notice_none'));
    }
    return _MessageMotion(
      child: KeyedSubtree(
        key: message.key,
        // As high as the band, so the line is drawn on the band's edge and
        // not under the words (SEG-274).
        child: Center(
          child: SizedBox(height: double.infinity, child: message),
        ),
      ),
    );
  }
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
/// bank's, less a column that gives its place to a queued action's cue.
/// None while a foot mode takes the columns' place, so the band says every
/// track's message and value then. Shared by the band and the columns, so
/// each message is said in one place.
bool Function(int channel) stageTrackCards(BuildContext context) {
  final columns = context.select<ControlCubit, bool>(
    (cubit) => cubit.state.mode.isPlateState,
  );
  final bank = context.select<ControlCubit, int>(
    (cubit) => cubit.state.activeBank,
  );
  // One bit per channel: an int, so a meter tick that changes none of them
  // rebuilds nothing.
  final mask = context.select<LooperBloc, int>((bloc) {
    final looper = bloc.state;
    var mask = 0;
    for (final track in looper.tracks) {
      final channel = track.channel;
      if (channel ~/ ControlState.tracksPerBank != bank) continue;
      final cue =
          track.pending ||
          track.wait != null ||
          looper.songWaitingSection == channel;
      if (cue) continue;
      mask |= 1 << channel;
    }
    return mask;
  });
  return (channel) => columns && mask & (1 << channel) != 0;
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

  /// Where the line sits: on the band's bottom edge, over the band's rule.
  static const double _edge = -StageTopBar.rule;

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
            bottom: _edge,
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
        clipBehavior: Clip.none,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: briefLine),
            child: Center(widthFactor: 1, child: row),
          ),
          Positioned(bottom: _edge, width: briefLine, height: 3, child: line),
        ],
      );
    }
    return Stack(
      alignment: Alignment.center,
      clipBehavior: Clip.none,
      children: [
        row,
        Positioned(left: 0, right: 0, bottom: _edge, height: 3, child: line),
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

  static TextStyle _title(BuildContext context) => TextStyle(
    color: context.stagePalette.ink,
    fontSize: 30,
    fontWeight: FontWeight.w600,
  );

  static TextStyle _rest(BuildContext context) => TextStyle(
    color: context.stagePalette.muted,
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
                  titleStyle: _title(context),
                  body: body,
                  shortBody: notice.shortBody?.call(l10n),
                  bodyStyle: _rest(context),
                  bodyMinWidth: notice.brief && body != null
                      ? noticeValueSlotWidth(context, _rest(context))
                      : null,
                  source: trackName,
                  sourceStyle: _rest(context)
                      .copyWith(fontWeight: FontWeight.w600),
                  // One line when it fits; otherwise two at 24, which the
                  // band's 112 holds, cut short only past them (owner,
                  // SEG-230).
                  wraps: true,
                  maxLines: 2,
                  wrappedFontSize: 24,
                ),
              ),
              if (secondary != null && !secondary.closes)
                _ActionButton(
                  action: secondary,
                  tone: notice.tone,
                  quiet: true,
                ),
              if (action != null)
                _ActionButton(action: action, tone: notice.tone),
              if (secondary != null && secondary.closes)
                _ActionButton(
                  action: secondary,
                  tone: notice.tone,
                  quiet: true,
                ),
            ],
          ),
        );
      },
    );
  }
}

/// A message's one action: 56 high, a 2 px edge, red-edged on a critical
/// message. A way to put the message off is its word alone, in grey, or a
/// close cross.
class _ActionButton extends StatefulWidget {
  const new({required this.action, required this.tone, this.quiet = false});

  final NoticeAction action;
  final NoticeTone tone;
  final bool quiet;

  static TextStyle _label(BuildContext context) => TextStyle(
    color: context.stagePalette.ink,
    fontSize: 22,
    fontWeight: FontWeight.w600,
  );

  static const double _height = 56;

  /// The board's 22 each side of the word, inside the 2 px edge.
  static const double _padding = 22;

  /// How long a press takes to ease back (brief rule 10).
  static const Duration _release = Duration(milliseconds: 150);

  static TextStyle _filledLabel(BuildContext context) => TextStyle(
    color: context.stagePalette.band,
    fontSize: 24,
    fontWeight: FontWeight.w800,
  );

  /// The white button's 28 each side of the word.
  static const double _filledPadding = 28;

  static TextStyle _labelOf(BuildContext context, NoticeAction action) =>
      action.filled ? _filledLabel(context) : _label(context);

  static double _paddingOf(NoticeAction action) =>
      action.filled ? _filledPadding : _padding;

  /// How wide [action]'s button is drawn.
  static double widthOf(BuildContext context, NoticeAction action) =>
      action.closes
      ? _height
      : 2 * _paddingOf(action) +
            noticeTextWidth(
              context,
              action.label(context.l10n),
              _labelOf(context, action),
            );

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
    final radius = action.filled ? 14.0 : 12.0;
    final edge = widget.quiet || action.filled
        ? null
        : _pressed
        ? context.stagePalette.edgePressed
        : widget.tone == NoticeTone.critical
        ? context.stagePalette.criticalEdge
        : context.stagePalette.noticeEdge;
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
        borderRadius: radius,
        onTap: action.onPressed,
        child: AnimatedContainer(
          duration: _pressed ? Duration.zero : _ActionButton._release,
          curve: Curves.easeOut,
          height: _ActionButton._height,
          width: action.closes ? _ActionButton._height : null,
          padding: action.closes
              ? null
              : EdgeInsets.symmetric(
                  horizontal: _ActionButton._paddingOf(action) - 2,
                ),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: action.filled
                ? context.stagePalette.ink.withValues(alpha: _pressed ? 0.8 : 1)
                : _pressed
                ? context.stagePalette.buttonPressed
                : context.stagePalette.buttonPressed.withValues(alpha: 0),
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(
              color:
                  edge ?? context.stagePalette.noticeEdge.withValues(alpha: 0),
              width: 2,
            ),
          ),
          child: action.closes
              ? StageGlyphView(
                  glyph: StageGlyph.close,
                  color: context.stagePalette.muted,
                )
              : AppText(
                  label,
                  maxLines: 1,
                  style: _ActionButton._labelOf(context, action).copyWith(
                    color: widget.quiet ? context.stagePalette.muted : null,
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
    decoration: BoxDecoration(
      color: context.stagePalette.noticeEdge,
      borderRadius: _round,
    ),
    alignment: Alignment.centerLeft,
    child: AnimatedContainer(
      key: const Key('notice_bar_progress_done'),
      duration: stageNoticeIn,
      curve: Curves.easeOut,
      width: _full * progress.clamp(0, 1),
      decoration: BoxDecoration(
        color: context.stagePalette.ink,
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
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: context.stagePalette.muted,
            borderRadius: const BorderRadius.all(Radius.circular(2)),
          ),
        ),
      ),
    ),
  );
}
