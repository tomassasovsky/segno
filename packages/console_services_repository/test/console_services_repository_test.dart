import 'dart:async';

import 'package:console_services_repository/console_services_repository.dart';
import 'package:power_key_client/power_key_client.dart';
import 'package:test/test.dart';

class _PowerKey implements PowerKeySource {
  final _presses = StreamController<void>.broadcast(sync: true);

  void press() => _presses.add(null);

  @override
  Stream<void> get presses => _presses.stream;

  bool get closed => _presses.isClosed;

  @override
  Future<void> close() => _presses.close();
}

Future<String> _noSave({
  required String screen,
  required DateTime at,
  required List<int> png,
  required int kept,
}) async => '';

void main() {
  group(ConsoleServicesRepository, () {
    test('reports each press of the power button it was given', () async {
      final key = _PowerKey();
      addTearDown(key.close);
      final repository = ConsoleServicesRepository(
        captureRequests: const Stream<void>.empty(),
        saveCapture: _noSave,
        powerKey: key,
      );
      final presses = <void>[];
      repository.powerKeyPresses.listen(presses.add);
      key
        ..press()
        ..press();
      expect(presses, hasLength(2));
    });

    test('has no presses without a power button', () async {
      final repository = ConsoleServicesRepository(
        captureRequests: const Stream<void>.empty(),
        saveCapture: _noSave,
      );
      expect(await repository.powerKeyPresses.isEmpty, isTrue);
    });

    test('notifies systemd through the notifier, and says what it said', () {
      final sent = <String>[];
      final repository = ConsoleServicesRepository(
        captureRequests: const Stream<void>.empty(),
        saveCapture: _noSave,
        notify: (state) {
          sent.add(state);
          return state != 'lost';
        },
      );
      expect(repository.underSystemd, isTrue);
      expect(repository.notifySystemd('READY=1'), isTrue);
      expect(repository.notifySystemd('lost'), isFalse);
      expect(sent, ['READY=1', 'lost']);
    });

    test('sends nothing when systemd is not listening', () {
      final repository = ConsoleServicesRepository(
        captureRequests: const Stream<void>.empty(),
        saveCapture: _noSave,
      );
      expect(repository.underSystemd, isFalse);
      expect(repository.notifySystemd('READY=1'), isFalse);
    });

    test('close closes the power button it was given', () async {
      final key = _PowerKey();
      final repository = ConsoleServicesRepository(
        captureRequests: const Stream<void>.empty(),
        saveCapture: _noSave,
        powerKey: key,
      );
      await repository.close();
      expect(key.closed, isTrue);
    });

    test('close does nothing without a power button', () async {
      final repository = ConsoleServicesRepository(
        captureRequests: const Stream<void>.empty(),
        saveCapture: _noSave,
      );
      await expectLater(repository.close(), completes);
    });

    test('passes capture requests and writes through', () async {
      final requests = StreamController<void>();
      final writes = <(String, DateTime, List<int>, int)>[];
      final repository = ConsoleServicesRepository(
        captureRequests: requests.stream,
        saveCapture:
            ({
              required screen,
              required at,
              required png,
              required kept,
            }) async {
              writes.add((screen, at, png, kept));
              return '/data/capture/$screen.png';
            },
      );
      final asked = repository.captureRequests.first;
      requests.add(null);
      await asked;
      await requests.close();
      final at = DateTime.utc(2026, 12);
      expect(
        await repository.saveScreenCapture(screen: 'main', at: at, png: [1, 2]),
        '/data/capture/main.png',
      );
      expect(writes, hasLength(1));
      expect(writes.single.$1, 'main');
      expect(writes.single.$2, at);
      expect(writes.single.$3, [1, 2]);
      expect(writes.single.$4, ConsoleServicesRepository.capturesKept);
      expect(ConsoleServicesRepository.capturesKept, 5);
    });
  });
}
