import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/view/take_text.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

void main() {
  group('the words of a take', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final es = lookupAppLocalizations(const Locale('es'));

    setUpAll(initializeDateFormatting);

    test('a place has minutes, and hours only in a long take', () {
      expect(timeText(Duration.zero), '0:00');
      expect(timeText(const Duration(minutes: 2, seconds: 10)), '2:10');
      expect(
        timeText(const Duration(hours: 1, minutes: 2, seconds: 9)),
        '1:02:09',
      );
    });

    test('a length is as exact as people say it', () {
      expect(lengthText(en, const Duration(seconds: 21)), '21 s');
      expect(
        lengthText(en, const Duration(minutes: 13, seconds: 40)),
        '14 min',
      );
      expect(
        lengthText(en, const Duration(minutes: 59, seconds: 40)),
        '1 h 0 min',
      );
      expect(lengthText(en, const Duration(minutes: 64)), '1 h 4 min');
    });

    test('a day is as near as it is', () {
      final now = DateTime(2026, 12, 26, 0, 30);
      String day(DateTime at, [AppLocalizations? l10n]) =>
          dayText(l10n ?? en, at, now: now);
      expect(day(DateTime(2026, 12, 26)), 'Today');
      expect(day(DateTime(2026, 12, 25, 23, 59)), 'Yesterday');
      expect(day(DateTime(2026, 12, 22, 20)), 'Tuesday');
      expect(day(DateTime(2026, 12, 22, 20), es), 'Martes');
      expect(day(DateTime(2026, 12, 12)), 'December 12');
      expect(day(DateTime(2026, 12, 12), es), '12 de diciembre');
      expect(day(DateTime(2025, 12, 12)), 'December 12, 2025');
      // A clock that is behind the console's.
      expect(day(DateTime(2026, 12, 27)), 'December 27');
    });

    test('a size is in MB, and from 1000 on in GB', () {
      expect(sizeText(en, 300000), '1 MB');
      expect(sizeText(en, 92000000), '92 MB');
      expect(sizeText(en, 1400000000), '1.4 GB');
      expect(sizeText(es, 1400000000), '1,4 GB');
    });
  });
}
