import 'package:brightness_client/brightness_client.dart';
import 'package:brightness_repository/brightness_repository.dart';
import 'package:test/test.dart';

class _Brightness implements BrightnessClient {
  final sets = <String>[];

  @override
  Future<bool> isSupported(String connector) async => connector == 'HDMI-A-1';

  @override
  Future<void> set(String connector, double value) async {
    sets.add('$connector=${(value * 100).round()}');
  }
}

class _Outputs implements DisplayOutputs {
  @override
  Future<Map<String, String>> screenConnectors() async => const {
    'main': 'HDMI-A-1',
  };

  @override
  Future<bool?> isConnected(String connector) async => connector == 'HDMI-A-1';
}

void main() {
  test('brightness calls go to the client', () async {
    final client = _Brightness();
    final repository = BrightnessRepository(client: client);

    expect(await repository.isSupported('HDMI-A-1'), isTrue);
    expect(await repository.isSupported('HDMI-A-2'), isFalse);
    await repository.set('HDMI-A-1', 0.5);
    expect(client.sets, ['HDMI-A-1=50']);
  });

  test('no brightness client reports unsupported and ignores a set', () async {
    const repository = BrightnessRepository();
    expect(await repository.isSupported('HDMI-A-1'), isFalse);
    await repository.set('HDMI-A-1', 1);
  });

  test('output calls go to the client', () async {
    final repository = DisplayOutputsRepository(client: _Outputs());
    expect(await repository.screenConnectors(), {'main': 'HDMI-A-1'});
    expect(await repository.isConnected('HDMI-A-1'), isTrue);
    expect(await repository.isConnected('HDMI-A-2'), isFalse);
  });

  test('no outputs client knows nothing', () async {
    const repository = DisplayOutputsRepository();
    expect(await repository.screenConnectors(), isEmpty);
    expect(await repository.isConnected('HDMI-A-1'), isNull);
  });
}
