/// Data client for the facts only the Segno appliance image knows about
/// itself: what its disk holds, what the box is, and where it can export to.
/// The kernel's boot id and CPU load files are `kernel_facts_client`'s.
library;

export 'src/console_facts_client.dart' show ConsoleFactsClient;
export 'src/console_facts_reading.dart'
    show
        BoardFlashReading,
        ConsoleFactsReading,
        StorageReading,
        unknownFacts,
        unknownStorage;
export 'src/create_console_facts_client.dart'
    show createConsoleFactsClient, kFakeConsoleFacts;
export 'src/directory_size.dart' show directorySizeBytes;
export 'src/fake_console_facts_client.dart' show FakeConsoleFactsClient;
export 'src/local_console_facts_client.dart'
    show
        DiskSpace,
        LocalConsoleFactsClient,
        edidMonitorName,
        kBuildVersionPath,
        kConsoleBoardRecordPath,
        kDrmPath,
        kRetiredBluetoothState,
        kSerialNumberPath,
        kSysClassPath;
export 'src/undervoltage_alarm.dart' show UndervoltageAlarm;
export 'src/unsupported_console_facts_client.dart'
    show UnsupportedConsoleFactsClient;
