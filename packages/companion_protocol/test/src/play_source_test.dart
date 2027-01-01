import 'package:companion_protocol/companion_protocol.dart';
import 'package:test/test.dart';

void main() {
  group(PlaySource, () {
    test('is written as the messages carry it', () {
      expect(const PlaySource.input(32).text, 'input:32');
      expect(const PlaySource.track(0).text, 'track:0');
      expect(const PlaySource.backing().text, 'backing');
      expect(const PlaySource.click().text, 'click');
    });

    test('is read back', () {
      for (final source in const [
        PlaySource.input(0),
        PlaySource.track(7),
        PlaySource.backing(),
        PlaySource.click(),
      ]) {
        expect(PlaySource.tryParse(source.text), source);
      }
    });

    test('is null for any other text', () {
      for (final text in [
        '', 'track', 'track:', 'track:x', 'track:-1', 'track:01', //
        'track:1:2', 'backing:0', 'click:', 'output:0',
      ]) {
        expect(PlaySource.tryParse(text), isNull, reason: text);
      }
    });
  });
}
