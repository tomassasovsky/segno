import 'package:flutter_test/flutter_test.dart';
import 'package:segno/update/appliance/system_appliance_env.dart';
import 'package:segno/update/update_backend.dart';
import 'package:spawn_process/spawn_process.dart';

void main() {
  test(
    'createPlatformUpdateBackend is inert until a real backend is wired',
    () {
      // Until the appliance/desktop backends land, every platform gets the
      // unsupported backend, keeping the update UI hidden.
      // The helper is never run off the appliance.
      final env = SystemApplianceEnv(
        run: runProcess,
        start: (executable, arguments) =>
            throw StateError('$executable started off the appliance'),
      );
      expect(createPlatformUpdateBackend(env: env).isSupported, isFalse);
    },
  );
}
