/// What the composition root constructs: the `/proc` reader the CPU load is
/// counted from.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Cubits and views import the package's main library, which holds no
/// client factory.
library;

export 'package:kernel_facts_client/kernel_facts_client.dart'
    show openCpuLoadReader;
