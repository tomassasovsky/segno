import 'package:meta/meta.dart';

/// What one entry of a track's audio history represents.
enum HistoryKind {
  /// A retired overdub pass: the image from before the pass.
  layer(0),

  /// A Clear restore point. Captured only as the deepest Redo entry, where
  /// Redo re-clears the track.
  clear(1),

  /// A Peel. On the Undo side it holds the image the Peel removed; on the
  /// Redo side it is a marker without an image that re-peels.
  peel(2),

  /// A length edit: the image to put back at its own length, with the
  /// playhead map ([HistoryEntry.start]) applied when it swaps in.
  length(4),

  /// A Bounce: the whole track on the other side of a bounce. It is never
  /// saved, so a Session that carries one is malformed.
  bounce(5);

  /// Creates a kind with its wire [code].
  new(this.code);

  /// The wire value. Explicit so the numbering, not declaration order, is
  /// the wire: `3` stays unallocated.
  final int code;
}

/// One entry of a track's audio history.
@immutable
class HistoryEntry {
  /// Creates a [HistoryEntry].
  const new(this.kind, {this.skipped = 0, this.start = 0});

  /// What the entry represents.
  final HistoryKind kind;

  /// For a [HistoryKind.peel] entry, how many Peel entries sat above the
  /// layer it consumed; zero for every other kind.
  final int skipped;

  /// For a [HistoryKind.length] entry, the playhead map of the swap it makes:
  /// when the image swaps in, the playhead moves from frame `i` of the
  /// outgoing image to frame `(i - start)` modulo the incoming image's
  /// length. Zero for every other kind.
  final int start;

  @override
  bool operator ==(Object other) =>
      other is HistoryEntry &&
      other.kind == kind &&
      other.skipped == skipped &&
      other.start == start;

  @override
  int get hashCode => Object.hash(kind, skipped, start);

  @override
  String toString() =>
      'HistoryEntry(${kind.name}, skipped: $skipped, start: $start)';
}

/// A track's audio history: its [entries] in image-ordinal order (the Undo
/// stack oldest first, then the Redo stack newest-adjacent first) and where
/// they split.
@immutable
class TrackHistory {
  /// Creates a [TrackHistory] whose first [undoCount] [entries] are the Undo
  /// side.
  const new(this.entries, {required this.undoCount});

  /// A track with no history: its live image only.
  static const TrackHistory none = TrackHistory([], undoCount: 0);

  /// The image cap per lane: the live image plus every image-bearing entry.
  static const int maxImages = 256;

  /// The entries, Undo side oldest first, then Redo side newest-adjacent
  /// first.
  final List<HistoryEntry> entries;

  /// Number of leading [entries] on the Undo side. Image ordinal [undoCount]
  /// is the live image.
  final int undoCount;

  /// Number of trailing [entries] on the Redo side.
  int get redoCount => entries.length - undoCount;

  /// How many images the history names: one per Undo entry, the live image,
  /// and one per Redo entry except Peel markers.
  int get imageCount {
    var images = undoCount + 1;
    for (var i = undoCount; i < entries.length; i++) {
      if (entries[i].kind != HistoryKind.peel) images++;
    }
    return images;
  }

  @override
  bool operator ==(Object other) {
    if (other is! TrackHistory ||
        other.undoCount != undoCount ||
        other.entries.length != entries.length) {
      return false;
    }
    for (var i = 0; i < entries.length; i++) {
      if (other.entries[i] != entries[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(undoCount, Object.hashAll(entries));

  @override
  String toString() => 'TrackHistory($entries, undoCount: $undoCount)';
}
