import 'dart:async';

import 'package:console_facts_client/console_facts_client.dart';
import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:fake_async/fake_async.dart';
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

    test('retired Bluetooth pairings come from the source', () async {
      final client = _FixedClient(pairings: 3);
      expect(
        await ConsoleFactsRepository(client: client).retiredBluetoothPairings(),
        3,
      );
    });
  });

  group('lowPower', () {
    late StreamController<bool> alarm;
    late List<bool> said;
    late List<String> log;

    /// Runs [body] on fake time, over an alarm the repository follows.
    void follow(void Function(FakeAsync time) body) => fakeAsync((time) {
      alarm = StreamController<bool>(sync: true);
      said = [];
      log = [];
      final sub = ConsoleFactsRepository(
        client: _FixedClient(alarm: alarm.stream),
        log: log.add,
      ).lowPower().listen(said.add);
      time.flushMicrotasks();
      body(time);
      unawaited(sub.cancel());
      time.flushMicrotasks();
      expect(time.pendingTimers, isEmpty);
    });

    test('one spike says nothing, and is logged', () {
      follow((time) {
        alarm.add(true);
        // The longest one spike can read low.
        time.elapse(const Duration(seconds: 5));
        alarm.add(false);
        time.elapse(const Duration(minutes: 5));
        expect(said, isEmpty);
        expect(log, ['power: under-voltage', 'power: voltage normal']);
      });
    });

    test('a supply that stays low is said after the hold', () {
      follow((time) {
        alarm.add(true);
        time.elapse(const Duration(seconds: 5));
        expect(said, isEmpty);
        time.elapse(const Duration(seconds: 1));
        expect(said, [true]);
      });
    });

    test('a supply that keeps dipping is said once, until it has been normal '
        'for a while', () {
      follow((time) {
        for (var dip = 0; dip < 10; dip++) {
          alarm.add(true);
          time.elapse(const Duration(seconds: 2));
          alarm.add(false);
          time.elapse(const Duration(seconds: 20));
        }
        expect(said, [true]);
        expect(log, hasLength(20));
        time.elapse(const Duration(seconds: 9));
        expect(said, [true]);
        time.elapse(const Duration(seconds: 1));
        expect(said, [true, false]);
      });
    });

    test('spikes far apart say nothing', () {
      follow((time) {
        for (var dip = 0; dip < 5; dip++) {
          alarm.add(true);
          time.elapse(const Duration(seconds: 2));
          alarm.add(false);
          time.elapse(const Duration(seconds: 31));
        }
        expect(said, isEmpty);
      });
    });
  });
}

class _FixedClient implements ConsoleFactsClient {
  new({
    this.disk,
    this.identity,
    this.pairings = 0,
    this.alarm = const Stream.empty(),
  });

  final StorageReading? disk;
  final ConsoleFactsReading? identity;
  final int pairings;
  final Stream<bool> alarm;

  @override
  bool get isSupported => true;

  @override
  Future<StorageReading> storage() async => disk ?? unknownStorage;

  @override
  Future<ConsoleFactsReading> facts() async => identity ?? unknownFacts;

  @override
  Future<int> retiredBluetoothPairings() async => pairings;

  @override
  Stream<bool> undervoltage() => alarm;
}
