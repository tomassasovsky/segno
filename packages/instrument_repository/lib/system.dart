/// What the composition root constructs: the Live preset scanner the
/// Ableton library repository reads Internal and each drive with, and the
/// index it saves Internal's library in.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Cubits and views import the package's main library, which holds no
/// client.
library;

export 'package:ableton_preset/ableton_preset.dart'
    show LibraryIndex, PresetLibrary;
