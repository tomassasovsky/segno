import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/session/cubit/session_cubit.dart';
import 'package:segno/setlists/setlists.dart';
import 'package:session_repository/session_repository.dart';

/// The saved sessions, for the companion app.
class SessionsArea extends BridgeArea {
  /// Creates a [SessionsArea].
  new({
    required this.looper,
    required this.performance,
    required this.fxPersistence,
    required this.session,
    required this.setlists,
    required this.sessionControls,
    required this.takeLocked,
    required this.log,
  });

  /// The rig a session replaces.
  final LooperRepository looper;

  /// The take that opening a session would end.
  final PerformanceRepository performance;

  /// Whether a session is loading.
  final FxChainPersistence fxPersistence;

  /// The sessions and the open one.
  final SessionCubit session;

  /// The set that is played, if there is one.
  final SetlistsCubit setlists;

  /// What opens a session.
  final SessionControls sessionControls;

  /// Whether the console opens no session now.
  final bool Function() takeLocked;

  /// Where what went wrong goes.
  final LogSink log;

  final _listed = StreamController<void>.broadcast();

  /// The console lists its sessions only when a page of its own shows them.
  /// So the first phone that looks has them listed, and until that is done
  /// it is not told that there are none.
  Future<void>? _firstList;
  bool _isListed = false;

  /// What [_info] was made from. The state says when it changes, and telling
  /// whether the list did costs more.
  SessionState? _from;
  late SessionsInfo _info;

  @override
  Iterable<Stream<Object?>> get wakes => [session.stream, _listed.stream];

  @override
  void addTo(Map<String, StateValue> view, ViewAsk ask) {
    if (!_isListed) {
      unawaited(_firstList ??= _list());
      return;
    }
    final state = session.state;
    if (!identical(state, _from)) {
      _from = state;
      _info = _infoOf(state);
    }
    view[StateKeys.sessions] = _info;
  }

  Future<void> _list() async {
    try {
      await session.refreshSessions();
    } on Object catch (error, stack) {
      log.error('companion sessions list', error: error, stack: stack);
    }
    _isListed = true;
    if (!_listed.isClosed) _listed.add(null);
  }

  static SessionsInfo _infoOf(SessionState state) => SessionsInfo(
    current: state.currentSessionId,
    currentName: state.currentSessionName,
    status: switch (state.status) {
      SessionStatus.idle || SessionStatus.success => SessionsStatus.idle,
      SessionStatus.working => SessionsStatus.working,
      SessionStatus.failure => SessionsStatus.failed,
    },
    error: state.error?.name,
    failed: state.failedSessionId,
    items: [
      for (final session in state.sessions)
        SessionItem(
          id: session.id,
          name: session.name,
          tracks: session.trackCount,
          bpm: session.tempoBpm,
          numerator: session.tsNum,
          denominator: session.tsDen,
        ),
    ],
  );

  /// Opens a session. It answers when that has begun; how it went is in the
  /// state. Without `interrupt` it ends no recording and no music.
  ///
  /// A song of the set that is played opens as that song, as a Hold on the
  /// console's Sessions face does: with or without its loops, and its session
  /// changes only by a Save.
  Future<CommandAnswer> open(OpenSession command) async {
    final OpenSession(session: id, :interrupt) = command;
    // One that was saved since the last list.
    if (!_has(id)) await _list();
    final takeArmed =
        await performance.captureStatus.first == PerformanceCaptureStatus.armed;
    // Nothing is awaited from here on, so nothing starts in between.
    final set = setlists.state;
    // While a song is asked for, the set takes no other.
    if (fxPersistence.sessionTransitionActive || set.opening != null) {
      return const CommandAnswer.refused(CommandReason.sessionBusy);
    }
    if (session.state.currentSessionId == id) return const CommandAnswer.ok();
    final refused = !_has(id)
        ? CommandReason.notFound
        : fxPersistence.sessionBootRecoveryRequired
        ? CommandReason.notSaved
        : takeLocked()
        ? CommandReason.notReady
        : !interrupt && (takeArmed || _wouldEndMusic(looper.state))
        ? CommandReason.wouldInterrupt
        : null;
    if (refused != null) return CommandAnswer.refused(refused);
    if ((set.playing?.indexOf(id) ?? -1) >= 0) {
      sessionControls.setlistCommand(GoToSongCommand(id));
    } else {
      sessionControls.command(OpenSessionCommand(id));
    }
    return const CommandAnswer.ok();
  }

  bool _has(String id) =>
      session.state.currentSessionId == id ||
      session.state.sessions.any((session) => session.id == id);

  /// Whether anything plays, records or waits to.
  static bool _wouldEndMusic(LooperState state) =>
      state.isPlaying ||
      state.transport.countingIn ||
      state.tracks.any((track) => track.pending || track.pendingLaunch != null);

  @override
  Future<void> close() => _listed.close();
}
