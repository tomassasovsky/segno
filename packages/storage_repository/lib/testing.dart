/// Test support for `storage_repository`: `FakeDrive`, a repository with one
/// drive mounted at a real temporary directory, `FakeDrives`, one with several,
/// and `NoDrive`, the storage of a console with no drive plugged in.
library;

export 'src/testing/fake_drive.dart'
    show DriveCopy, FakeDrive, FakeDrives, NoDrive;
