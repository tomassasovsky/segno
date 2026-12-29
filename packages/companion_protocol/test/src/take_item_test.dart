import 'package:companion_protocol/companion_protocol.dart';
import 'package:test/test.dart';

TakeItem _take({String id = 'take-7', DateTime? at}) => TakeItem(
  id: id,
  name: 'Friday',
  at: at,
  seconds: 1,
  stems: StemsStatus.none,
  bytes: 1,
);

void main() {
  group(TakeItem, () {
    test('says a local time in UTC, for a device in another zone', () {
      final at = DateTime(2026, 12, 25, 21, 30);

      final json = _take(at: at).toJson();

      expect(json['at'], endsWith('Z'));
      expect(TakeItem.fromJson(json).at, at.toUtc());
    });

    test('has an id that can name a folder', () {
      for (final id in ['9f8e7d6c5b4a39281706f5e4d3c2b1a0', 'take_7-A']) {
        expect(TakeItem.fromJson(_take(id: id).toJson()).id, id);
      }
      for (final id in ['', '..', 'x/../../other', r'a\b', 'a\n', 'a' * 65]) {
        expect(
          () => TakeItem.fromJson(_take(id: id).toJson()),
          throwsA(
            isA<CompanionFormatException>().having((e) => e.what, 'what', 'id'),
          ),
          reason: id,
        );
      }
    });
  });
}
