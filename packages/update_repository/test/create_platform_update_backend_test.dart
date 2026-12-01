import 'package:flutter_test/flutter_test.dart';
import 'package:update_repository/system.dart';

void main() {
  test('createPlatformUpdateBackend is inert off the appliance', () {
    // A dev host has no marker files and no helper, so it gets the
    // unsupported backend and the update UI stays hidden. The helper is never
    // run there.
    final env = SystemApplianceEnv(
      run: (executable, arguments) =>
          throw StateError('$executable run off the appliance'),
      start: (executable, arguments) =>
          throw StateError('$executable started off the appliance'),
    );
    expect(createPlatformUpdateBackend(env: env).isSupported, isFalse);
  });
}
