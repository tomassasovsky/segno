import 'package:test/test.dart';
import 'package:touch_calibration_client/touch_calibration_client.dart';
import 'package:touch_calibration_repository/touch_calibration_repository.dart';

class _Client implements TouchCalibrationClient {
  new({this.supported = true});

  final bool supported;
  TouchMatrix? stored;
  TouchMatrix? applied;
  bool restored = false;

  @override
  Future<bool> isSupported() async => supported;

  @override
  Future<TouchMatrix?> read(TouchScreen screen) async => stored;

  @override
  Future<void> apply(TouchScreen screen, TouchMatrix matrix) async {
    applied = matrix;
  }

  @override
  Future<void> write(TouchScreen screen, TouchMatrix matrix) async {
    stored = matrix;
  }

  @override
  Future<void> restore(TouchScreen screen) async {
    restored = true;
  }
}

void main() {
  test('read, apply, write and restore go to the client', () async {
    final client = _Client();
    final repository = TouchCalibrationRepository(client: client);
    const matrix = TouchMatrix.identity;

    expect(await repository.read(TouchScreen.main), isNull);
    await repository.apply(TouchScreen.main, matrix);
    await repository.write(TouchScreen.readout, matrix);
    await repository.restore(TouchScreen.main);

    expect(client.applied, matrix);
    expect(client.stored, matrix);
    expect(client.restored, isTrue);
    expect(await repository.read(TouchScreen.readout), matrix);
  });

  test('isSupported is the client answer', () async {
    expect(
      await TouchCalibrationRepository(client: _Client()).isSupported(),
      isTrue,
    );
    expect(
      await TouchCalibrationRepository(client: _Client(supported: false))
          .isSupported(),
      isFalse,
    );
  });

  test('fit is the client matrix fit', () {
    const targets = <TouchPoint>[(x: 0, y: 0), (x: 1, y: 0), (x: 0, y: 1)];
    final repository = TouchCalibrationRepository(client: _Client());
    expect(repository.fit(targets, targets), TouchMatrix.identity);
    expect(
      repository.fit(const [(x: 0, y: 0), (x: 1, y: 1), (x: 2, y: 2)], targets),
      isNull,
    );
  });
}
