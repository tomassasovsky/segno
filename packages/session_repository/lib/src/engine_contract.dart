import 'package:segno_engine/segno_engine.dart' as engine;

// Not exported. Callers import segno_engine for these values. A typedef
// cannot be constructed and clashes with the engine declaration.

/// The engine's answer to starting or stopping a preview.
typedef EngineResult = engine.EngineResult;

/// How a preview start finished.
typedef AuditionStart = engine.AuditionStart;

/// Where a preview is, and whether it is sounding.
typedef AuditionState = engine.AuditionState;

/// The longest preview, in seconds of source audio.
const int kAuditionMaxSeconds = engine.kAuditionMaxSeconds;
