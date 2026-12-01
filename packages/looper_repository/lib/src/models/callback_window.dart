import 'package:equatable/equatable.dart';

/// The audio callback's trouble counters over the whole device session.
class CallbackWindowStats extends Equatable {
  /// Creates a [CallbackWindowStats].
  const new({this.latePeriods = 0, this.gapEvents = 0, this.xrunTotal = 0});

  /// Nothing measured: no device has run.
  static const CallbackWindowStats empty = CallbackWindowStats();

  /// Periods the callback serviced later than the period deadline.
  final int latePeriods;

  /// Times the gap between two callback entries starved the device.
  final int gapEvents;

  /// Real backend dropouts, every kind added up.
  final int xrunTotal;

  @override
  List<Object?> get props => [latePeriods, gapEvents, xrunTotal];
}
