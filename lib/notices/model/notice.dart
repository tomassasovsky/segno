import 'package:meta/meta.dart';

/// How much a notice matters (#1562).
///
/// - [neutral]: everything else: an explanation, an offer to undo.
/// - [success]: a confirmation of what the player just did.
/// - [warning]: it works, but not as expected, or a press did nothing.
/// - [critical]: sound stopped, nothing is heard, or material is lost. Only
///   a must-act message is critical; a message that goes by itself never is.
enum NoticeTone { neutral, success, warning, critical }

/// The icon a notice or its action names, which the notice views draw.
enum NoticeIcon {
  bluetoothOff,
  check,
  download,
  hourglass,
  info,
  layers,
  pedal,
  plugZap,
  undo,
  usb,
}

/// A notice's words, resolved where it is drawn so it follows the locale.
///
/// [L] is the app's localizations, which the notice views pass in. The model
/// and the notice centre never read the words, so they do not name the
/// localizations type: `notice_types.dart` binds it for the app.
typedef NoticeTextOf<L> = String Function(L l10n);

/// A notice's one action: the fix for a must-act message, or a shortcut
/// (Undo) on one that goes by itself. Never the only way to do it.
@immutable
class NoticeActionOf<L> {
  /// Creates a [NoticeActionOf].
  const new({
    required this.label,
    required this.onPressed,
    this.icon,
    this.id,
    this.filled = false,
    this.closes = false,
  });

  /// The button's label.
  final NoticeTextOf<L> label;

  /// What the button does.
  final void Function() onPressed;

  /// An icon before the label.
  final NoticeIcon? icon;

  /// The button's widget key, for tests and the encoder.
  final String? id;

  /// Whether the button is the white one, for a task the message invites
  /// (`ExternalPlugged`'s Set up).
  final bool filled;

  /// Whether the button only takes the message away: drawn as a close cross
  /// at the message's end, with [label] read out.
  final bool closes;
}

/// One target a brief confirmation changed, and its value (SEG-230).
///
/// A target on a track ([channel]) shows its value on that track's column,
/// under [short]; the band says every other one, [label] then [value].
@immutable
class NoticeDetailRowOf<L> {
  /// Creates a [NoticeDetailRowOf].
  const new({
    required this.label,
    required this.value,
    this.channel,
    this.short,
  });

  /// The changed target, with the place it belongs to.
  final NoticeTextOf<L> label;

  /// The result for that target.
  final NoticeTextOf<L> value;

  /// The track the target belongs to, when it is a track's.
  final int? channel;

  /// The target without its track's name, as its column says it: `Level`.
  final NoticeTextOf<L>? short;
}

/// One message: what the top bar, a track's card or the readout says.
///
/// [id] names the cause. One cause shows one notice: a message with the id of
/// a standing must-act message is dropped, and raising a must-act message
/// takes the place of a passing one with its id.
@immutable
class NoticeOf<L> {
  /// Creates a [NoticeOf].
  const new({
    required this.id,
    required this.title,
    this.tone = NoticeTone.neutral,
    this.body,
    this.shortBody,
    this.overline,
    this.icon,
    this.action,
    this.secondary,
    this.explains = false,
    this.detailed = false,
    this.brief = false,
    this.detailRows,
    this.progress,
  });

  /// The cause.
  final String id;

  /// How much it matters.
  final NoticeTone tone;

  /// The message.
  final NoticeTextOf<L> title;

  /// A second part: the consequence or what to do.
  final NoticeTextOf<L>? body;

  /// What a bar says in place of [body] where that does not fit on one line.
  final NoticeTextOf<L>? shortBody;

  /// A track's message: the short cause over it.
  final NoticeTextOf<L>? overline;

  /// An icon in place of the tone's own.
  final NoticeIcon? icon;

  /// The one action.
  final NoticeActionOf<L>? action;

  /// A must-act message's way to put it off ("Not now"), beside [action].
  /// Only where the condition can wait (#1352's power-cycle prompt, the
  /// effects held off).
  final NoticeActionOf<L>? secondary;

  /// A one-time explanation, which stays the longest.
  final bool explains;

  /// A message whose [body] is detail to read in full, however long: it
  /// stays as long as an explanation (#1562).
  final bool detailed;

  /// A confirmation of a control's press or move (SEG-116): read at a
  /// glance, mid-song, and said again with each move.
  final bool brief;

  /// A brief confirmation's targets and their values: each track's on its
  /// column, the rest in the band after [title].
  final List<NoticeDetailRowOf<L>>? detailRows;

  /// How far the work it says has gone, from 0 to 1: the band's line fills
  /// to it instead of counting time (SEG-230, a backup to USB).
  final double? progress;

  /// How long a brief confirmation waits, after its last change, before its
  /// countdown starts. Every other message starts at once.
  ///
  /// A moving expression pedal refreshes the same notice many times a
  /// second. The bar stays full through those refreshes and for this long
  /// after the last one, then shrinks once.
  Duration get settle =>
      brief ? const Duration(milliseconds: 500) : Duration.zero;

  /// How long the countdown runs once it has started: four seconds, six for
  /// a warning, eight with an action, ten for a one-time explanation or a
  /// detailed message. A brief confirmation runs for four seconds too,
  /// after [settle].
  Duration get duration {
    if (explains || detailed) return const Duration(seconds: 10);
    if (brief) return const Duration(seconds: 4);
    if (action != null) return const Duration(seconds: 8);
    if (tone == NoticeTone.warning) return const Duration(seconds: 6);
    return const Duration(seconds: 4);
  }

  /// How long the message stays up: [settle], then [duration].
  Duration get onScreen => settle + duration;

  /// How long the time line stays full before it shrinks: [settle] for a
  /// brief confirmation; for the rest, until the message has faded in, so
  /// the line is first seen as wide as the message (SEG-281). The message
  /// stays up no longer for it.
  Duration get lineHold => brief ? settle : const Duration(milliseconds: 200);

  /// How long the time line takes to shrink, after [lineHold].
  Duration get lineRun => onScreen - lineHold;
}
