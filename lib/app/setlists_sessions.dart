import 'package:segno/session/session.dart';
import 'package:segno/setlists/setlists.dart';

/// Hands the session layer's [state] to [setlists] (SEG-309), which follow it
/// to know which song is open. A cubit never reads a cubit: the app calls this
/// whenever the session state changes.
void handSessionsToSetlists(SetlistsCubit setlists, SessionState state) =>
    setlists.followSessions(
      open: state.currentSessionId,
      sessions: {for (final summary in state.sessions) summary.id},
      working: state.status == SessionStatus.working,
      opened:
          state.status == SessionStatus.success &&
          (state.outcome == SessionOutcome.loaded ||
              state.outcome == SessionOutcome.newLoop),
      failures: state.failureCount,
    );
