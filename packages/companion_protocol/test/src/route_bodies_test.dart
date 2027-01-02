import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:test/test.dart';

import '../helpers/examples.dart';

void main() {
  group(PairStartAsk, () {
    test('takes no message that is not base64', () {
      expect(
        () => PairStartAsk.fromJson(const {'message': 'no base64'}),
        throwsA(isA<CompanionFormatException>()),
      );
    });
  });

  group(PairFinishAsk, () {
    PairFinishAsk ask(int length) => PairFinishAsk(
      exchangeId: 'exchange-1',
      proof: Uint8List(32),
      deviceName: 'x' * length,
      installId: 'install-1',
    );

    test('takes a name of $kMaxDeviceNameLength characters and no more', () {
      final longest = ask(kMaxDeviceNameLength);
      expect(PairFinishAsk.fromJson(longest.toJson()), longest);
      expect(
        () => PairFinishAsk.fromJson(ask(kMaxDeviceNameLength + 1).toJson()),
        throwsA(isA<CompanionFormatException>()),
      );
    });

    test('keeps its proof out of its text', () {
      expect('${ask(3)}', 'PairFinishAsk(xxx)');
    });
  });

  group(PairFinished, () {
    test('keeps its proof and its token out of its text', () {
      expect(
        '${bodyExamples['http_pair_finished']}',
        'PairFinished(PairAccepted(Segno, device-1))',
      );
    });
  });

  group(PairRefused, () {
    test('is a $RouteRefusal on the wire', () {
      expect(
        RouteRefusal.fromJson(const PairRefused(RouteReason.slowDown).toJson()),
        const RouteRefusal(RouteReason.slowDown),
      );
      expect(
        const PairRefused(RouteReason.slowDown),
        isNot(const PairRefused(RouteReason.wrongCode)),
      );
    });
  });

  group(RouteReason, () {
    test('has the HTTP status the plan gives it', () {
      expect(
        {for (final reason in RouteReason.values) reason.name: reason.status},
        {
          'pairingClosed': 403,
          'wrongCode': 403,
          'slowDown': 429,
          'badMessage': 400,
          'unknownDevice': 401,
          'tooManyDevices': 429,
          'notFound': 404,
          'takeRunning': 503,
          'playing': 503,
        },
      );
    });
  });
}
