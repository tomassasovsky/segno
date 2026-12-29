import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/looper/model/missing_beat.dart';

/// What the pedals do in Quantize (SEG-306), shared by display and dispatch.
enum FootQuantizeAction {
  /// Advance recording on the normal transport cursor.
  recordPlay,

  /// Hear every track as played, settings kept, or Quantize again.
  toggleAsPlayed,

  /// Stop recorded tracks; the settings are kept.
  stop,

  /// Return to normal Tracks; the settings are kept.
  exit,

  /// Make the slot's track the one Rec/Play works on, and select it or take
  /// it out of the selection.
  toggleTrack,

  /// Move the selected tracks one note value towards 1/4, then Off.
  coarser,

  /// Move the selected tracks one note value towards 1/16 triplet.
  finer,

  /// Set the selected tracks to Off.
  off,

  /// Show the other four tracks; the selection spans both banks.
  nextBank,
}

/// Why a press in Quantize changed nothing.
enum FootQuantizeRefusal {
  /// No track is selected.
  select,

  /// The pressed track holds no loop: Rec/Play records on it.
  empty,

  /// The encoder turned with Quantize off on every selected track.
  off,

  /// The engine refused.
  failed,
}

/// One pedal's jobs. A pedal with a [hold] runs its [press] on release, the
/// others on contact.
class FootQuantizePedal {
  /// Creates one static role in the ten-pedal layout.
  const new(this.press, {this.hold, this.slot});

  /// Short action.
  final FootQuantizeAction press;

  /// Configured-threshold action, consuming the later short release.
  final FootQuantizeAction? hold;

  /// Visible track slot, resolved against the bank when the action fires.
  final int? slot;
}

/// Transient Quantize selection; the settings live with the other loop
/// settings and the visible bank is the shared rig bank.
class FootQuantizeSelection extends Equatable {
  /// Creates the local Quantize selection.
  const new({this.channels = const {}});

  /// The selected tracks' channels, in both banks.
  final Set<int> channels;

  @override
  List<Object?> get props => [channels];
}

/// One track's setting and what is heard of it.
class FootQuantizeTrack extends Equatable {
  /// Creates a read of the current repository facts.
  const new({
    required this.channel,
    required this.available,
    this.setting = LoopQuantize.off,
    this.status = LoopQuantizeState.asPlayed,
    this.state = TrackState.empty,
  });

  /// Absolute zero-based channel.
  final int channel;

  /// Whether the track holds a loop or records one.
  final bool available;

  /// The setting in force: the track's own, or the default.
  final LoopQuantize setting;

  /// Whether the corrected loop sounds.
  final LoopQuantizeState status;

  /// What the track does.
  final TrackState state;

  /// Whether the setting is one that moves notes.
  bool get moves => setting.note != LoopQuantizeNote.off && setting.amount > 0;

  @override
  List<Object?> get props => [channel, available, setting, status, state];
}

/// The setting [delta] note values finer than [from], its amount kept; the
/// ends hold.
LoopQuantize stepLoopQuantize(LoopQuantize from, int delta) {
  const notes = LoopQuantizeNote.values;
  return LoopQuantize(
    notes[(from.note.index + delta).clamp(0, notes.length - 1)],
    amount: from.amount,
  );
}

/// What a press of Undo or Clear leads to.
sealed class FootQuantizeTarget {
  const new();
}

/// Every selected track goes to [note].
final class FootQuantizeTo extends FootQuantizeTarget {
  /// Creates a [FootQuantizeTo].
  const new(this.note);

  /// The note value.
  final LoopQuantizeNote note;
}

/// The selected tracks have different note values, so each goes to its own.
final class FootQuantizeEach extends FootQuantizeTarget {
  /// Creates a [FootQuantizeEach].
  const new();
}

/// The selected tracks are all at the end: nothing moves.
final class FootQuantizeLimit extends FootQuantizeTarget {
  /// Creates a [FootQuantizeLimit].
  const new();
}

/// Shared read model for captions, touch and the pedals' lights.
class FootQuantizeProjection extends Equatable {
  /// Creates a complete projection.
  const new({
    required this.selection,
    required this.bank,
    required this.tracks,
    required this.asPlayed,
    required this.missingBeat,
  });

  /// Selection normalized against the current tracks.
  final FootQuantizeSelection selection;

  /// Shared rig bank (0 = tracks 1–4, 1 = tracks 5–8).
  final int bank;

  /// All eight tracks, so the selection spans both banks.
  final List<FootQuantizeTrack> tracks;

  /// Whether every track is heard as played, its setting kept.
  final bool asPlayed;

  /// Why there is no beat to move notes to; null with one.
  final MissingBeat? missingBeat;

  /// How much one encoder step changes the amount, in percent.
  static const amountStep = 5;

  /// One role table drives captions, dispatch and lights.
  static const pedalRoles = <PedalButton, FootQuantizePedal>{
    PedalButton.recPlay: FootQuantizePedal(
      FootQuantizeAction.recordPlay,
      hold: FootQuantizeAction.toggleAsPlayed,
    ),
    PedalButton.stop: FootQuantizePedal(FootQuantizeAction.stop),
    PedalButton.mode: FootQuantizePedal(FootQuantizeAction.exit),
    PedalButton.undo: FootQuantizePedal(
      FootQuantizeAction.coarser,
      hold: FootQuantizeAction.off,
    ),
    PedalButton.clear: FootQuantizePedal(
      FootQuantizeAction.finer,
      hold: FootQuantizeAction.off,
    ),
    PedalButton.bank: FootQuantizePedal(FootQuantizeAction.nextBank),
    PedalButton.track1: FootQuantizePedal(
      FootQuantizeAction.toggleTrack,
      slot: 0,
    ),
    PedalButton.track2: FootQuantizePedal(
      FootQuantizeAction.toggleTrack,
      slot: 1,
    ),
    PedalButton.track3: FootQuantizePedal(
      FootQuantizeAction.toggleTrack,
      slot: 2,
    ),
    PedalButton.track4: FootQuantizePedal(
      FootQuantizeAction.toggleTrack,
      slot: 3,
    ),
  };

  /// The absolute track channel shown in visible [slot].
  int channelAt(int slot) => bank * 4 + slot;

  /// The track shown in visible [slot].
  FootQuantizeTrack trackAt(int slot) => tracks[channelAt(slot)];

  /// The selected tracks, in channel order.
  List<FootQuantizeTrack> get selected => [
    for (final track in tracks)
      if (selection.channels.contains(track.channel)) track,
  ];

  /// The channels recording their first take.
  Set<int> get recording => {
    for (final track in tracks)
      if (track.state == TrackState.recording) track.channel,
  };

  /// Whether Undo, Clear and the encoder have a setting to change.
  bool get editable => missingBeat == null && selection.channels.isNotEmpty;

  /// Whether a press or a hold of [button] does something now: the pedal's
  /// light reads it, as the screen's card does. Rec/Play and Stop do their
  /// looper jobs here (`usablePedals`). An empty track is still one to record
  /// on.
  bool usable(PedalButton button) => switch (pedalRoles[button]!.press) {
    FootQuantizeAction.coarser || FootQuantizeAction.finer => editable,
    _ => true,
  };

  /// Where a press [delta] note values finer leads; null with no selection.
  FootQuantizeTarget? target(int delta) {
    final from = {for (final track in selected) track.setting.note};
    if (from.isEmpty) return null;
    if (from.length > 1) return const FootQuantizeEach();
    final to = stepLoopQuantize(LoopQuantize(from.single), delta).note;
    return to == from.single ? const FootQuantizeLimit() : FootQuantizeTo(to);
  }

  @override
  List<Object?> get props => [selection, bank, tracks, asPlayed, missingBeat];
}

/// Projects the published settings; meters never enter equality. An empty
/// track has no loop to correct, so it leaves the selection.
FootQuantizeProjection projectFootQuantize(
  LooperState looper,
  FootQuantizeSelection selection, {
  required int bank,
}) {
  FootQuantizeTrack read(int channel) {
    final track = looper.tracks
        .where((track) => track.channel == channel)
        .firstOrNull;
    if (track == null || !(track.hasContent || track.isCapturing)) {
      return FootQuantizeTrack(channel: channel, available: false);
    }
    return FootQuantizeTrack(
      channel: channel,
      available: true,
      setting: track.loopQuantizeOverride ?? looper.defaultLoopQuantize,
      status: track.loopQuantizeState,
      state: track.state,
    );
  }

  final tracks = [for (var channel = 0; channel < 8; channel++) read(channel)];
  return FootQuantizeProjection(
    selection: FootQuantizeSelection(
      channels: {
        for (final channel in selection.channels)
          if (channel >= 0 && channel < 8 && tracks[channel].available) channel,
      },
    ),
    bank: bank.clamp(0, 1),
    tracks: List.unmodifiable(tracks),
    asPlayed: looper.loopQuantizeBypass,
    missingBeat: missingBeatOf(looper.transport),
  );
}
