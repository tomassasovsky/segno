/// Domain readings for the console's disk and identity.
library;

export 'package:console_facts_client/console_facts_client.dart'
    show DiskSpace, createConsoleFactsClient;

export 'src/console_facts_models.dart'
    show ConsoleBoardFlash, ConsoleFacts, StorageUsage;
export 'src/console_facts_repository.dart' show ConsoleFactsRepository;
