import 'package:appliance_client/appliance_client.dart';
import 'package:test/test.dart';

void main() {
  group('BootPartitionReadOnlyException', () {
    test('names itself and carries the helper detail', () {
      const error = BootPartitionReadOnlyException('/boot is ro');
      expect(error.detail, '/boot is ro');
      expect('$error', 'BootPartitionReadOnlyException: /boot is ro');
    });
  });
}
