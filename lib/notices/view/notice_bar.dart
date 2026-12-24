import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/view/stage_glyphs.dart';
import 'package:segno/notices/model/notice.dart';
import 'package:segno/notices/notice_types.dart';
import 'package:segno/notices/view/notice_body.dart';
import 'package:segno/notices/view/notice_countdown.dart';
import 'package:segno/notices/view/notice_palette.dart';
import 'package:segno/notices/view/notice_sentence.dart';
import 'package:segno/notices/view/select_notices.dart';
import 'package:segno/theme/theme.dart';

/// How long the top bar's centre takes to cross-fade between the session
/// name, a message and a must-act message.
const Duration _fade = Duration(milliseconds: 160);

/// How long a must-act tint takes to come up or go.
const Duration _tintFade = Duration(milliseconds: 240);

/// A top bar's surface (#1562): the rule along its bottom edge, and, while a
/// must-act message stands, the tone's tint over the whole bar with the
/// tone's rule under it.
///
/// It sizes nothing: the bar keeps its own height and its controls stay
/// exactly where they are in every state. Every top bar wraps its content in
/// one: the stage's, the performance views' and the settings frame's.
class NoticeBar extends StatelessWidget {
  /// Creates a [NoticeBar] around a top bar's [child].
  const new({
    required this.child,
    this.restingRule,
    this.leaves = const {},
    super.key,
  });

  /// The bar's content.
  final Widget child;

  /// Must-act messages a page shows in its own way, by id: the bar neither
  /// says them nor takes their tone.
  final Set<String> leaves;

  /// The rule's colour while no must-act message stands; the stage's
  /// [SurfaceTheme.line] when null.
  final Color? restingRule;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final theme = context.noticeTheme;
    final tone = context.selectNotices<NoticeTone?>((state) {
      final banner = state.banner?.notice;
      return banner == null || leaves.contains(banner.id) ? null : banner.tone;
    });
    final colors = tone == null ? null : NoticePalette.of(surface, tone);
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: AnimatedContainer(
            key: const Key('notice_bar_tint'),
            duration: _disabled(context) ? Duration.zero : _tintFade,
            color: colors?.tint ?? Colors.transparent,
          ),
        ),
        Positioned(
          key: const Key('notice_bar_rule'),
          left: 0,
          right: 0,
          bottom: 0,
          height: colors == null ? 1 : theme.ruleThickness,
          child: ColoredBox(color: colors?.line ?? restingRule ?? surface.line),
        ),
        child,
      ],
    );
  }
}

/// The top bar's centre (#1562): the session name ([fallback]) until there
/// is something to say, then the message in its place, on the name's
/// baseline and at its size.
///
/// - A passing message: its icon, the sentence, its one action, and a line
///   on the bar's bottom edge, exactly as wide as the message, that shrinks
///   to its centre as the time runs out. A brief confirmation's line is
///   [NoticeTheme.confirmationLineWidth], centred on the message, and the
///   value keeps one slot so a shorter reading does not move the title.
/// - A must-act message: the dot or icon, the sentence and the one fix,
///   while [NoticeBar] tints the bar. A passing message still takes the
///   centre for its time, then the must-act message comes back.
/// - A message a track caused is said on the track's card where that card
///   is on screen ([trackCards]), and here, after the track's name, where it
///   is not: the other bank, the Mixer (whose strip is all controls), the
///   performance views and the settings pages.
///
/// Laid out by `TopBarLayout` at the bar's full height.
class NoticeBarMessage extends StatelessWidget {
  /// Creates a [NoticeBarMessage].
  const new({
    this.fallback,
    this.trackCards,
    this.rise = false,
    this.twoLines = false,
    this.leaves = const {},
    super.key,
  });

  /// Whether a message too long for one line goes to two smaller ones, as on
  /// the stage band, rather than being cut: for a bar whose own controls
  /// leave the message little room.
  final bool twoLines;

  /// Must-act messages a page shows in its own way, by id: left unsaid.
  final Set<String> leaves;

  /// The stage band's motion (SEG-232): a message going fades out in place
  /// over [_bandOut]; the next waits [_bandWait], the band's morph, so a
  /// status that gave way has left and the message never shows both
  /// messages or reflows as it comes, then rises 8 px as it fades in over
  /// [_bandIn] (brief rule 7). With reduced motion
  /// they switch at once, as the bar's other messages do.
  final bool rise;

  static const Duration _bandOut = Duration(milliseconds: 80);
  static const Duration _bandWait = Duration(milliseconds: 160);
  static const Duration _bandIn = Duration(milliseconds: 160);

  /// What the centre shows when nothing is said: the session name on the
  /// stage, nothing elsewhere.
  final Widget? fallback;

  /// Whether a track's card is on this screen to say its own messages; null
  /// on a screen with no track cards, where the bar says every track's.
  final bool Function(int channel)? trackCards;

  @override
  Widget build(BuildContext context) {
    final passing = context.selectNotices<({int? channel, ShownNotice shown})?>(
      (state) => state.passing(onCard: trackCards),
    );
    final banner = context.selectNotices<ShownNotice?>(
      (state) => state.bannerExcept(leaves),
    );
    final Widget current;
    if (passing case (:final channel, :final shown)) {
      current = Center(
        key: ValueKey('message_${channel}_${shown.notice.id}'),
        widthFactor: 1,
        // As high as the bar, whatever holds it, so the line is drawn on
        // the bar's edge and not under the words (SEG-274).
        child: SizedBox(
          height: double.infinity,
          child: _PassingMessage(
            shown: shown,
            channel: channel,
            onCard: trackCards,
            band: rise || twoLines,
          ),
        ),
      );
    } else if (banner != null) {
      current = _MustActMessage(
        key: ValueKey('banner_${banner.notice.id}'),
        notice: banner.notice,
        band: rise || twoLines,
      );
    } else {
      current = KeyedSubtree(
        key: const ValueKey('notice_bar_fallback'),
        child: Center(widthFactor: 1, child: fallback ?? const SizedBox()),
      );
    }
    // One baseline for every string in the centre: the content-based nudge
    // would move an all-caps session name a pixel off a message's line.
    return AppTextOptics(
      opticalOffset: Offset.zero,
      child: rise
          ? AnimatedSwitcher(
              // The incoming one waits out what goes.
              duration: _disabled(context)
                  ? Duration.zero
                  : _bandWait + _bandIn,
              reverseDuration: _disabled(context) ? Duration.zero : _bandOut,
              layoutBuilder: (current, previous) => Stack(
                fit: StackFit.passthrough,
                alignment: Alignment.center,
                children: [...previous, ?current],
              ),
              transitionBuilder: (child, animation) => _BandMotion(
                animation: animation,
                still: _disabled(context),
                child: child,
              ),
              child: current,
            )
          : AnimatedSwitcher(
              duration: _disabled(context) ? Duration.zero : _fade,
              layoutBuilder: (current, previous) => Stack(
                fit: StackFit.passthrough,
                alignment: Alignment.center,
                children: [...previous, ?current],
              ),
              child: current,
            ),
    );
  }
}

/// [NoticeBarMessage.rise]'s motion for one message: coming, it waits
/// what goes, then rises 8 px as it fades in; going, it fades in place.
class _BandMotion extends StatelessWidget {
  const new({
    required this.animation,
    required this.still,
    required this.child,
  });

  final Animation<double> animation;
  final bool still;
  final Widget child;

  static final Curve _in = Interval(
    NoticeBarMessage._bandWait.inMicroseconds /
        (NoticeBarMessage._bandWait + NoticeBarMessage._bandIn).inMicroseconds,
    1,
    curve: Curves.easeOut,
  );

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: animation,
    builder: (context, child) {
      final going = animation.status == AnimationStatus.reverse;
      final t = going ? animation.value : _in.transform(animation.value);
      return Opacity(
        opacity: t,
        child: still || going
            ? child
            : Transform.translate(offset: Offset(0, 8 * (1 - t)), child: child),
      );
    },
    child: child,
  );
}

/// A message that goes by itself, with its time-left line.
class _PassingMessage extends StatelessWidget {
  const new({
    required this.shown,
    this.channel,
    this.onCard,
    this.band = false,
  });

  final ShownNotice shown;

  /// Which tracks' columns are on screen to show their own values.
  final bool Function(int channel)? onCard;

  /// On the stage band: the words give way before the buttons do.
  final bool band;

  /// The track that caused it, when the bar says a track's message.
  final int? channel;

  @override
  Widget build(BuildContext context) {
    final notice = shown.notice;
    final colors = NoticePalette.resolve(context, notice.tone);
    final theme = context.noticeTheme;
    final row = _MessageRow(
      notice: notice,
      lead: noticeIcon(notice) == null
          ? null
          : _Icon(notice: notice, color: colors.mark),
      channel: channel,
      onCard: onCard,
      band: band,
    );
    final timeLeft = _TimeLeft(
      key: ValueKey(shown.serial),
      shown: shown,
      color: colors.line,
    );
    if (!notice.brief) {
      return Stack(
        alignment: Alignment.center,
        children: [
          row,
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: theme.timeLineThickness,
            child: timeLeft,
          ),
        ],
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final room = constraints.maxWidth;
        final lineWidth = room < theme.confirmationLineWidth
            ? room
            : theme.confirmationLineWidth;
        return Stack(
          alignment: Alignment.center,
          children: [
            SizedBox(
              width: lineWidth,
              child: Center(child: row),
            ),
            Positioned(
              bottom: 0,
              width: lineWidth,
              height: theme.timeLineThickness,
              child: timeLeft,
            ),
          ],
        );
      },
    );
  }
}

/// A must-act message: the critical dot or the tone's icon, the sentence and
/// the fix. No time line: it stays until its condition is over.
class _MustActMessage extends StatelessWidget {
  const new({required this.notice, this.band = false, super.key});

  final Notice notice;

  /// On the stage band: the words give way before the buttons do.
  final bool band;

  @override
  Widget build(BuildContext context) {
    final colors = NoticePalette.resolve(context, notice.tone);
    final theme = context.noticeTheme;
    final lead = notice.tone == NoticeTone.critical && notice.icon == null
        ? DecoratedBox(
            key: const Key('notice_bar_dot'),
            decoration: BoxDecoration(
              color: colors.mark,
              shape: BoxShape.circle,
            ),
            child: SizedBox.square(dimension: theme.dotSize),
          )
        : noticeIcon(notice) == null
        ? null
        : _Icon(notice: notice, color: colors.mark);
    return Center(
      widthFactor: 1,
      child: _MessageRow(notice: notice, lead: lead, band: band),
    );
  }
}

/// The icon, the sentence and the action, centred on the bar's centre line.
///
/// The sentence is one paragraph — the title, then the body in the
/// secondary colour — so the two share a baseline and the body is the part
/// cut short when the bar has no room.
class _MessageRow extends StatelessWidget {
  const new({
    required this.notice,
    required this.lead,
    this.channel,
    this.onCard,
    this.band = false,
  });

  final Notice notice;
  final Widget? lead;
  final int? channel;
  final bool Function(int channel)? onCard;

  /// On the stage band (SEG-232), where the message keeps the band's centre
  /// and its room is what that leaves: the words go to two smaller lines
  /// and lose their body before they are cut, and a button goes only when
  /// it cannot fit at all.
  final bool band;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final spacing = context.spacing;
    final theme = context.noticeTheme;
    final channel = this.channel;
    final trackName = channel == null
        ? null
        : l10n.trackName(
            context.select<TracksCubit, List<String>>(
              (cubit) => cubit.state.names,
            ),
            channel,
          );
    final title = notice.title(l10n);
    final body = noticeBodyText(notice, l10n, onCard: onCard);
    final titleStyle = theme.barTitle.copyWith(color: surface.textPrimary);
    final bodyStyle = theme.barBody.copyWith(color: surface.textSecondary);
    // The buttons take at most half of the room: in a bar too narrow for
    // that (a small desktop window) the message keeps its words and drops
    // the buttons, the put-off one first. A button is never the only way.
    return LayoutBuilder(
      builder: (context, constraints) {
        double buttons(Iterable<NoticeAction?> actions) {
          var width = 0.0;
          for (final action in actions.nonNulls) {
            width += spacing.xl + _ActionButton.widthOf(context, action);
          }
          return width;
        }

        final lead = this.lead == null ? 0.0 : spacing.lg + _leadWidth(theme);
        final room = band ? constraints.maxWidth : constraints.maxWidth / 2;
        var action = notice.action;
        var secondary = notice.secondary;
        if (lead + buttons([action, secondary]) > room) secondary = null;
        if (lead + buttons([action]) > room) action = null;
        return Semantics(
          liveRegion: true,
          container: true,
          child: Row(
            key: Key('notice_bar_${notice.id}'),
            mainAxisSize: MainAxisSize.min,
            children: [
              if (this.lead case final lead?) ...[
                lead,
                SizedBox(width: spacing.lg),
              ],
              Flexible(
                child: NoticeSentence(
                  key: const Key('notice_bar_text'),
                  // The band's rule (part 3): one line at its size, else
                  // two at 24 px; the body goes before anything is cut.
                  wraps: band,
                  maxLines: band ? 2 : null,
                  wrappedFontSize: band ? 24 : null,
                  title: title,
                  titleStyle: titleStyle,
                  body: body,
                  shortBody: notice.shortBody?.call(l10n),
                  bodyStyle: bodyStyle,
                  bodyMinWidth: notice.brief && body != null
                      ? noticeValueSlotWidth(context, bodyStyle)
                      : null,
                  source: trackName,
                  sourceStyle: theme.barTitle.copyWith(
                    color: surface.textSecondary,
                  ),
                ),
              ),
              if (secondary != null && !secondary.closes) ...[
                SizedBox(width: spacing.xl),
                _ActionButton(
                  action: secondary,
                  tone: notice.tone,
                  quiet: true,
                ),
              ],
              if (action != null) ...[
                SizedBox(
                  width: secondary == null || secondary.closes
                      ? spacing.xl
                      : spacing.sm,
                ),
                _ActionButton(action: action, tone: notice.tone),
              ],
              if (secondary != null && secondary.closes) ...[
                SizedBox(width: spacing.sm),
                _ActionButton(
                  action: secondary,
                  tone: notice.tone,
                  quiet: true,
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  /// The lead's width: the must-act dot, or an icon at the title's size.
  double _leadWidth(NoticeTheme theme) =>
      notice.tone == NoticeTone.critical && notice.icon == null
      ? theme.dotSize
      : theme.barIconSize;
}

/// The notice's icon at the title's size.
class _Icon extends StatelessWidget {
  const new({required this.notice, required this.color});

  final Notice notice;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Icon(
      noticeIcon(notice),
      key: const Key('notice_bar_icon'),
      size: context.noticeTheme.barIconSize,
      color: color,
    );
  }
}

/// The message's one action, the height of the bar's own controls.
class _ActionButton extends StatelessWidget {
  const new({required this.action, required this.tone, this.quiet = false});

  final NoticeAction action;
  final NoticeTone tone;

  /// A way to put the message off: the label alone, in the secondary text
  /// colour, or a close cross, so the fix stays the one button that stands
  /// out.
  final bool quiet;

  /// How wide [action]'s button is drawn under [context]'s theme.
  static double widthOf(BuildContext context, NoticeAction action) {
    final spacing = context.spacing;
    final theme = context.noticeTheme;
    if (action.closes) return theme.barActionHeight;
    final label = noticeTextWidth(
      context,
      action.label(context.l10n),
      theme.barAction,
    );
    final icon = action.icon == null
        ? 0.0
        : theme.barAction.fontSize! + spacing.sm;
    return 2 * spacing.xl + icon + label + 2;
  }

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final spacing = context.spacing;
    final theme = context.noticeTheme;
    final colors = NoticePalette.of(surface, tone);
    final label = action.label(context.l10n);
    final icon = action.icon;
    final labelColor = quiet ? surface.textSecondary : surface.textPrimary;
    return FocusableTapTarget(
      key: switch (action.id) {
        final id? => Key(id),
        null => null,
      },
      semanticLabel: label,
      borderRadius: theme.barActionRadius,
      onTap: action.onPressed,
      child: Container(
        height: theme.barActionHeight,
        width: action.closes ? theme.barActionHeight : null,
        padding: action.closes
            ? null
            : EdgeInsets.symmetric(horizontal: spacing.xl),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(theme.barActionRadius),
          border: quiet ? null : Border.all(color: colors.actionLine),
        ),
        child: action.closes
            ? StageGlyphView(
                glyph: StageGlyph.close,
                color: labelColor,
                size: theme.barIconSize,
              )
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(
                      noticeIconData(icon),
                      size: theme.barAction.fontSize,
                      color: labelColor,
                    ),
                    SizedBox(width: spacing.sm),
                  ],
                  AppText(
                    label,
                    maxLines: 1,
                    style: theme.barAction.copyWith(color: labelColor),
                  ),
                ],
              ),
      ),
    );
  }
}

/// The time-left line: as wide as the message when it appears, shrinking to
/// its centre at a steady rate until the message goes. A brief confirmation
/// is [NoticeTheme.confirmationLineWidth] wide instead, and holds that width
/// until its value has settled.
class _TimeLeft extends StatelessWidget {
  const new({required this.shown, required this.color, super.key});

  final ShownNotice shown;
  final Color color;

  @override
  Widget build(BuildContext context) => NoticeCountdown(
    shown: shown,
    builder: (context, left) => Center(
      child: FractionallySizedBox(
        key: const Key('notice_bar_time_left'),
        widthFactor: left,
        heightFactor: 1,
        child: ColoredBox(color: color),
      ),
    ),
  );
}

bool _disabled(BuildContext context) =>
    MediaQuery.maybeDisableAnimationsOf(context) ?? false;
