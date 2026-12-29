import 'package:console_facts_client/src/console_facts_client.dart';
import 'package:console_facts_client/src/console_facts_reading.dart';

/// The rig the mockups draw, down to the numbers.
///
/// Selected by `--dart-define=SEGNO_FAKE_RADIOS=true`, the define the radios
/// already use. A second flag would mean holding two switches in your head to
/// see one console, and both mean the same thing: *this build is standing in
/// for the appliance.*
///
/// It exists so `SYSTEM / storage` and `SYSTEM / about` can be seen, driven and
/// photographed into goldens from a desktop. The alternative — plumbing
/// nothing and disabling the two tabs — leaves the design unverifiable, and
/// the alternative of default zeroes leaves the app lying.
class FakeConsoleFactsClient implements ConsoleFactsClient {
  /// Creates a [FakeConsoleFactsClient].
  ///
  /// [latency] fakes the appliance's own read time so loading is visible
  /// while developing. Tests pass
  /// [Duration.zero], and at zero the methods return **immediately** rather
  /// than awaiting a zero delay: even `Future.delayed(Duration.zero)`
  /// schedules a timer, and a `testWidgets` body that awaits one without
  /// pumping waits for it forever. A fake that is configurable but still
  /// schedules is not fixed.
  new({
    this.latency = const Duration(milliseconds: 220),
    this.bluetoothPairings = 0,
  });

  /// How long each answer pretends to take.
  final Duration latency;

  /// What [retiredBluetoothPairings] answers.
  final int bluetoothPairings;

  Future<void> _wait() async {
    if (latency == Duration.zero) return;
    await Future<void>.delayed(latency);
  }

  @override
  bool get isSupported => true;

  @override
  Future<StorageReading> storage() async {
    await _wait();
    return (
      known: true,
      sessionBytes: 41600000000,
      captureBytes: 6200000000,
      pluginBytes: 1100000000,
      systemBytes: 4700000000,
      freeBytes: 12400000000,
      pluginCount: 103,
    );
  }

  @override
  Future<ConsoleFactsReading> facts() async {
    await _wait();
    return (
      name: 'VAMP 16',
      serial: 'VMP-16-0042',
      systemImage: 'Yocto scarthgap · kernel 6.12-rt',
      panels: const ['Segno 15.6', 'Segno 7'],
      lastFlashed: (firmware: '1.4', protocol: 8),
    );
  }

  @override
  Future<int> retiredBluetoothPairings() async => bluetoothPairings;

  @override
  Stream<bool> undervoltage() => const Stream.empty();
}
