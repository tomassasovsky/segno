import 'package:companion_protocol/companion_protocol.dart';
import 'package:test/test.dart';

import '../helpers/examples.dart';

void main() {
  group(PairAsk, () {
    PairAsk ask(int length) => PairAsk(
      code: '042917',
      deviceName: 'x' * length,
      installId: 'install-1',
    );

    test('takes a name of $kMaxDeviceNameLength characters and no more', () {
      final longest = ask(kMaxDeviceNameLength);
      expect(PairAsk.fromJson(longest.toJson()), longest);
      expect(
        () => PairAsk.fromJson(ask(kMaxDeviceNameLength + 1).toJson()),
        throwsA(isA<CompanionFormatException>()),
      );
    });

    test('keeps its code out of its text', () {
      expect('${bodyExamples['http_pair_ask']}', isNot(contains('042917')));
    });
  });

  group(PairAccepted, () {
    test('keeps its token out of its text', () {
      expect(
        '${bodyExamples['http_pair_accepted']}',
        isNot(contains('not-a-real-token')),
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
