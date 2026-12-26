import 'dart:async';
import 'dart:io';

import 'package:console_facts_client/console_facts_client.dart';
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late File alarm;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('undervoltage_test');
    alarm = File('${temp.path}/sys/class/hwmon/hwmon2/in0_lcrit_alarm');
  });
  tearDown(() => temp.deleteSync(recursive: true));

  void hwmon(String directory, String name) =>
      File('${temp.path}/sys/class/hwmon/$directory/name')
        ..createSync(recursive: true)
        ..writeAsStringSync('$name\n');

  Stream<bool> watch() => UndervoltageAlarm(
    '${temp.path}/sys/class',
    interval: const Duration(milliseconds: 5),
    searchInterval: const Duration(milliseconds: 5),
  ).watch();

  /// Long enough for several reads.
  Future<void> reads() =>
      Future<void>.delayed(const Duration(milliseconds: 100));

  test(
    'says each change of the rpi_volt alarm, and no reading twice',
    () async {
      hwmon('hwmon0', 'cpu_thermal');
      hwmon('hwmon1', 'nvme');
      hwmon('hwmon2', 'rpi_volt');
      // Another sensor's alarm is not the supply's.
      File('${temp.path}/sys/class/hwmon/hwmon1/in0_lcrit_alarm')
          .writeAsStringSync('1\n');
      alarm.writeAsStringSync('0\n');
      final said = <bool>[];
      final sub = watch().listen(said.add);
      addTearDown(sub.cancel);
      await reads();
      expect(said, isEmpty);
      alarm.writeAsStringSync('1\n');
      await reads();
      expect(said, [true]);
      alarm.writeAsStringSync('0\n');
      await reads();
      expect(said, [true, false]);
    },
  );

  test('finds an alarm that appears after it starts', () async {
    hwmon('hwmon0', 'cpu_thermal');
    final said = <bool>[];
    final sub = watch().listen(said.add);
    addTearDown(sub.cancel);
    await reads();
    alarm
      ..createSync(recursive: true)
      ..writeAsStringSync('1\n');
    hwmon('hwmon2', 'rpi_volt');
    await reads();
    expect(said, [true]);
  });

  test('an alarm that goes away while low counts as fine', () async {
    hwmon('hwmon2', 'rpi_volt');
    alarm.writeAsStringSync('1\n');
    final said = <bool>[];
    final sub = watch().listen(said.add);
    addTearDown(sub.cancel);
    await reads();
    Directory('${temp.path}/sys/class/hwmon').deleteSync(recursive: true);
    await reads();
    expect(said, [true, false]);
  });

  test('stops reading once it is not followed', () async {
    hwmon('hwmon2', 'rpi_volt');
    alarm.writeAsStringSync('0\n');
    final said = <bool>[];
    final sub = watch().listen(said.add);
    await reads();
    await sub.cancel();
    alarm.writeAsStringSync('1\n');
    await reads();
    expect(said, isEmpty);
  });

  test('ends at once on a machine with no sysfs', () async {
    expect(await watch().toList(), isEmpty);
  });

  test('the local client reads it under its facts root', () async {
    hwmon('hwmon2', 'rpi_volt');
    alarm.writeAsStringSync('1\n');
    final client = LocalConsoleFactsClient(
      sessionsRoot: () async => temp.path,
      capturesRoot: () async => temp.path,
      diskSpace: (_) async => null,
      factsRoot: temp.path,
    );
    expect(await client.undervoltage().first, isTrue);
  });

  test('the fake and unsupported clients say nothing', () async {
    expect(await FakeConsoleFactsClient().undervoltage().isEmpty, isTrue);
    expect(
      await const UnsupportedConsoleFactsClient().undervoltage().isEmpty,
      isTrue,
    );
  });
}
