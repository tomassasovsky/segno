import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';

/// The accepted Speed action vocabulary (pen 15/01-04), shared by display and
/// dispatch.
enum FootSpeedAction {
  /// Advance recording on the normal transport cursor.
  recordPlay,

  /// Stop recorded tracks; the factor is kept.
  stop,

  /// Return to normal Tracks; the factor is kept.
  exit,

  /// Play every recorded track at the pedal's factor.
  setFactor,

  /// No meaning in this mode (Clear and Bank): Speed acts on the whole loop,
  /// so there is no bank to page and nothing to erase.
  none,
}

/// One physical pedal's semantics. Every Speed action fires on contact; the
/// mode has no holds.
class FootSpeedPedal {
  /// Creates one static role in the accepted ten-pedal layout.
  const new(this.press, {this.factor});

  /// The action at contact.
  final FootSpeedAction press;

  /// The factor a [FootSpeedAction.setFactor] pedal sets.
  final SpeedFactor? factor;
}

/// Shared semantic read model for captions, touch and physical feedback.
class FootSpeedProjection extends Equatable {
  /// Creates a complete projection.
  const new({required this.speed, required this.recorded, required this.busy});

  /// The callback-published factor.
  final SpeedFactor speed;

  /// Whether any track holds recorded material. With none, the factor
  /// pedals are unavailable (pen 15/04): the engine refuses them.
  final bool recorded;

  /// Whether a track records, overdubs, is armed or launching, or a
  /// count-in runs: the engine refuses a change now, with a notice.
  final bool busy;

  /// One role table drives captions, dispatch and physical LEDs: Undo is
  /// Normal speed and the track pedals ½×, 2×, 4× and 8× (pen 15/01).
  static const pedalRoles = <PedalButton, FootSpeedPedal>{
    PedalButton.recPlay: FootSpeedPedal(FootSpeedAction.recordPlay),
    PedalButton.stop: FootSpeedPedal(FootSpeedAction.stop),
    PedalButton.mode: FootSpeedPedal(FootSpeedAction.exit),
    PedalButton.undo: FootSpeedPedal(
      FootSpeedAction.setFactor,
      factor: SpeedFactor.normal,
    ),
    PedalButton.clear: FootSpeedPedal(FootSpeedAction.none),
    PedalButton.bank: FootSpeedPedal(FootSpeedAction.none),
    PedalButton.track1: FootSpeedPedal(
      FootSpeedAction.setFactor,
      factor: SpeedFactor.half,
    ),
    PedalButton.track2: FootSpeedPedal(
      FootSpeedAction.setFactor,
      factor: SpeedFactor.twice,
    ),
    PedalButton.track3: FootSpeedPedal(
      FootSpeedAction.setFactor,
      factor: SpeedFactor.fourfold,
    ),
    PedalButton.track4: FootSpeedPedal(
      FootSpeedAction.setFactor,
      factor: SpeedFactor.eightfold,
    ),
  };

  /// Whether a press or a hold of [button] does something now: the screen's
  /// card and the pedal's light both read it. Rec/Play and Stop do their
  /// looper jobs here ([usablePedals]).
  bool usable(PedalButton button) => switch (pedalRoles[button]!.press) {
    FootSpeedAction.setFactor => recorded,
    FootSpeedAction.none => false,
    FootSpeedAction.recordPlay ||
    FootSpeedAction.stop ||
    FootSpeedAction.exit => true,
  };

  @override
  List<Object?> get props => [speed, recorded, busy];
}

/// Projects the factor and whether it can change; meters never enter
/// equality.
FootSpeedProjection projectFootSpeed(LooperState looper) => FootSpeedProjection(
  speed: looper.speed,
  recorded: looper.tracks.any((track) => track.hasContent),
  busy:
      looper.transport.countingIn ||
      looper.tracks.any(
        (track) =>
            track.isCapturing || track.pending || track.pendingLaunch != null,
      ),
);

/// The factor's semitones: speed couples pitch, an octave a doubling.
int speedSemitones(SpeedFactor factor) => switch (factor) {
  SpeedFactor.half => -12,
  SpeedFactor.normal => 0,
  SpeedFactor.twice => 12,
  SpeedFactor.fourfold => 24,
  SpeedFactor.eightfold => 36,
};

/// The factor as the face and the marker print it: `½×`, `1×`, `2×`.
String speedFactorLabel(SpeedFactor factor) => switch (factor) {
  SpeedFactor.half => '½×',
  SpeedFactor.normal => '1×',
  SpeedFactor.twice => '2×',
  SpeedFactor.fourfold => '4×',
  SpeedFactor.eightfold => '8×',
};
