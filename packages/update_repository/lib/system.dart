/// The appliance update client and backend choice, for the composition root.
///
/// Kept apart from `update_repository.dart`, so the app constructs the
/// appliance client in one place. `kApplianceHelperPath` is here too: the
/// composition root checks for the helper it names. So are the
/// posix_spawn runners the composition root passes to this client and to the
/// other helper clients.
library;

export 'package:appliance_client/appliance_client.dart'
    show RunningUpdateHelper, SystemApplianceEnv, kApplianceHelperPath;
export 'package:spawn_process/spawn_process.dart' show runProcess, startProcess;

export 'src/create_platform_update_backend.dart'
    show createPlatformUpdateBackend;
