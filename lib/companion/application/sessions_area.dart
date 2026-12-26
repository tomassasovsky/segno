import 'package:companion_protocol/companion_protocol.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/session/cubit/session_cubit.dart';
import 'package:session_repository/session_repository.dart';

/// The saved sessions, for the companion app. It has nothing to show and runs
/// no command yet.
class SessionsArea extends BridgeArea {
  /// Creates a [SessionsArea].
  const new({
    required this.looper,
    required this.performance,
    required this.fxPersistence,
    required this.session,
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

  /// What opens a session.
  final SessionControls sessionControls;

  /// Whether the console opens no session now.
  final bool Function() takeLocked;

  /// Where what went wrong goes.
  final LogSink log;

  /// Opens a session.
  Future<CommandAnswer> open(OpenSession command) async =>
      const CommandAnswer.refused(CommandReason.unsupported);
}
