import 'dart:async';

/// Runs [body] where no timer waits, and gives how long each would have.
///
/// Files are read in real time, so a fake clock cannot stand in for it.
Future<List<Duration>> withQuickTimers(Future<void> Function() body) async {
  final waits = <Duration>[];
  await runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) {
        waits.add(duration);
        return parent.createTimer(zone, Duration.zero, callback);
      },
    ),
  );
  return waits;
}
