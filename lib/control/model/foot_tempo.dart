import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/looper/model/click_mode.dart';
import 'package:segno/looper/model/record_start.dart';
import 'package:segno/looper/model/tempo_lock.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:segno/looper/model/tempo_step.dart';

/// The Tempo action vocabulary (SEG-293), shared by display and dispatch.
enum FootTempoAction {
  /// Advance recording on the normal transport cursor.
  recordPlay,

  /// Stop recorded tracks; the tempo is kept.
  stop,

  /// Leave the mode; the tempo is kept.
  exit,

  /// One BPM slower.
  slower,

  /// One BPM faster.
  faster,

  /// Back to no tempo.
  clear,

  /// One tap of the tempo.
  tap,

  /// The next Hear click choice.
  nextClick,

  /// The next Count-in length.
  nextCountIn,

  /// Half the tempo.
  halve,

  /// Twice the tempo.
  double,

  /// No meaning in this mode (Bank): there is nothing on a second bank.
  none,
}

/// Why a Tempo pedal changed nothing.
enum FootTempoRefusal {
  /// The MIDI clock sets the tempo.
  clock,

  /// The loops have no bar grid to retime.
  noGrid,

  /// No track follows the tempo.
  noFollower,

  /// A take is armed or records.
  busy,

  /// Hear click does not change during a take.
  clickLocked,

  /// Hear click is not loaded, or waits for a recovery.
  clickUnavailable,

  /// Count-in does not change during a take.
  countInLocked,

  /// Count-in is not loaded, or waits for a recovery.
  countInUnavailable,

  /// The engine keeps the tempo: loops or a count-in use it.
  held,

  /// The audio interface is stopped.
  stopped,

  /// The loops that follow the tempo would grow past the longest loop.
  tooSlow,

  /// The engine refused with nothing more to say.
  failed,
}

/// One physical pedal's semantics. A pedal with a [hold] runs its [press] on
/// release, the others on contact.
class FootTempoPedal {
  /// Creates one static role in the ten-pedal layout.
  const new(this.press, {this.hold});

  /// The press.
  final FootTempoAction press;

  /// The hold, or null when the pedal has none.
  final FootTempoAction? hold;
}

/// Shared semantic read model for captions, touch and physical feedback.
class FootTempoProjection extends Equatable {
  /// Creates a complete projection.
  const new({
    required this.bpm,
    required this.lock,
    required this.follow,
    required this.click,
    required this.clickRefusal,
    required this.countInBars,
    required this.countInRefusal,
  });

  /// The tempo in force, or 0 with none.
  final double bpm;

  /// Why the tempo takes no change now, or null while it does.
  final FootTempoRefusal? lock;

  /// What a tempo change would do to the recorded loops.
  final TempoFollowState follow;

  /// When the click is heard.
  final ClickMode click;

  /// Why Hear click takes no change now, or null while it does.
  final FootTempoRefusal? clickRefusal;

  /// The count-in's length in bars, 0 for off.
  final int countInBars;

  /// Why Count-in takes no change now, or null while it does.
  final FootTempoRefusal? countInRefusal;

  /// One role table drives captions, dispatch and physical LEDs.
  static const pedalRoles = <PedalButton, FootTempoPedal>{
    PedalButton.recPlay: FootTempoPedal(FootTempoAction.recordPlay),
    PedalButton.stop: FootTempoPedal(FootTempoAction.stop),
    PedalButton.mode: FootTempoPedal(FootTempoAction.exit),
    PedalButton.undo: FootTempoPedal(FootTempoAction.slower),
    PedalButton.clear: FootTempoPedal(
      FootTempoAction.faster,
      hold: FootTempoAction.clear,
    ),
    PedalButton.bank: FootTempoPedal(FootTempoAction.none),
    PedalButton.track1: FootTempoPedal(FootTempoAction.tap),
    PedalButton.track2: FootTempoPedal(FootTempoAction.nextClick),
    PedalButton.track3: FootTempoPedal(FootTempoAction.nextCountIn),
    PedalButton.track4: FootTempoPedal(
      FootTempoAction.halve,
      hold: FootTempoAction.double,
    ),
  };

  /// Why [action] is refused with a notice now, or null. One that has
  /// nothing to do (a tempo at its limit, none to halve) is not refused; it
  /// only is not [available].
  FootTempoRefusal? refusalOf(FootTempoAction action) => switch (action) {
    FootTempoAction.slower ||
    FootTempoAction.faster ||
    FootTempoAction.clear ||
    FootTempoAction.tap ||
    FootTempoAction.halve ||
    FootTempoAction.double => lock,
    FootTempoAction.nextClick => clickRefusal,
    FootTempoAction.nextCountIn => countInRefusal,
    FootTempoAction.recordPlay ||
    FootTempoAction.stop ||
    FootTempoAction.exit ||
    FootTempoAction.none => null,
  };

  /// Whether [action] would change something now, by the tempo panel's
  /// rules: what a card, and a pedal's light, says of it.
  bool available(FootTempoAction action) {
    if (refusalOf(action) != null) return false;
    final (min, max) = kTempoRange;
    return switch (action) {
      FootTempoAction.slower => bpm <= 0 || bpm > min,
      FootTempoAction.faster => bpm < max,
      // While the loops follow the tempo the engine keeps it for them.
      FootTempoAction.clear => bpm > 0 && follow == TempoFollowState.free,
      FootTempoAction.halve => bpm > 0 && bpm / 2 >= min,
      FootTempoAction.double => bpm > 0 && bpm * 2 <= max,
      FootTempoAction.none => false,
      FootTempoAction.recordPlay ||
      FootTempoAction.stop ||
      FootTempoAction.exit ||
      FootTempoAction.tap ||
      FootTempoAction.nextClick ||
      FootTempoAction.nextCountIn => true,
    };
  }

  /// Whether a press or a hold of [button] does something now: the screen's
  /// card and the pedal's light both read it. Rec/Play and Stop do their
  /// looper jobs here (`usablePedals`).
  bool usable(PedalButton button) {
    final role = pedalRoles[button]!;
    final hold = role.hold;
    return available(role.press) || (hold != null && available(hold));
  }

  /// Whether [button]'s card takes a touch: it is [usable], or refuses with
  /// a notice that says why.
  bool pressable(PedalButton button) =>
      usable(button) || refusalOf(pedalRoles[button]!.press) != null;

  /// Whether [button] switches something that is on now: the click or the
  /// count-in.
  bool isOn(PedalButton button) => switch (pedalRoles[button]!.press) {
    FootTempoAction.nextClick => click != ClickMode.off,
    FootTempoAction.nextCountIn => countInBars > 0,
    _ => false,
  };

  @override
  List<Object?> get props => [
    bpm,
    lock,
    follow,
    click,
    clickRefusal,
    countInBars,
    countInRefusal,
  ];
}

/// Projects the tempo, the click and the count-in, and whether each can
/// change; [settings] says it of the last two. Meters never enter equality.
FootTempoProjection projectFootTempo(LooperState looper, TempoState settings) =>
    FootTempoProjection(
      bpm: liveTempoOf(looper),
      lock: _lockOf(looper),
      follow: looper.tempoFollow,
      click: looper.transport.clickMode,
      clickRefusal: switch (settings.clickModeSnapshot) {
        null => FootTempoRefusal.clickUnavailable,
        ClickModeSnapshot(canEdit: false) => FootTempoRefusal.clickLocked,
        _ => null,
      },
      countInBars: looper.transport.countInBars,
      countInRefusal: switch (settings.recordStartSnapshot) {
        null => FootTempoRefusal.countInUnavailable,
        RecordStartSnapshot(canEdit: false) => FootTempoRefusal.countInLocked,
        _ => null,
      },
    );

/// Stopped, the engine hears no tap and shows no new tempo; the click and the
/// count-in are the app's own settings and still change.
FootTempoRefusal? _lockOf(LooperState looper) {
  final LooperState(:status) = looper;
  if (!status.isConnected || !status.devicePresent) {
    return FootTempoRefusal.stopped;
  }
  if (!tempoLocked(looper)) return null;
  if (clockOwnsTempo(looper)) return FootTempoRefusal.clock;
  return switch (looper.tempoFollow) {
    TempoFollowState.noGrid => FootTempoRefusal.noGrid,
    TempoFollowState.noFollower => FootTempoRefusal.noFollower,
    _ => FootTempoRefusal.busy,
  };
}

/// The choice after [value] in [choices], the first after the last.
T nextChoice<T>(List<T> choices, T value) =>
    choices[(choices.indexOf(value) + 1) % choices.length];
