import 'package:segno_engine/segno_engine.dart' as engine;

// Not exported. Callers import segno_engine for these values. A typedef
// cannot be constructed and clashes with the engine declaration.

/// What happens at the end of a backing file.
typedef BackingEnd = engine.BackingEnd;

/// What the latest end of a backing file did.
typedef BackingEndEvent = engine.BackingEndEvent;

/// Whether the backing voice is stopped, playing or paused.
typedef BackingTransport = engine.BackingTransport;
