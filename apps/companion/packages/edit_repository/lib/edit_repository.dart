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

export 'src/edit_repository.dart';
export 'src/edit_run.dart';
export 'src/edit_source.dart';
export 'src/edit_take.dart';
export 'src/mixdown.dart';
export 'src/take_edit.dart';
