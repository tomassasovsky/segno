/// What the composition root constructs: the console facts client and the
/// kernel boot id reader.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Cubits and views import the package's main library, which holds no
/// client factory.
library;

export 'package:console_facts_client/console_facts_client.dart'
    show DiskSpace, createConsoleFactsClient, readKernelBootId;
