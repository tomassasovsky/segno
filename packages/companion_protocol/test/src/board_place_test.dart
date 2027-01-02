import 'package:companion_protocol/companion_protocol.dart';
import 'package:test/test.dart';

void main() {
  group(BoardPlace, () {
    test('is written as the messages carry it', () {
      expect(const BoardPlace.track(0).text, 'track:0');
      expect(const BoardPlace.input(32).text, 'input:32');
      expect(const BoardPlace.loop(3, 1).text, 'loop:3:1');
      expect(const BoardPlace.allTracks().text, 'allTracks');
      expect(const BoardPlace.output(1).text, 'output:1');
    });

    test('is read back', () {
      for (final place in const [
        BoardPlace.track(7),
        BoardPlace.input(0),
        BoardPlace.loop(3, 1),
        BoardPlace.allTracks(),
        BoardPlace.output(0),
      ]) {
        expect(BoardPlace.tryParse(place.text), place);
      }
    });

    test('is null for any other text', () {
      for (final text in [
        '', 'track', 'track:', 'track:x', 'track:-1', 'track:01', //
        'track:1:2', 'loop:1', 'loop:1:', 'output', //
        'output:1:2', 'allTracks:0', 'mix:0',
      ]) {
        expect(BoardPlace.tryParse(text), isNull, reason: text);
      }
    });
  });

  group(StateKeys, () {
    test('tell which track and input a key is about', () {
      expect(StateKeys.channelOf(StateKeys.track(3)), 3);
      expect(StateKeys.inputOf(StateKeys.input(32)), 32);
      expect(StateKeys.outputOf(StateKeys.output(1)), 1);
    });

    test('tell nothing for any other key', () {
      expect(StateKeys.channelOf(StateKeys.input(3)), isNull);
      expect(StateKeys.inputOf(StateKeys.track(3)), isNull);
      expect(StateKeys.outputOf(StateKeys.input(3)), isNull);
      expect(StateKeys.channelOf('track/x'), isNull);
    });
  });
}
