/// Segno's instruments (#1197): persistent definitions with stable
/// identities in fixed engine slots, the MIDI routing table compiler, sound
/// auditions and parameter drafts, and the replay of every slot after an
/// engine reset.
library;

export 'package:audio_values/audio_values.dart' show EngineResult;

export 'src/ableton_library_repository.dart'
    show
        AbletonLibraryRepository,
        BeginPresetDriveRead,
        KeptSamples,
        KeptWavetables,
        PresetDriveRead,
        PresetScan,
        internalSamples,
        internalSamplesFolder,
        internalWavetables,
        internalWavetablesFolder;
export 'src/instrument_repository.dart';
export 'src/models/ableton_library.dart';
export 'src/models/ableton_parameter.dart';
export 'src/models/instrument.dart';
export 'src/models/instruments_state.dart';
export 'src/models/saved_sound.dart';
export 'src/models/sound.dart';
export 'src/models/sound_library.dart';
export 'src/models/working_copy.dart';
export 'src/note_dispatcher.dart' show NoteDispatcher;
export 'src/route_compiler.dart' show RouteProblem, RouteProblemKind;
