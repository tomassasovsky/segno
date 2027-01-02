import 'package:companion_protocol/companion_protocol.dart';
import 'package:test/test.dart';

Matcher _wrong(String what) => throwsA(
  isA<CompanionFormatException>().having((e) => e.what, 'what', what),
);

void main() {
  group(CompanionCodec, () {
    test('refuses what is not a JSON object', () {
      expect(() => CompanionCodec.decodeClient('{"t":'), _wrong('JSON'));
      expect(() => CompanionCodec.decodeClient('[1]'), _wrong('JSON'));
      expect(() => CompanionCodec.decodeServer(''), _wrong('JSON'));
    });

    test('refuses a frame over its limit', () {
      final long = '{"t":"clock","t1":1}'.padRight(kMaxClientFrameBytes + 1);
      expect(() => CompanionCodec.decodeClient(long), _wrong('length'));
      expect(
        CompanionCodec.decodeClient(long.substring(0, kMaxClientFrameBytes)),
        const ClockAsk(1),
      );
      expect(
        () => CompanionCodec.decodeServer(
          '{"t":"news"}'.padRight(kMaxServerFrameBytes + 1),
        ),
        _wrong('length'),
      );
    });

    test('names the field that is missing or of the wrong type', () {
      expect(() => CompanionCodec.decodeClient('{"t":"clock"}'), _wrong('t1'));
      expect(
        () => CompanionCodec.decodeClient('{"t":"clock","t1":1.5}'),
        _wrong('t1'),
      );
      expect(
        () => CompanionCodec.decodeClient('{"t":"watch","page":"pong"}'),
        _wrong('page'),
      );
    });

    test('refuses a number that no double holds', () {
      expect(
        () => CompanionCodec.decodeClient(
          '{"t":"do","id":1,"rev":1,"at":1,"kind":"tempo","bpm":1e999}',
        ),
        _wrong('bpm'),
      );
    });

    test('reads a whole number where a double is wanted', () {
      final message = CompanionCodec.decodeClient(
        '{"t":"do","id":1,"rev":1,"at":1,"kind":"tempo","bpm":90}',
      );
      expect(
        message,
        isA<Do>().having((e) => e.command, 'command', const SetTempo(90)),
      );
    });

    test('refuses an unknown message of the app', () {
      expect(() => CompanionCodec.decodeClient('{"t":"news"}'), _wrong('t'));
    });

    test('reads an unknown message of the console as null', () {
      expect(CompanionCodec.decodeServer('{"t":"news","x":1}'), isNull);
    });

    test('ignores fields it does not know', () {
      expect(
        CompanionCodec.decodeServer('{"t":"clock","t1":1,"t2":2,"t3":3,"x":4}'),
        const ClockReply(t1: 1, t2: 2, t3: 3),
      );
    });

    test('never says what a broken body held', () {
      const secret = '123456';
      for (final body in ['{"message":"$secret"', '{"message":["$secret"]}']) {
        expect(
          () => PairStartAsk.fromJson(CompanionCodec.decodeBody(body)),
          throwsA(
            isA<CompanionFormatException>().having(
              (e) => '$e',
              'text',
              isNot(contains(secret)),
            ),
          ),
        );
      }
    });
  });
}
