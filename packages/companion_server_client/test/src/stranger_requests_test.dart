import 'package:companion_server_client/src/stranger_requests.dart';
import 'package:test/test.dart';

void main() {
  group(StrangerRequests, () {
    late Duration now;
    late StrangerRequests requests;

    setUp(() {
      now = Duration.zero;
      requests = StrangerRequests(() => now);
    });

    int answered(String address, {int asked = 1000}) =>
        [for (var i = 0; i < asked; i++) requests.mayAnswer(address)]
            .where((it) => it)
            .length;

    test('answers $kMaxStrangerRequestsPerAddress a second to an address, '
        'and others all the same', () {
      expect(answered('10.0.0.9'), kMaxStrangerRequestsPerAddress);
      expect(requests.mayAnswer('10.0.0.2'), isTrue);

      now = const Duration(seconds: 1);
      expect(answered('10.0.0.9'), kMaxStrangerRequestsPerAddress);
    });

    test('answers $kMaxStrangerRequests a second in all', () {
      final all = [
        for (var host = 0; host < 100; host++) answered('10.0.0.$host'),
      ].reduce((a, b) => a + b);

      expect(all, kMaxStrangerRequests);
    });
  });
}
