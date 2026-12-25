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

/// Steps the tempo from the live one, held inside [kTempoRange]. Every quick
/// step counts ([PendingStep]).
class TempoSteps {
  final _pending = PendingStep<double>();

  /// The tempo [delta] BPM away from [live], to be set now.
  double step(double live, double delta) {
    final from = _pending.from(live);
    final base = from > 0 ? from : kStartingTempo;
    final (min, max) = kTempoRange;
    final target = ((base + delta).clamp(min, max) * 100).round() / 100;
    _pending.ask(live, target);
    return target;
  }

  /// Forgets the last step: the tempo changed another way, or the step was
  /// refused.
  void reset() => _pending.reset();
}
