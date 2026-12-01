/// The appliance update client and backend choice, for the composition root.
///
/// Kept apart from `update_repository.dart`, so the app constructs the
/// appliance client in one place. `kApplianceHelperPath` is here too: the
/// app's `isAppliance()` checks for the helper it names.
library;

export 'package:appliance_client/appliance_client.dart'
    show RunningUpdateHelper, SystemApplianceEnv, kApplianceHelperPath;

export 'src/create_platform_update_backend.dart'
    show createPlatformUpdateBackend;
