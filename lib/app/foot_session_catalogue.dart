import 'package:segno/control/model/foot_sessions.dart';
import 'package:segno/session/session.dart';
import 'package:segno/setlists/setlists.dart';

/// The session catalogue as the Sessions face draws it (#1910), from the
/// session layer's state, with the set being played (SEG-309).
///
/// The control layer never reads the session layer: the app maps the state
/// here and hands the result to `ControlCubit.setSessionCatalogue` whenever
/// either state changes.
FootSessionCatalogue footSessionCatalogueOf(
  SessionState state,
  SetlistsState setlists,
) => FootSessionCatalogue(
  sessions: [
    for (final summary in state.sessions)
      FootSessionEntry(
        id: summary.id,
        name: summary.name,
        onFace: !state.hiddenFromFace.contains(summary.id),
        trackCount: summary.trackCount,
        tempoBpm: summary.tempoBpm,
        looperMode: summary.looperMode,
        instruments: summary.instruments,
      ),
  ],
  openId: state.currentSessionId,
  failureCount: state.failureCount,
  setlist: switch ((setlists.playing, setlists.now)) {
    (final playing?, final now?) => FootSetlist(
      name: playing.name,
      songs: [for (final song in playing.songs) song.session],
      now: now,
      waiting: setlists.waiting,
      savedLoops: {
        for (final song in playing.songs)
          if (song.savedLoops) song.session,
      },
    ),
    _ => null,
  },
);
