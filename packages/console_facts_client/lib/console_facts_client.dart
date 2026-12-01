/// Data client for the facts only the Segno appliance image knows about
/// itself: what its disk holds, what the box is, where it can export to, and
/// the kernel files its CPU load is counted from.
library;

export 'src/boot_id.dart' show readKernelBootId;
export 'src/console_facts_client.dart' show ConsoleFactsClient;
export 'src/console_facts_reading.dart'
    show
        BoardFlashReading,
        ConsoleFactsReading,
        StorageReading,
        unknownFacts,
        unknownStorage;
export 'src/cpu_load_reader.dart' show ProcRead, openCpuLoadReader;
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
        kSerialNumberPath;
export 'src/unsupported_console_facts_client.dart'
    show UnsupportedConsoleFactsClient;
