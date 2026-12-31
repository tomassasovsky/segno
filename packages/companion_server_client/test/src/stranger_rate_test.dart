import 'package:companion_server_client/src/stranger_rate.dart';
import 'package:test/test.dart';

void main() {
  group(StrangerRate, () {
    late Duration now;
    late StrangerRate requests;

    setUp(() {
      now = Duration.zero;
      requests = StrangerRate(() => now, perAddress: 20, inAll: 60);
    });

    int answered(String address, {int asked = 1000}) =>
        [for (var i = 0; i < asked; i++) requests.allows(address)]
            .where((it) => it)
            .length;

    test('allows an address its number a second, and others all the same', () {
      expect(answered('10.0.0.9'), 20);
      expect(requests.allows('10.0.0.2'), isTrue);

      now = const Duration(seconds: 1);
      expect(answered('10.0.0.9'), 20);
    });

    test('allows all addresses together only so many a second', () {
      final all = [
        for (var host = 0; host < 100; host++) answered('10.0.0.$host'),
      ].reduce((a, b) => a + b);

      expect(all, 60);
    });
  });
}
