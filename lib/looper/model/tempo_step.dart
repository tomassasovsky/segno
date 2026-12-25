import 'package:clock/clock.dart';
import 'package:looper_repository/looper_repository.dart';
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

/// Steps the tempo from the live one, held inside [kTempoRange].
///
/// The live tempo lags a set by one engine snapshot, so while it still reads
/// what the last step replaced, the next step adds to that step's result:
/// every quick step counts.
class TempoSteps {
  /// How long a step's result stands in for a live tempo that has not caught
  /// up with it.
  static const Duration _pendingFor = Duration(seconds: 1);

  /// The tempo the last step asked for, the live tempo it replaced, and a
  /// stopwatch running since.
  ({double target, double from, Stopwatch age})? _pending;

  /// The tempo [delta] BPM away from [live], to be set now.
  double step(double live, double delta) {
    final pending = _pending;
    final base =
        pending != null &&
            pending.from == live &&
            pending.age.elapsed < _pendingFor
        ? pending.target
        : live > 0
        ? live
        : kStartingTempo;
    final (min, max) = kTempoRange;
    final target = ((base + delta).clamp(min, max) * 100).round() / 100;
    _pending = (target: target, from: live, age: clock.stopwatch()..start());
    return target;
  }

  /// Forgets the last step: the tempo changed another way.
  void reset() => _pending = null;
}
