import 'package:companion_server_client/src/byte_range.dart';
import 'package:test/test.dart';

void main() {
  group('parseRange', () {
    test('reads the three ways to name one range', () {
      expect(parseRange('bytes=0-9', total: 100), (start: 0, end: 10));
      expect(parseRange('bytes=90-', total: 100), (start: 90, end: 100));
      expect(parseRange('bytes=-10', total: 100), (start: 90, end: 100));
    });

    test('stops at the end of the file', () {
      expect(parseRange('bytes=90-999', total: 100), (start: 90, end: 100));
      expect(parseRange('bytes=-999', total: 100), (start: 0, end: 100));
    });

    test('has nothing to send of a range past the end', () {
      for (final header in ['bytes=100-', 'bytes=100-200', 'bytes=-0']) {
        final range = parseRange(header, total: 100)!;
        expect(range.start, greaterThanOrEqualTo(range.end), reason: header);
      }
      final ofNothing = parseRange('bytes=0-', total: 0)!;
      expect(ofNothing.start, greaterThanOrEqualTo(ofNothing.end));
    });

    test('takes the whole file for everything else', () {
      for (final header in [
        null,
        '',
        'bytes=',
        'bytes=-',
        'bytes=9-3',
        'bytes=0-1,5-6',
        'bytes=a-b',
        'lines=0-9',
        'bytes=99999999999999999999-',
      ]) {
        expect(parseRange(header, total: 100), isNull, reason: '$header');
      }
    });
  });
}
