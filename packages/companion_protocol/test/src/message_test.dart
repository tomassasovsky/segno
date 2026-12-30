import 'dart:convert';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:test/test.dart';

void main() {
  group(ClientHello, () {
    test('asks for English in place of a language the console lacks', () {
      const german = ClientHello(app: '1.0.0', language: 'de');
      expect(
        CompanionCodec.decodeClient(CompanionCodec.encode(german)),
        const ClientHello(app: '1.0.0', language: 'en'),
      );
    });

    test('of another version is read, so that it can be answered', () {
      expect(
        CompanionCodec.decodeClient(
          '{"t":"hello","protocol":9,"app":"9.0.0","language":"en"}',
        ),
        const ClientHello(protocol: 9, app: '9.0.0', language: 'en'),
      );
    });
  });

  group(Do, () {
    test('holds an unknown command, so that it can be answered', () {
      expect(
        CompanionCodec.decodeClient(
          '{"t":"do","id":4,"rev":1,"at":9,"kind":"dance","ch":1}',
        ),
        const Do(id: 4, revision: 1, at: 9, command: UnknownCommand('dance')),
      );
    });

    test('with a known command that lacks a field is refused', () {
      expect(
        () => CompanionCodec.decodeClient(
          '{"t":"do","id":4,"rev":1,"at":9,"kind":"trackLevel","ch":1}',
        ),
        throwsA(isA<CompanionFormatException>()),
      );
    });
  });

  group(Snapshot, () {
    test('leaves out the keys this side does not know', () {
      expect(
        CompanionCodec.decodeServer(
          '{"t":"snapshot","rev":1,"state":{"lights":{"a":1},"track/x":{}, '
          '"takes":{"items":[]}}}',
        ),
        const Snapshot(revision: 1, state: {StateKeys.takes: TakesInfo([])}),
      );
    });

    test('has a value for every key', () {
      expect(
        () => CompanionCodec.decodeServer(
          '{"t":"snapshot","rev":1,"state":{"takes":null}}',
        ),
        throwsA(isA<CompanionFormatException>()),
      );
    });
  });

  group(Wave, () {
    String frame(String peaks) => '{"t":"wave","ch":0,"peaks":"$peaks"}';

    test('may be empty', () {
      expect(
        CompanionCodec.decodeServer(frame('')),
        Wave(channel: 0, peaks: Uint8List(0)),
      );
    });

    test('refuses what is not base64', () {
      expect(
        () => CompanionCodec.decodeServer(frame('*')),
        throwsA(isA<CompanionFormatException>()),
      );
    });

    test('refuses more than $kPeakCount peaks', () {
      expect(
        CompanionCodec.decodeServer(frame(base64Encode(Uint8List(kPeakCount)))),
        isA<Wave>(),
      );
      expect(
        () => CompanionCodec.decodeServer(
          frame(base64Encode(Uint8List(kPeakCount + 1))),
        ),
        throwsA(isA<CompanionFormatException>()),
      );
    });
  });

  group(TakeItem, () {
    test('refuses a date that is none', () {
      for (final at in ['yesterday', '+275760-09-14T00:00:00Z']) {
        expect(
          () => TakeItem.fromJson({
            'id': 'a',
            'name': 'a',
            'at': at,
            'seconds': 1,
            'stems': 'none',
            'bytes': 1,
          }),
          throwsA(isA<CompanionFormatException>()),
        );
      }
    });
  });

  group(KnobValue, () {
    test('is a pair and nothing else', () {
      expect(
        () => KnobValue.fromJson(const [0.5]),
        throwsA(isA<CompanionFormatException>()),
      );
    });
  });
}
