import 'dart:typed_data';

import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/model/pending_step.dart';
import 'package:segno/looper/model/tempo_state.dart';

/// Where a tempo change starts when no tempo is set.
const double kStartingTempo = 120;

/// The tempo in force, or 0 with none.
double liveTempoOf(LooperState state) =>
    state.transport.tempoSource == TempoSource.none
    ? 0
    : state.transport.tempoBpm;

/// [bpm] as the tempo panel and the Tempo foot mode print it: whole, or with
/// one decimal, and a dash with no tempo.
String tempoFigure(double bpm) => bpm <= 0
    ? '—'
    : bpm == bpm.roundToDouble()
    ? bpm.toStringAsFixed(0)
    : bpm.toStringAsFixed(1);

/// Changes the tempo from the live one, held inside [kTempoRange]. Quick
/// steps, halves and doubles build on each other ([PendingStep]).
class TempoSteps {
  final _pending = PendingStep<double>();

  /// The tempo the next change starts from, 0 with none.
  double from(double live) => _pending.from(_published(live));

  /// The tempo [delta] BPM away from [live], to be set now; null when it is
  /// already at that end of the range.
  double? step(double live, double delta) {
    final base = from(live);
    final (min, max) = kTempoRange;
    final target =
        (((base > 0 ? base : kStartingTempo) + delta).clamp(min, max) * 100)
            .round() /
        100;
    return _published(target) == base ? null : _ask(live, target);
  }

  /// [live] times [factor], to be set now; null with no tempo, or when the
  /// result is out of range.
  double? scale(double live, double factor) {
    final target = from(live) * factor;
    final (min, max) = kTempoRange;
    return target < min || target > max ? null : _ask(live, target);
  }

  double _ask(double live, double target) {
    _pending.ask(_published(live), _published(target));
    return target;
  }

  /// [bpm] as the engine publishes it, in single precision, so a tempo that
  /// reads back is the one asked for.
  static double _published(double bpm) => (Float32List(1)..[0] = bpm)[0];

  /// Forgets the last change: the tempo changed another way, or the change
  /// was refused.
  void reset() => _pending.reset();
}
