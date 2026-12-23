import 'package:console_facts_client/console_facts_client.dart';
import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:test/test.dart';

void main() {
  group('StorageUsage', () {
    test('a known reading is known', () {
      const usage = StorageUsage(
        sessionBytes: 1,
        captureBytes: 2,
        pluginBytes: 3,
        systemBytes: 4,
        freeBytes: 5,
      );
      expect(usage.known, isTrue);
    });

    test('the unknown reading is not known, and its zeroes are not facts', () {
      const usage = StorageUsage.unknown();
      expect(usage.known, isFalse);
      expect(usage.freeBytes, 0);
    });
  });

  group('ConsoleFactsRepository', () {
    test('an unsupported source reports that it is unsupported', () {
      expect(
        const ConsoleFactsRepository(client: UnsupportedConsoleFactsClient())
            .isSupported,
        isFalse,
      );
    });

    test('whether captures can be deleted comes from the source', () {
      expect(
        const ConsoleFactsRepository(client: UnsupportedConsoleFactsClient())
            .canDeleteCaptures,
        isFalse,
      );
      expect(
        ConsoleFactsRepository(client: _FixedClient()).canDeleteCaptures,
        isTrue,
      );
    });

    test('an unknown disk stays unknown', () async {
      final usage = await const ConsoleFactsRepository(
        client: UnsupportedConsoleFactsClient(),
      ).storage();
      expect(usage, const StorageUsage.unknown());
    });

    test('copies a known disk reading into the domain type', () async {
      final usage = await ConsoleFactsRepository(
        client: _FixedClient(
          disk: (
            known: true,
            sessionBytes: 4,
            captureBytes: 9,
            pluginBytes: 1,
            systemBytes: 3,
            freeBytes: 7,
            pluginCount: 2,
          ),
        ),
      ).storage();
      expect(
        usage,
        const StorageUsage(
          sessionBytes: 4,
          captureBytes: 9,
          pluginBytes: 1,
          systemBytes: 3,
          freeBytes: 7,
          pluginCount: 2,
        ),
      );
    });

    test('an empty identity is the unknown console', () async {
      final facts = await const ConsoleFactsRepository(
        client: UnsupportedConsoleFactsClient(),
      ).facts();
      expect(facts, ConsoleFacts.unknown);
    });

    test('copies the flash record with the identity', () async {
      final facts = await ConsoleFactsRepository(
        client: _FixedClient(
          identity: (
            name: 'VAMP 16',
            serial: 'VMP-16-0042',
            systemImage: '1.2.3',
            panels: const ['Segno 15.6'],
            lastFlashed: (firmware: '1.4', protocol: 8),
          ),
        ),
      ).facts();
      expect(
        facts,
        const ConsoleFacts(
          name: 'VAMP 16',
          serial: 'VMP-16-0042',
          systemImage: '1.2.3',
          panels: ['Segno 15.6'],
          lastFlashed: ConsoleBoardFlash(firmware: '1.4', protocol: 8),
        ),
      );
    });

    test(
      'delete asks the source for captures older than the given days',
      () async {
        final client = _FixedClient();
        final removed = await ConsoleFactsRepository(client: client)
            .deleteCapturesOlderThan(30);
        expect(removed, 4);
        expect(client.removedDays, 30);
      },
    );

    test('retired Bluetooth pairings come from the source', () async {
      final client = _FixedClient(pairings: 3);
      expect(
        await ConsoleFactsRepository(client: client).retiredBluetoothPairings(),
        3,
      );
    });
  });
}

class _FixedClient implements ConsoleFactsClient {
  new({this.disk, this.identity, this.pairings = 0});

  final StorageReading? disk;
  final ConsoleFactsReading? identity;
  final int pairings;
  int? removedDays;

  @override
  bool get isSupported => true;

  @override
  Future<StorageReading> storage() async => disk ?? unknownStorage;

  @override
  Future<ConsoleFactsReading> facts() async => identity ?? unknownFacts;

  @override
  bool get canRemoveCaptures => true;

  @override
  Future<int> removeCaptures(int days) async {
    removedDays = days;
    return 4;
  }

  @override
  Future<int> retiredBluetoothPairings() async => pairings;
}
