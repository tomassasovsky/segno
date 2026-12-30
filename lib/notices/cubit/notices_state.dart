part of 'notices_cubit.dart';

/// A notice as it is on screen: the [notice] and the [serial] of the show,
/// which is new each time it is shown, so a repeat restarts its time.
class ShownNoticeOf<L> extends Equatable {
  /// Creates a [ShownNoticeOf].
  const new({required this.notice, required this.serial, required this.age});

  /// What it says.
  final NoticeOf<L> notice;

  /// Which show this is: higher is newer.
  final int serial;

  /// Running since it went up, so a bar built while it is up shows the time
  /// it has left rather than starting it again. A stopwatch, not two
  /// readings of the wall clock, which the console steps when it first
  /// reaches a time server.
  final Stopwatch age;

  /// The share of its time line still to go, from 1 to 0: 1 until
  /// [NoticeOf.lineHold] has passed.
  double get left {
    final elapsed = age.elapsedMicroseconds - notice.lineHold.inMicroseconds;
    if (elapsed <= 0) return 1;
    final total = notice.lineRun.inMicroseconds;
    return (1 - elapsed / total).clamp(0.0, 1.0);
  }

  /// The same show saying [next]: its place and its time kept.
  ShownNoticeOf<L> renewed(NoticeOf<L> next) =>
      ShownNoticeOf<L>(notice: next, serial: serial, age: age);

  @override
  List<Object?> get props => [serial, notice];
}

/// Everything the notice surfaces draw (#1562).
class NoticesStateOf<L> extends Equatable {
  /// Creates a [NoticesStateOf].
  const new({
    this.message,
    this.banners = const [],
    this.tracks = const {},
    this.held = false,
  });

  /// The top bar's passing message, in place of the session name.
  final ShownNoticeOf<L>? message;

  /// The must-act messages that stand, oldest first.
  final List<ShownNoticeOf<L>> banners;

  /// Each track's passing message, by channel.
  final Map<int, ShownNoticeOf<L>> tracks;

  /// Whether the Power screen is up: nothing is shown while it is, and the
  /// must-act messages come back after it.
  final bool held;

  /// The must-act message the top bar shows: critical before warning before
  /// the rest, then the newest. Null while [held].
  ShownNoticeOf<L>? get banner => bannerExcept(const {});

  /// [banner] with the messages [ids] left out, for a bar whose screen
  /// already says them.
  ShownNoticeOf<L>? bannerExcept(Set<String> ids) {
    if (held) return null;
    ShownNoticeOf<L>? best;
    for (final next in banners) {
      if (ids.contains(next.notice.id)) continue;
      if (best == null || _outranks(next, best)) best = next;
    }
    return best;
  }

  /// [channel]'s passing message, null while [held].
  ShownNoticeOf<L>? trackMessage(int channel) => held ? null : tracks[channel];

  /// The passing message a top bar says: its own [message] or a track's,
  /// whichever is newer, with the track's channel when it is a track's.
  ///
  /// A track whose card is on the bar's screen ([onCard]) says its message
  /// on the card, so the bar leaves it out; with no [onCard] the screen has
  /// no track cards and the bar says every track's. A [message] whose id is in
  /// [leaves] is left out too: the bar's screen already says it. Null while
  /// [held].
  ({int? channel, ShownNoticeOf<L> shown})? passing({
    bool Function(int channel)? onCard,
    Set<String> leaves = const {},
  }) {
    if (held) return null;
    ({int? channel, ShownNoticeOf<L> shown})? newest = switch (message) {
      final message? when !leaves.contains(message.notice.id) => (
        channel: null,
        shown: message,
      ),
      _ => null,
    };
    for (final MapEntry(key: channel, value: shown) in tracks.entries) {
      if (onCard?.call(channel) ?? false) continue;
      if (newest == null || shown.serial > newest.shown.serial) {
        newest = (channel: channel, shown: shown);
      }
    }
    return newest;
  }

  /// Critical first, then warning, then every other tone alike; the newest
  /// within a rank.
  static (int, int) _rank(ShownNoticeOf<Object?> shown) => (
    switch (shown.notice.tone) {
      NoticeTone.critical => 2,
      NoticeTone.warning => 1,
      NoticeTone.neutral || NoticeTone.success => 0,
    },
    shown.serial,
  );

  static bool _outranks(ShownNoticeOf<Object?> a, ShownNoticeOf<Object?> b) {
    final (rankA, serialA) = _rank(a);
    final (rankB, serialB) = _rank(b);
    return rankA != rankB ? rankA > rankB : serialA > serialB;
  }

  NoticesStateOf<L> _copyWith({
    ShownNoticeOf<L>? Function()? message,
    List<ShownNoticeOf<L>>? banners,
    Map<int, ShownNoticeOf<L>>? tracks,
    bool? held,
  }) => NoticesStateOf(
    message: message == null ? this.message : message(),
    banners: banners ?? this.banners,
    tracks: tracks ?? this.tracks,
    held: held ?? this.held,
  );

  @override
  List<Object?> get props => [message, banners, tracks, held];
}
