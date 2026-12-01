import 'package:appliance_client/appliance_client.dart';
import 'package:test/test.dart';

void main() {
  group('UpdateInstallingException', () {
    test('names itself and carries the helper detail', () {
      const error = UpdateInstallingException('RAUC is installing');
      expect(error.detail, 'RAUC is installing');
      expect('$error', 'UpdateInstallingException: RAUC is installing');
    });
  });
}
