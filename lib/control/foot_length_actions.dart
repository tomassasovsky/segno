import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/model/foot_length.dart';

/// Stateless Multiply / Divide semantics over the engine's length edits
/// (#1168). Control owns contacts; this component caches nothing.
class FootLengthActions {
  /// Connects the shared repository without introducing a new lifetime.
  const new({required this.repository});

  /// Owner of the tracks and their length edits.
  final LooperRepository repository;

  /// Reads the same projection used by the screen, without retaining it.
  FootLengthProjection project({
    required int bank,
    required int cursor,
    LooperState? looper,
  }) =>
      projectFootLength(looper ?? repository.state, bank: bank, cursor: cursor);

  /// Doubles or halves [channel]. Completes with null when the edit landed,
  /// or why it did not: an empty or busy track is refused without reaching
  /// the engine; the engine's verdict names the rest. Shared by the Multiply
  /// / Divide surface and every assigned Multiply or Divide.
  Future<FootLengthRefusal?> edit(int channel, LengthEdit edit) async {
    if (channel < 0 || channel >= 8) return FootLengthRefusal.empty;
    final looper = repository.state;
    final track = readFootLengthTrack(looper, channel);
    if (track.refusal case final refusal?) return refusal;
    final result = await repository.editLength(channel: channel, edit: edit);
    final refusal = footLengthRefusalOf(result);
    return refusal == FootLengthRefusal.incompatible &&
            edit != LengthEdit.doubled &&
            _setsTheLoop(looper, channel) &&
            (track.totalBeats?.isOdd ?? false)
        ? FootLengthRefusal.oddBeats
        : refusal;
  }

  /// Whether [channel] alone sets the shared loop, which stays whole beats.
  /// Beside other loops, or in Free and Song, a half may be any length, and a
  /// refusal has another reason.
  static bool _setsTheLoop(LooperState looper, int channel) =>
      looper.transport.looperMode != LooperMode.free &&
      looper.transport.looperMode != LooperMode.song &&
      !looper.tracks.any(
        (track) => track.channel != channel && track.hasContent,
      );
}

/// The refusal an engine verdict names, or null for an accepted edit.
FootLengthRefusal? footLengthRefusalOf(EngineResult result) => switch (result) {
  EngineResult.ok => null,
  EngineResult.notReady => FootLengthRefusal.busy,
  EngineResult.modeMismatch => FootLengthRefusal.incompatible,
  EngineResult.capacity => FootLengthRefusal.capacity,
  _ => FootLengthRefusal.failed,
};
