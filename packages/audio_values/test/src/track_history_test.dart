import 'package:audio_values/audio_values.dart';
import 'package:test/test.dart';

void main() {
  group(HistoryEntry, () {
    test('compares by value and prints its fields', () {
      const entry = HistoryEntry(HistoryKind.length, start: 12);
      const same = HistoryEntry(HistoryKind.length, start: 12);
      expect(entry, same);
      expect(entry.hashCode, same.hashCode);
      expect(entry, isNot(const HistoryEntry(HistoryKind.length)));
      expect(
        const HistoryEntry(HistoryKind.peel, skipped: 1),
        isNot(const HistoryEntry(HistoryKind.peel)),
      );
      expect(
        const HistoryEntry(HistoryKind.peel, skipped: 1),
        isNot(const HistoryEntry(HistoryKind.layer, skipped: 1)),
      );
      expect(entry.toString(), 'HistoryEntry(length, skipped: 0, start: 12)');
    });
  });

  group(TrackHistory, () {
    const history = TrackHistory([
      HistoryEntry(HistoryKind.layer),
      HistoryEntry(HistoryKind.layer),
      HistoryEntry(HistoryKind.peel),
      HistoryEntry(HistoryKind.layer),
    ], undoCount: 2);

    test('none holds only the live image', () {
      expect(TrackHistory.none.entries, isEmpty);
      expect(TrackHistory.none.undoCount, 0);
      expect(TrackHistory.none.redoCount, 0);
      expect(TrackHistory.none.imageCount, 1);
    });

    test('splits its entries at the undo count', () {
      expect(history.undoCount, 2);
      expect(history.redoCount, 2);
    });

    test('a redo-side Peel marker holds no image', () {
      expect(history.imageCount, 4);
    });

    test('compares by value', () {
      const same = TrackHistory([
        HistoryEntry(HistoryKind.layer),
        HistoryEntry(HistoryKind.layer),
        HistoryEntry(HistoryKind.peel),
        HistoryEntry(HistoryKind.layer),
      ], undoCount: 2);
      expect(history, same);
      expect(history.hashCode, same.hashCode);
      expect(history, isNot(TrackHistory(history.entries, undoCount: 1)));
      expect(history, isNot(TrackHistory.none));
      expect(
        const TrackHistory([HistoryEntry(HistoryKind.layer)], undoCount: 1),
        isNot(
          const TrackHistory([HistoryEntry(HistoryKind.clear)], undoCount: 1),
        ),
      );
      expect(TrackHistory.none.toString(), 'TrackHistory([], undoCount: 0)');
    });

    test('caps a lane at 256 images', () {
      expect(TrackHistory.maxImages, 256);
    });
  });
}
