import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:power_key_client/src/power_key_source.dart';
import 'package:test/test.dart';

/// One `struct input_event` as the kernel writes it on a 64-bit host: a
/// 16-byte time, then type, code and value.
List<int> _event({required int type, required int code, required int value}) {
  final data = ByteData(24)
    ..setUint16(16, type, Endian.host)
    ..setUint16(18, code, Endian.host)
    ..setInt32(20, value, Endian.host);
  return data.buffer.asUint8List();
}

const _evKey = 1;
const _keyPower = 116;

void main() {
  group('openPowerKeySource', () {
    test('opens nothing off the console', () {
      expect(
        openPowerKeySource(
          appliance: false,
          warn: (_) {},
          error: (_, {error, stack}) {},
        ),
        isNull,
      );
    });

    test('opens the evdev reader on the console', () async {
      final source = openPowerKeySource(
        appliance: true,
        warn: (_) {},
        error: (_, {error, stack}) {},
      );
      expect(source, isA<EvdevPowerKeySource>());
      await source!.close();
    });
  });

  group(EvdevPowerKeySource, () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('power-key-'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('reports a power key down once, and not its release, its repeat or '
        'another key', () async {
      final node = File('${dir.path}/event0')
        ..writeAsBytesSync([
          ..._event(type: _evKey, code: _keyPower, value: 1),
          ..._event(type: _evKey, code: _keyPower, value: 2),
          ..._event(type: _evKey, code: _keyPower, value: 0),
          ..._event(type: _evKey, code: 30, value: 1),
          ..._event(type: 0, code: 0, value: 0),
          // A second, separate press as a sentinel: the reader sends in
          // order, so once it has arrived every event before it has been
          // read, and a counted repeat, release or other key would show as a
          // third press. No fixed wait.
          ..._event(type: _evKey, code: _keyPower, value: 1),
        ]);
      final warnings = <String>[];
      final source = EvdevPowerKeySource(
        devicePath: node.path,
        warn: warnings.add,
        error: (_, {error, stack}) => fail('the reader started'),
      );
      addTearDown(source.close);
      final presses = <void>[];
      source.presses.listen(presses.add);
      await _until(() => presses.length >= 2 && warnings.isNotEmpty);
      // A file is not an input device, so the grab fails and is said.
      expect(warnings, [
        'power-key: EVIOCGRAB failed; listening without exclusive grab',
      ]);
      // Anything the reader sent behind the sentinel is delivered by now.
      await pumpEventQueue();
      // The first press and the sentinel; nothing between them counted.
      expect(presses, hasLength(2));
    });

    test('says a node it cannot open', () async {
      final warnings = <String>[];
      final source = EvdevPowerKeySource(
        devicePath: '${dir.path}/missing',
        warn: warnings.add,
        error: (_, {error, stack}) {},
      );
      addTearDown(source.close);
      await _until(() => warnings.isNotEmpty);
      expect(warnings, ['power-key: open failed for ${dir.path}/missing']);
    });

    test('close ends the presses', () async {
      final source = EvdevPowerKeySource(
        devicePath: '${dir.path}/missing',
        warn: (_) {},
        error: (_, {error, stack}) {},
      );
      final done = Completer<void>();
      source.presses.listen(null, onDone: done.complete);
      await source.close();
      await done.future.timeout(const Duration(seconds: 5));
    });
  });
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 250 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}
