import 'package:discovery_client/discovery_client.dart';
import 'package:discovery_client/testing.dart';
import 'package:flutter_test/flutter_test.dart';

const _segno = FoundConsole(name: 'segno', host: '10.0.0.5', port: 7346);

void main() {
  group(BonsoirDiscoveryClient, () {
    test('finds no console for now', () {
      expect(BonsoirDiscoveryClient().find(), emits(isEmpty));
    });
  });

  group(FakeDiscoveryClient, () {
    test(
      'says who is there, and each change, while somebody listens',
      () async {
        final network = FakeDiscoveryClient()..there = const [_segno];
        final heard = <List<FoundConsole>>[];

        final search = network.find().listen(heard.add);
        expect(network.searching, isTrue);
        await pumpEventQueue();
        network.there = const [];
        await pumpEventQueue();
        await search.cancel();
        network.there = const [_segno];
        await pumpEventQueue();

        expect(heard, [
          [_segno],
          <FoundConsole>[],
        ]);
        expect(network.searching, isFalse);
        expect(network.there, [
          FoundConsole(name: _segno.name, host: _segno.host, port: _segno.port),
        ]);
      },
    );
  });
}
