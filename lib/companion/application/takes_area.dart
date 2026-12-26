import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/logging/log_sink.dart';

/// The recorded takes, for the companion app. It has none to show yet.
class TakesArea extends BridgeArea {
  /// Creates a [TakesArea].
  const new({required this.performance, required this.log});

  /// The takes.
  final PerformanceRepository performance;

  /// Where what went wrong goes.
  final LogSink log;

  /// The files of [takeId], or null when there is no such take.
  Future<ServedTake?> files(String takeId) async => null;

  /// The picture of [takeId].
  Future<PeaksReply> peaks(String takeId) async =>
      const PeaksRefused(RouteReason.notFound);
}
