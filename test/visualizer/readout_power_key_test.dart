import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:power_key_client/power_key_client.dart';
import 'package:segno/app/run_segno.dart';
import 'package:segno/visualizer/segno_screen.dart';

/// A power button whose presses a test sends.
class _PowerKey implements PowerKeySource {
  final _presses = StreamController<void>.broadcast(sync: true);

  void press() => _presses.add(null);

  @override
  Stream<void> get presses => _presses.stream;

  @override
  Future<void> close() => _presses.close();
}

/// The readout is a second engine in the main screen's process. The power
/// button and systemd's readiness belong to the main screen alone.
void main() {
  group('consoleServicesFor', () {
    late _PowerKey key;
    late int opened;
    late int notifiers;

    setUp(() {
      key = _PowerKey();
      opened = 0;
      notifiers = 0;
    });
    tearDown(() => key.close());

    Future<String> save({
      required String screen,
      required DateTime at,
      required List<int> png,
    }) async => '';

    PowerKeySource open() {
      opened++;
      return key;
    }

    bool Function(String)? notify() {
      notifiers++;
      return (_) => true;
    }

    test('the readout opens no power button and tells systemd nothing', () {
      final services = consoleServicesFor(
        SegnoScreen.readout,
        captureRequests: const Stream<void>.empty(),
        saveCapture: save,
        openPowerKey: open,
        notify: notify,
      );
      expect(opened, 0);
      expect(notifiers, 0);
      expect(services.underSystemd, isFalse);
      final presses = <void>[];
      services.powerKeyPresses.listen(presses.add);
      key.press();
      expect(presses, isEmpty);
    });

    test('the main screen opens the power button and answers its presses', () {
      final services = consoleServicesFor(
        SegnoScreen.main,
        captureRequests: const Stream<void>.empty(),
        saveCapture: save,
        openPowerKey: open,
        notify: notify,
      );
      expect(opened, 1);
      expect(notifiers, 1);
      expect(services.underSystemd, isTrue);
      final presses = <void>[];
      services.powerKeyPresses.listen(presses.add);
      key.press();
      expect(presses, hasLength(1));
    });
  });
}
