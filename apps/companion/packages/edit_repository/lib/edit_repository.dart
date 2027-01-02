/// Changes a take as loops and tracks, and plays and writes what comes out.
library;

export 'package:daw_export/daw_export.dart'
    show
        FrameRange,
        NoLoopsReason,
        TakeInput,
        TakeLane,
        TakeLoop,
        TakeTimeline,
        TakeTrack;

export 'src/as_played.dart';
export 'src/beat_moves.dart';
export 'src/edit_bars.dart';
export 'src/edit_history.dart';
export 'src/edit_part.dart';
export 'src/edit_repository.dart';
export 'src/edit_run.dart';
export 'src/edit_sound.dart' show isHeard, runsOf;
export 'src/edit_source.dart';
export 'src/edit_take.dart';
export 'src/missing_sound.dart';
export 'src/mixdown.dart';
export 'src/part_moves.dart';
export 'src/remade_sound.dart' show RemadeSounds;
export 'src/square_moves.dart';
export 'src/take_edit.dart';
export 'src/track_moves.dart';
export 'src/track_pedals.dart';
