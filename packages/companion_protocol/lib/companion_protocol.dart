/// What a Segno console and the companion app say to each other. Both sides
/// use this package, and its README says what each part means.
library;

export 'package:audio_values/audio_values.dart'
    show
        ClickMode,
        FadeUnit,
        FirstLoopEnd,
        LoopQuantize,
        LoopQuantizeNote,
        LooperMode,
        MissingBeat,
        MonitorThrough,
        PitchMode,
        RecordTiming,
        StopInTracks,
        TrackStart,
        TrackState,
        TrackStop;

export 'src/board_place.dart';
export 'src/clock_sync.dart';
export 'src/codec.dart';
export 'src/command.dart';
export 'src/command_answer.dart';
export 'src/live.dart';
export 'src/message.dart';
export 'src/pairing_link.dart';
export 'src/play_source.dart';
export 'src/protocol.dart';
export 'src/route_bodies.dart';
export 'src/state_keys.dart';
export 'src/state_value.dart';
export 'src/take_pedals.dart';
export 'src/wire.dart' show CompanionFormatException, WireValue;
