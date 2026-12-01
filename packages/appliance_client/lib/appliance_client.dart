/// Data client for the Segno appliance's update boundary.
///
/// `ApplianceEnv` is what the appliance update backend in `update_repository`
/// reads and runs: the small marker files, the channel manifest over HTTPS,
/// and the privileged `segno-update-ctl` helper the image installs.
/// `SystemApplianceEnv` is the implementation the composition root builds,
/// with runners that start the helper through posix_spawn: on the appliance a
/// `fork()` of the app stalls the real-time audio thread (#1367). The helper's
/// refusals arrive as the exceptions below.
library;

export 'src/appliance_env.dart'
    show ApplianceEnv, kApplianceHelperPath, kUpdateStagingDirectory;
export 'src/boot_partition_read_only_exception.dart'
    show BootPartitionReadOnlyException;
export 'src/system_appliance_env.dart'
    show
        RunUpdateHelper,
        RunningUpdateHelper,
        StartUpdateHelper,
        SystemApplianceEnv;
export 'src/update_installing_exception.dart' show UpdateInstallingException;
export 'src/update_package_refused.dart'
    show UpdatePackageRefusal, UpdatePackageRefused;
