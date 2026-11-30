import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:test/test.dart';

class _Client implements ConsoleFactsClient {
  new({this.supported = true});

  final bool supported;
  int? deletedDays;

  @override
  bool get isSupported => supported;

  @override
  Future<StorageUsage> storage() async => const StorageUsage(
    sessionBytes: 2,
    captureBytes: 3,
    pluginBytes: 1,
    systemBytes: 4,
    freeBytes: 5,
  );

  @override
  Future<ConsoleFacts> facts() async =>
      const ConsoleFacts(serial: 'VMP-16-0042', name: 'VAMP 16');

  @override
  Future<int> deleteCapturesOlderThan(int days) async {
    deletedDays = days;
    return 2;
  }

  @override
  Future<int> retiredBluetoothPairings() async => 0;
}

void main() {
  test('reads and the delete go to the client', () async {
    final client = _Client();
    final repository = ConsoleFactsRepository(client: client);

    expect(repository.isSupported, isTrue);
    expect((await repository.storage()).captureBytes, 3);
    expect((await repository.facts()).serial, 'VMP-16-0042');
    expect(await repository.deleteCapturesOlderThan(30), 2);
    expect(client.deletedDays, 30);
  });

  test('an unsupported client says so', () {
    final repository = ConsoleFactsRepository(
      client: _Client(supported: false),
    );
    expect(repository.isSupported, isFalse);
  });
}
